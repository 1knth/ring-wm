#import "RNInternal.h"

#import <os/lock.h>
#import <pthread.h>
#import <signal.h>

// Notify procs as JankyBorders src/events.c registers them; Space created/destroyed and Mission Control as yabai.
// The handler gets (type, data, length, context).
static const RNEventKind kNotifyKinds[] = {
    RNEventKindWindowUpdate, RNEventKindWindowClose, RNEventKindWindowMove, RNEventKindWindowResize,
    RNEventKindWindowReorder, RNEventKindWindowLevel, RNEventKindWindowUnhide, RNEventKindWindowHide,
    RNEventKindWindowTitle, RNEventKindWindowCreate, RNEventKindWindowDestroy, RNEventKindSpaceCreated,
    RNEventKindSpaceDestroyed, RNEventKindSpaceChange, RNEventKindFrontAppChange,
};
static const size_t kNotifyKindCount = sizeof kNotifyKinds / sizeof kNotifyKinds[0];

static os_unfair_lock callbackLock = OS_UNFAIR_LOCK_INIT;
static RNEventCallback eventCallback;
static void *eventContext;

static pthread_mutex_t registrationLock = PTHREAD_MUTEX_INITIALIZER;
static bool registered;
static bool kindRegistered[sizeof kNotifyKinds / sizeof kNotifyKinds[0]];
static bool connectionRegistered;
static int32_t registeredConnection;

static void call(RNEvent event)
{
    os_unfair_lock_lock(&callbackLock);
    RNEventCallback callback = eventCallback;
    void *context = eventContext;
    os_unfair_lock_unlock(&callbackLock);
    if (callback) callback(&event, context);
}

static void sync_tracked_border(uint32_t targetWID);

static void deliver(RNEvent event)
{
    if (pthread_main_np()) {
        if (event.kind == RNEventKindWindowMove) sync_tracked_border(event.windowID);
        call(event);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (event.kind == RNEventKindWindowMove) sync_tracked_border(event.windowID);
            call(event);
        });
    }
}

static pid_t window_owner_pid(uint32_t windowID)
{
    const RNFunctions *f = rn_fn();
    int32_t owner = 0;
    if (!windowID || !f->SLSGetWindowOwner) return 0;
    if (f->SLSGetWindowOwner(rn_main_connection(), windowID, &owner) != kCGErrorSuccess) return 0;
    return rn_connection_pid(owner);
}

typedef struct {
    uint32_t targetWID;
    uint32_t panelWID;
    double offsetX;
    double offsetY;
    bool moved;
} RNBorderTrack;

static os_unfair_lock borderTrackLock = OS_UNFAIR_LOCK_INIT;
static RNBorderTrack borderTracks[256];
static size_t borderTrackCount = 0;

void rn_border_track_sync(const RNBorderTrackEntry *entries, size_t count)
{
    if (!entries) count = 0;
    if (count > 256) count = 256;
    os_unfair_lock_lock(&borderTrackLock);
    borderTrackCount = 0;
    for (size_t i = 0; i < count; i++) {
        if (!entries[i].targetWID || !entries[i].panelWID) continue;
        borderTracks[borderTrackCount++] = (RNBorderTrack){
            .targetWID = entries[i].targetWID,
            .panelWID = entries[i].panelWID,
            .offsetX = entries[i].offsetX,
            .offsetY = entries[i].offsetY,
            .moved = false,
        };
    }
    os_unfair_lock_unlock(&borderTrackLock);
}

size_t rn_border_track_take_moved(uint32_t *out, size_t capacity)
{
    size_t written = 0;
    os_unfair_lock_lock(&borderTrackLock);
    for (size_t i = 0; i < borderTrackCount; i++) {
        if (!borderTracks[i].moved) continue;
        borderTracks[i].moved = false;
        if (out && written < capacity) out[written] = borderTracks[i].targetWID;
        written++;
    }
    os_unfair_lock_unlock(&borderTrackLock);
    return written;
}

