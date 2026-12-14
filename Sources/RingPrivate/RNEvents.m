#import "RNInternal.h"

#import <os/lock.h>
#import <pthread.h>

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

static void deliver(RNEvent event)
{
    if (pthread_main_np()) {
        call(event);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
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

RNStatus rn_events_start(RNEventCallback callback, void *context)
{
    if (!callback) return RNStatusInvalidArgument;
    const RNFunctions *f = rn_fn();
    if (!f->SLSRegisterNotifyProc) return RNStatusUnavailable;

    os_unfair_lock_lock(&callbackLock);
    eventCallback = callback;
    eventContext = context;
    os_unfair_lock_unlock(&callbackLock);

    pthread_mutex_lock(&registrationLock);
    RNStatus status = RNStatusSuccess;
    if (!registered) {
        // Each kind on its own: one a later macOS refuses must not cost the others.
        size_t accepted = 0;
        for (size_t i = 0; i < kNotifyKindCount; i++) {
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
            if (!connectionRegistered && cid && f->SLSRegisterConnectionNotifyProc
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

void rn_events_stop(void)
{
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

// The Dock's level for the full-display window it shows behind Mission Control (kCGDockWindowLevel is 20).
static const int32_t kMissionControlWindowLevel = 18;

bool rn_mission_control_is_showing(void)
{
    @autoreleasepool {
        NSArray<NSRunningApplication *> *docks = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.dock"];
        if (!docks.count) return false;
        pid_t dock = docks.firstObject.processIdentifier;
        NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
        for (NSDictionary *window in windows) {
            if ([window[(__bridge NSString *)kCGWindowOwnerPID] intValue] != dock) continue;
            if ([window[(__bridge NSString *)kCGWindowLayer] intValue] != kMissionControlWindowLevel) continue;
            return true;
        }
        return false;
    }
}
