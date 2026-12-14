#import "RNInternal.h"

// A titled window's corner radius before macOS 26, which has no SkyLight query for it: NSThemeFrame's
// _cornerRadius on macOS 15.7.7 is 12 for titled and unified-toolbar windows (10 for utility panels).
const double RNFallbackCornerRadius = 12.0;

typedef struct {
    int32_t connection;
    pid_t pid;
} RNOwnerCache;

static pid_t owner_pid(int32_t connection, RNOwnerCache *cache, size_t *cacheCount, size_t cacheCapacity)
{
    for (size_t i = 0; i < *cacheCount; i++) {
        if (cache[i].connection == connection) return cache[i].pid;
    }
    pid_t pid = rn_connection_pid(connection);
    if (*cacheCount < cacheCapacity) cache[(*cacheCount)++] = (RNOwnerCache){connection, pid};
    return pid;
}

static void read_corner_radius(CFTypeRef iterator, RNWindowInfo *info)
{
    const RNFunctions *f = rn_fn();
    info->cornerRadius = RNFallbackCornerRadius;
    info->cornerRadiusReported = false;
    if (!f->SLSWindowIteratorGetCornerRadii) return;
    // JankyBorders windows_window_create: the first entry of the radii array, which the caller releases.
    CFArrayRef radii = f->SLSWindowIteratorGetCornerRadii(iterator);
    if (!radii) return;
    if (CFGetTypeID(radii) == CFArrayGetTypeID() && CFArrayGetCount(radii) > 0) {
        CFTypeRef first = CFArrayGetValueAtIndex(radii, 0);
        double radius = 0;
        if (first && CFGetTypeID(first) == CFNumberGetTypeID() && CFNumberGetValue(first, kCFNumberDoubleType, &radius)) {
            info->cornerRadius = radius;
            info->cornerRadiusReported = true;
        }
    }
    CFRelease(radii);
}

static void derive(RNWindowInfo *info)
{
    bool shown = rn_is_shown(info->attributes, info->tags);
    info->isVisible = shown;
    info->isMinimized = rn_is_minimized(info->attributes, info->tags);
    info->isAppHidden = rn_is_app_hidden(info->attributes, info->tags);
    info->isDocument = rn_is_document(info->parentID, info->tags);
    bool notShownOtherwise = !shown && !info->isMinimized && !info->isAppHidden && !info->isOrderedIn;
    info->isOrderedOut = notShownOtherwise && info->spaceID != 0;
    info->isInactiveTab = notShownOtherwise && info->spaceID == 0 && info->isDocument;
}

RNStatus rn_copy_window_infos(const uint32_t *windowIDs, size_t count, RNWindowInfo *out)
{
    if (count && (!windowIDs || !out)) return RNStatusInvalidArgument;
    if (count > INT32_MAX) return RNStatusInvalidArgument;
    for (size_t i = 0; i < count; i++) out[i] = (RNWindowInfo){.windowID = windowIDs[i]};
    if (!count) return RNStatusSuccess;
    if (!rn_capabilities().windowQuery) return RNStatusUnavailable;

    const RNFunctions *f = rn_fn();
    int32_t cid = rn_main_connection();
    CFArrayRef windows = rn_create_window_array(windowIDs, count);
    if (!windows) return RNStatusNoMemory;
    CFTypeRef query = f->SLSWindowQueryWindows(cid, windows, (int32_t)count);
    CFRelease(windows);
    if (!query) return RNStatusFailed;
    CFTypeRef iterator = f->SLSWindowQueryResultCopyWindows(query);
    if (!iterator) {
        CFRelease(query);
        return RNStatusFailed;
    }

    // The iterator yields the windows that exist; match them back to every entry asking for them.
    while (f->SLSWindowIteratorAdvance(iterator)) {
        RNWindowInfo found = {
            .windowID = f->SLSWindowIteratorGetWindowID(iterator),
            .exists = true,
            .level = f->SLSWindowIteratorGetLevel(iterator),
            .parentID = f->SLSWindowIteratorGetParentID(iterator),
            .tags = f->SLSWindowIteratorGetTags(iterator),
            .attributes = f->SLSWindowIteratorGetAttributes(iterator),
        };
        read_corner_radius(iterator, &found);
        for (size_t i = 0; i < count; i++) {
            if (windowIDs[i] == found.windowID && !out[i].exists) out[i] = found;
        }
    }
    CFRelease(iterator);
    CFRelease(query);

    RNOwnerCache cache[32];
    size_t cached = 0;
    for (size_t i = 0; i < count; i++) {
        RNWindowInfo *info = &out[i];
        if (!info->exists) continue;
        uint8_t orderedIn = 0;
        if (f->SLSWindowIsOrderedIn(cid, info->windowID, &orderedIn) == kCGErrorSuccess) info->isOrderedIn = orderedIn != 0;
        CGRect frame = CGRectNull;
        if (f->SLSGetWindowBounds(cid, info->windowID, &frame) == kCGErrorSuccess) info->frame = frame;
        int32_t owner = 0;
        if (f->SLSGetWindowOwner(cid, info->windowID, &owner) == kCGErrorSuccess && owner) {
            info->ownerConnection = owner;
            info->pid = owner_pid(owner, cache, &cached, sizeof cache / sizeof cache[0]);
        }
        info->spaceID = rn_window_space(info->windowID);
        derive(info);
    }
    return RNStatusSuccess;
}

RNWindowInfo rn_window_info(uint32_t windowID)
{
    RNWindowInfo info = {.windowID = windowID};
    if (windowID) rn_copy_window_infos(&windowID, 1, &info);
    return info;
}

CGRect rn_window_frame(uint32_t windowID)
{
    const RNFunctions *f = rn_fn();
    int32_t cid = rn_main_connection();
    if (!cid || !windowID || !f->SLSGetWindowBounds) return CGRectNull;
    CGRect frame = CGRectNull;
    return f->SLSGetWindowBounds(cid, windowID, &frame) == kCGErrorSuccess ? frame : CGRectNull;
}

uint32_t rn_window_at_point(CGPoint point, int32_t excludedConnection, int32_t *ownerConnection)
{
    if (ownerConnection) *ownerConnection = 0;
    const RNFunctions *f = rn_fn();
    int32_t cid = rn_main_connection();
    if (!cid || !f->SLSFindWindowAndOwner || !isfinite(point.x) || !isfinite(point.y)) return 0;

    CGPoint screenPoint = point;
    CGPoint windowPoint = CGPointZero;
    uint32_t wid = 0;
    int32_t owner = 0;
    if (f->SLSFindWindowAndOwner(cid, 0, 1, 0, &screenPoint, &windowPoint, &wid, &owner) != kCGErrorSuccess) return 0;

    // yabai looks again below its own window: start at the window found and go down (-1).
    for (int step = 0; wid && excludedConnection && owner == excludedConnection; step++) {
        if (step == 64) return 0;
        uint32_t below = 0;
        int32_t belowOwner = 0;
        screenPoint = point;
        if (f->SLSFindWindowAndOwner(cid, wid, -1, 0, &screenPoint, &windowPoint, &below, &belowOwner) != kCGErrorSuccess
            || below == wid) {
            return 0;
        }
        wid = below;
        owner = belowOwner;
    }
    if (!wid) return 0;
    if (ownerConnection) *ownerConnection = owner;
    return wid;
}