static void sync_tracked_border(uint32_t targetWID)
{
    uint32_t panelWID = 0;
    double ox = 0;
    double oy = 0;
    os_unfair_lock_lock(&borderTrackLock);
    for (size_t i = 0; i < borderTrackCount; i++) {
        if (borderTracks[i].targetWID == targetWID) {
            panelWID = borderTracks[i].panelWID;
            ox = borderTracks[i].offsetX;
            oy = borderTracks[i].offsetY;
            borderTracks[i].moved = true;
            break;
        }
    }
    os_unfair_lock_unlock(&borderTrackLock);
    if (!panelWID) return;
    const RNFunctions *f = rn_fn();
    const RNOptionalFunctions *opt = rn_opt_fn();
    int32_t cid = rn_main_connection();
    if (!cid || !f->SLSGetWindowBounds || !opt->SLSMoveWindow) return;
    CGRect frame = CGRectNull;
    if (f->SLSGetWindowBounds(cid, targetWID, &frame) == kCGErrorSuccess && !CGRectIsNull(frame)) {
        CGPoint origin = {frame.origin.x + ox, frame.origin.y + oy};
        opt->SLSMoveWindow(cid, panelWID, &origin);
    }
}

static void notify_handler(uint32_t type, void *data, size_t length, void *context)
{
    (void)context;
    RNEvent event = {.kind = type};
    switch (type) {
    case RNEventKindWindowCreate:
    case RNEventKindWindowDestroy:
        // uint64 Space id at 0, uint32 window id at 8 (JankyBorders struct window_spawn_data).
        if (!data || length < 12) return;
        memcpy(&event.spaceID, data, sizeof(uint64_t));
        memcpy(&event.windowID, (const uint8_t *)data + 8, sizeof(uint32_t));
        if (type == RNEventKindWindowCreate) event.pid = window_owner_pid(event.windowID);
        break;
    case RNEventKindSpaceCreated:
    case RNEventKindSpaceDestroyed:
        // uint64 Space id at 0 (12 bytes on macOS 15.7.7, the rest padding).
        if (!data || length < 8) return;
        memcpy(&event.spaceID, data, sizeof(uint64_t));
        break;
    case RNEventKindSpaceChange:
        break;
    case RNEventKindFrontAppChange:
        // No payload; read the front process.
        event.pid = rn_front_process();
        break;
    case RNEventKindWindowUpdate:
        // A 0xf8-byte event record (length at 4, the window at 0x3c, as SLPSPostEventRecordTo takes them).
        if (data && length >= 0x40) {
            memcpy(&event.windowID, (const uint8_t *)data + 0x3c, sizeof(uint32_t));
        } else if (data && length >= 4) {
            memcpy(&event.windowID, data, sizeof(uint32_t));
        } else {
            return;
        }
        break;
    default:
        // The per-window kinds: uint32 window id at 0.
        if (!data || length < 4) return;
        memcpy(&event.windowID, data, sizeof(uint32_t));
        break;
    }
    deliver(event);
}

static void connection_handler(uint32_t type, void *data, size_t length, void *context, int32_t connection)
{
    (void)data;
    (void)length;
    (void)context;
    (void)connection;
    if (type != RNEventKindMissionControlEnter) return;
    deliver((RNEvent){.kind = RNEventKindMissionControlEnter});
}

static void unregister_locked(void)
{
    const RNFunctions *f = rn_fn();
    // Without the remove calls a proc stays installed, delivering nothing once the callback is cleared, and is
    // not installed a second time by the next start.
    if (f->SLSRemoveNotifyProc) {
        for (size_t i = 0; i < kNotifyKindCount; i++) {
            if (kindRegistered[i]) f->SLSRemoveNotifyProc(notify_handler, kNotifyKinds[i], NULL);
            kindRegistered[i] = false;
        }
    }
    if (connectionRegistered && f->SLSRemoveConnectionNotifyProc) {
        f->SLSRemoveConnectionNotifyProc(registeredConnection, connection_handler, RNEventKindMissionControlEnter, NULL);
        connectionRegistered = false;
    }
    registered = false;
}

static bool kind_requested(RNEventKind kind, const RNEventKind *kinds, size_t kindCount)
{
    if (!kinds) return true;
    for (size_t i = 0; i < kindCount; i++) {
        if (kinds[i] == kind) return true;
    }
    return false;
}

RNStatus rn_events_start_filtered(RNEventCallback callback, void *context,
                                  const RNEventKind *kinds, size_t kindCount)
{
    if (!callback) return RNStatusInvalidArgument;
    if (kindCount && !kinds) return RNStatusInvalidArgument;
    const RNFunctions *f = rn_fn();
    if (!f->SLSRegisterNotifyProc) return RNStatusUnavailable;

    os_unfair_lock_lock(&callbackLock);
    eventCallback = callback;
    eventContext = context;
    os_unfair_lock_unlock(&callbackLock);

    pthread_mutex_lock(&registrationLock);
    RNStatus status = RNStatusSuccess;
    if (!registered) {
        size_t accepted = 0;
        for (size_t i = 0; i < kNotifyKindCount; i++) {
            if (!kind_requested(kNotifyKinds[i], kinds, kindCount)) continue;
            if (!kindRegistered[i]) {
                kindRegistered[i] = f->SLSRegisterNotifyProc(notify_handler, kNotifyKinds[i], NULL) == kCGErrorSuccess;
            }
            if (kindRegistered[i]) accepted++;
        }
        if (accepted == 0) {
            status = RNStatusFailed;
        } else {
            registered = true;
            int32_t cid = rn_main_connection();
            if (kind_requested(RNEventKindMissionControlEnter, kinds, kindCount)
                && !connectionRegistered && cid && f->SLSRegisterConnectionNotifyProc
                && f->SLSRegisterConnectionNotifyProc(cid, connection_handler, RNEventKindMissionControlEnter, NULL) == kCGErrorSuccess) {
                connectionRegistered = true;
                registeredConnection = cid;
            }
        }
    }
    pthread_mutex_unlock(&registrationLock);

    if (status != RNStatusSuccess) {
        os_unfair_lock_lock(&callbackLock);
        eventCallback = NULL;
        eventContext = NULL;
        os_unfair_lock_unlock(&callbackLock);
    }
    return status;
}

RNStatus rn_events_start(RNEventCallback callback, void *context)
{
    return rn_events_start_filtered(callback, context, NULL, 0);
}

void rn_events_stop(void)
{
    rn_border_track_sync(NULL, 0);
    os_unfair_lock_lock(&callbackLock);
    eventCallback = NULL;
    eventContext = NULL;
    os_unfair_lock_unlock(&callbackLock);

    pthread_mutex_lock(&registrationLock);
    unregister_locked();
    pthread_mutex_unlock(&registrationLock);
}

size_t rn_events_unregistered_kinds(RNEventKind *kinds, size_t capacity)
{
    size_t missing = 0;
    pthread_mutex_lock(&registrationLock);
    if (registered) {
        for (size_t i = 0; i < kNotifyKindCount; i++) {
            if (kindRegistered[i]) continue;
            if (kinds && missing < capacity) kinds[missing] = kNotifyKinds[i];
            missing++;
        }
        if (!connectionRegistered) {
            if (kinds && missing < capacity) kinds[missing] = RNEventKindMissionControlEnter;
            missing++;
        }
    }
    pthread_mutex_unlock(&registrationLock);
    return missing;
}

RNStatus rn_events_watch_windows(const uint32_t *windowIDs, size_t count)
{
    if (count && !windowIDs) return RNStatusInvalidArgument;
    if (count > INT32_MAX) return RNStatusInvalidArgument;
    const RNFunctions *f = rn_fn();
    int32_t cid = rn_main_connection();
    if (!cid || !f->SLSRequestNotificationsForWindows) return RNStatusUnavailable;
    static const uint32_t none = 0;
    CGError error = f->SLSRequestNotificationsForWindows(cid, count ? windowIDs : &none, (int32_t)count);
    return error == kCGErrorSuccess ? RNStatusSuccess : RNStatusFailed;
}

#pragma mark - Mission Control

typedef struct {
    const char *bundleID;
    int32_t windowLevel;
    bool coversDisplay;
    pid_t pid;
    int32_t connection;
} RNMissionControlOwner;

static os_unfair_lock ownerCacheLock = OS_UNFAIR_LOCK_INIT;
static RNMissionControlOwner dockOwner = {.bundleID = "com.apple.dock", .windowLevel = 18};
static RNMissionControlOwner windowManagerOwner = {
    .bundleID = "com.apple.WindowManager", .windowLevel = 19, .coversDisplay = true,
};

static pid_t owner_running_pid(const RNMissionControlOwner *owner)
{
    NSRunningApplication *app = [NSRunningApplication runningApplicationsWithBundleIdentifier:@(owner->bundleID)].firstObject;
    return app ? app.processIdentifier : 0;
}

static int32_t owner_connection(RNMissionControlOwner *owner, bool refresh, pid_t *outPID)
{
    os_unfair_lock_lock(&ownerCacheLock);
    pid_t pid = owner->pid;
    int32_t conn = owner->connection;
    os_unfair_lock_unlock(&ownerCacheLock);

    if (!refresh && pid > 0 && conn != 0 && kill(pid, 0) == 0) {
        if (outPID) *outPID = pid;
        return conn;
    }

    @autoreleasepool {
        pid = owner_running_pid(owner);
        conn = pid > 0 ? rn_connection_for_pid(pid) : 0;
    }
    os_unfair_lock_lock(&ownerCacheLock);
    owner->pid = pid;
    owner->connection = conn;
    os_unfair_lock_unlock(&ownerCacheLock);
    if (outPID) *outPID = pid;
    return conn;
}

static bool is_display_sized(CGSize size)
{
    CGDirectDisplayID displays[16];
    uint32_t count = 0;
    if (CGGetActiveDisplayList(16, displays, &count) != kCGErrorSuccess) return false;
    for (uint32_t i = 0; i < count; i++) {
        CGSize display = CGDisplayBounds(displays[i]).size;
        if (fabs(display.width - size.width) < 2 && fabs(display.height - size.height) < 2) return true;
    }
    return false;
}

static bool owner_shows_fast(const RNMissionControlOwner *owner, int32_t cid, int32_t conn,
                             const RNOptionalFunctions *opt, bool *ok)
{
    *ok = false;
    int32_t count = 0;
    if (opt->SLSGetOnScreenWindowCount(cid, conn, &count) != kCGErrorSuccess) return false;
    *ok = true;
    if (count <= 0) return false;
    uint32_t stack[128];
    uint32_t *list = count <= 128 ? stack : malloc((size_t)count * sizeof(uint32_t));
    if (!list) {
        *ok = false;
        return false;
    }
    int32_t outCount = 0;
    bool showing = false;
    if (opt->SLSGetOnScreenWindowList(cid, conn, count, list, &outCount) == kCGErrorSuccess) {
        for (int32_t i = 0; i < outCount; i++) {
            int32_t level = 0;
            if (opt->SLSGetWindowLevel(cid, list[i], &level) != kCGErrorSuccess || level != owner->windowLevel) continue;
            if (owner->coversDisplay && !is_display_sized(rn_window_frame(list[i]).size)) continue;
            showing = true;
            break;
        }
    } else {
        *ok = false;
    }
    if (list != stack) free(list);
    return showing;
}

static bool owner_shows(RNMissionControlOwner *owner)
{
    const RNOptionalFunctions *opt = rn_opt_fn();
    int32_t cid = rn_main_connection();
    pid_t pid = 0;
    bool havePID = false;
    if (cid && opt->SLSGetOnScreenWindowCount && opt->SLSGetOnScreenWindowList && opt->SLSGetWindowLevel) {
        int32_t conn = owner_connection(owner, false, &pid);
        havePID = true;
        if (conn) {
            bool ok = false;
            bool showing = owner_shows_fast(owner, cid, conn, opt, &ok);
            if (ok) return showing;
            conn = owner_connection(owner, true, &pid);
            if (conn) {
                showing = owner_shows_fast(owner, cid, conn, opt, &ok);
                if (ok) return showing;
            }
        }
    }

    @autoreleasepool {
        if (!havePID) pid = owner_running_pid(owner);
        if (!pid) return false;
        NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
        for (NSDictionary *window in windows) {
            if ([window[(__bridge NSString *)kCGWindowOwnerPID] intValue] != pid) continue;
            if ([window[(__bridge NSString *)kCGWindowLayer] intValue] != owner->windowLevel) continue;
            if (owner->coversDisplay) {
                CFTypeRef bounds = (__bridge CFTypeRef)window[(__bridge NSString *)kCGWindowBounds];
                CGRect frame = CGRectNull;
                if (!bounds || CFGetTypeID(bounds) != CFDictionaryGetTypeID()
                    || !CGRectMakeWithDictionaryRepresentation((CFDictionaryRef)bounds, &frame)
                    || !is_display_sized(frame.size)) {
                    continue;
                }
            }
            return true;
        }
        return false;
    }
}

bool rn_mission_control_is_showing(void)
{
    return owner_shows(&dockOwner) || owner_shows(&windowManagerOwner);
}
