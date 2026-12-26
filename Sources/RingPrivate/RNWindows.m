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

double rn_window_corner_radius(uint32_t windowID, bool *reported)
{
    if (reported) *reported = false;
    const RNFunctions *f = rn_fn();
    if (!windowID || !f->SLSWindowIteratorGetCornerRadii || !rn_capabilities().windowQuery) {
        return RNFallbackCornerRadius;
    }
    @autoreleasepool {
        int32_t cid = rn_main_connection();
        CFArrayRef windows = rn_create_window_array(&windowID, 1);
        if (!windows) return RNFallbackCornerRadius;
        CFTypeRef query = f->SLSWindowQueryWindows(cid, windows, 1);
        CFRelease(windows);
        if (!query) return RNFallbackCornerRadius;
        CFTypeRef iterator = f->SLSWindowQueryResultCopyWindows(query);
        double radius = RNFallbackCornerRadius;
        if (iterator && f->SLSWindowIteratorAdvance(iterator)) {
            CFArrayRef radii = f->SLSWindowIteratorGetCornerRadii(iterator);
            if (radii) {
                if (CFGetTypeID(radii) == CFArrayGetTypeID() && CFArrayGetCount(radii) > 0) {
                    CFTypeRef first = CFArrayGetValueAtIndex(radii, 0);
                    double value = 0;
                    if (first && CFGetTypeID(first) == CFNumberGetTypeID()
                        && CFNumberGetValue(first, kCFNumberDoubleType, &value)) {
                        radius = value;
                        if (reported) *reported = true;
                    }
                }
                CFRelease(radii);
            }
        }
        if (iterator) CFRelease(iterator);
        CFRelease(query);
        return radius;
    }
}

static void derive(RNWindowInfo *info)
{
    bool shown = rn_is_shown(info->attributes, info->tags);
    info->isVisible = shown;
    info->isMinimized = rn_is_minimized(info->attributes, info->tags);
    info->isAppHidden = rn_is_app_hidden(info->attributes, info->tags);
    info->isChangingFullscreen = !shown && (info->tags & RNTagChangingFullscreen);
    info->isDocument = rn_is_document(info->parentID, info->tags);
    bool notShownOtherwise = !shown && !info->isMinimized && !info->isAppHidden && !info->isOrderedIn;
    info->isOrderedOut = notShownOtherwise && info->spaceID != 0;
    info->isInactiveTab = notShownOtherwise && info->spaceID == 0 && info->isDocument;
}

static bool has_fast_iterator(const RNOptionalFunctions *opt)
{
    return opt->SLSWindowIteratorGetBounds && opt->SLSWindowIteratorGetOwner && opt->SLSWindowIteratorGetPID;
}

static void fill_from_iterator(CFTypeRef iterator, const RNFunctions *f, const RNOptionalFunctions *opt,
                               bool fastIterator, RNWindowInfo *info)
{
    *info = (RNWindowInfo){
        .windowID = f->SLSWindowIteratorGetWindowID(iterator),
        .exists = true,
        .level = f->SLSWindowIteratorGetLevel(iterator),
        .parentID = f->SLSWindowIteratorGetParentID(iterator),
        .tags = f->SLSWindowIteratorGetTags(iterator),
        .attributes = f->SLSWindowIteratorGetAttributes(iterator),
    };
    if (fastIterator) {
        info->isOrderedIn = (info->attributes & RNAttributeShown) != 0;
        info->frame = opt->SLSWindowIteratorGetBounds(iterator);
        info->ownerConnection = opt->SLSWindowIteratorGetOwner(iterator);
        pid_t pid = opt->SLSWindowIteratorGetPID(iterator);
        info->pid = pid > 0 ? pid : 0;
        info->spaceID = rn_window_space(info->windowID);
        derive(info);
    }
}

static void fill_fallback(const RNFunctions *f, int32_t cid, RNWindowInfo *infos, size_t count)
{
    RNOwnerCache cache[32];
    size_t cached = 0;
    for (size_t i = 0; i < count; i++) {
        RNWindowInfo *info = &infos[i];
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
}

static size_t next_pow2_win(size_t n)
{
    size_t cap = 16;
    while (cap < n) cap <<= 1;
    return cap;
}

RNStatus rn_copy_window_infos(const uint32_t *windowIDs, size_t count, RNWindowInfo *out)
{
    if (count && (!windowIDs || !out)) return RNStatusInvalidArgument;
    if (count > INT32_MAX) return RNStatusInvalidArgument;
    for (size_t i = 0; i < count; i++) out[i] = (RNWindowInfo){.windowID = windowIDs[i]};
    if (!count) return RNStatusSuccess;
    if (!rn_capabilities().windowQuery) return RNStatusUnavailable;

    const RNFunctions *f = rn_fn();
    const RNOptionalFunctions *opt = rn_opt_fn();
    bool fastIterator = has_fast_iterator(opt);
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

    if (count <= 8) {
        while (f->SLSWindowIteratorAdvance(iterator)) {
            RNWindowInfo found;
            fill_from_iterator(iterator, f, opt, fastIterator, &found);
            for (size_t i = 0; i < count; i++) {
                if (windowIDs[i] == found.windowID && !out[i].exists) out[i] = found;
            }
        }
    } else {
        size_t cap = next_pow2_win(count * 2);
        size_t mask = cap - 1;
        uint32_t stackKeys[256];
        size_t stackHead[256];
        size_t stackNext[128];
        uint32_t *keys = cap <= 256 ? stackKeys : calloc(cap, sizeof(uint32_t));
        size_t *head = cap <= 256 ? stackHead : malloc(cap * sizeof(size_t));
        size_t *next = count <= 128 ? stackNext : malloc(count * sizeof(size_t));
        if (keys == stackKeys) memset(stackKeys, 0, cap * sizeof(uint32_t));
        if (!keys || !head || !next) {
            if (keys != stackKeys) free(keys);
            if (head != stackHead) free(head);
            if (next != stackNext) free(next);
            CFRelease(iterator);
            CFRelease(query);
            return RNStatusNoMemory;
        }
        for (size_t i = count; i-- > 0;) {
            uint32_t wid = windowIDs[i];
            if (!wid) continue;
            size_t slot = (size_t)(wid * 2654435761u) & mask;
            while (keys[slot] != 0 && keys[slot] != wid) slot = (slot + 1) & mask;
            if (keys[slot] == 0) {
                keys[slot] = wid;
                next[i] = SIZE_MAX;
            } else {
                next[i] = head[slot];
            }
            head[slot] = i;
        }
        while (f->SLSWindowIteratorAdvance(iterator)) {
            uint32_t wid = f->SLSWindowIteratorGetWindowID(iterator);
            if (!wid) continue;
            size_t slot = (size_t)(wid * 2654435761u) & mask;
            while (keys[slot] != 0 && keys[slot] != wid) slot = (slot + 1) & mask;
            if (keys[slot] != wid) continue;
            RNWindowInfo found;
            fill_from_iterator(iterator, f, opt, fastIterator, &found);
            for (size_t idx = head[slot]; idx != SIZE_MAX; idx = next[idx]) {
                if (!out[idx].exists) out[idx] = found;
            }
        }
        if (keys != stackKeys) free(keys);
        if (head != stackHead) free(head);
        if (next != stackNext) free(next);
    }

    CFRelease(iterator);
    CFRelease(query);

    if (!fastIterator) fill_fallback(f, cid, out, count);
    return RNStatusSuccess;
}

typedef struct {
    uint32_t key;
    uint8_t flags;
} RNWinMapSlot;

static const uint8_t kSlotExtra = 1u << 0;
static const uint8_t kSlotInSpace = 1u << 1;
static const uint8_t kSlotEmitted = 1u << 2;

static RNWinMapSlot *win_map_find(RNWinMapSlot *slots, size_t mask, uint32_t wid, bool insert)
{
    size_t idx = (size_t)(wid * 2654435761u) & mask;
    while (slots[idx].key != 0) {
        if (slots[idx].key == wid) return &slots[idx];
        idx = (idx + 1) & mask;
    }
    if (!insert) return NULL;
    slots[idx].key = wid;
    slots[idx].flags = 0;
    return &slots[idx];
}

RNStatus rn_copy_all_window_infos(pid_t ownerPid, RNWindowListOptions options,
                                  const uint32_t *extraWindowIDs, size_t extraCount,
                                  RNWindowInfoList *out)
{
    if (!out) return RNStatusInvalidArgument;
    *out = (RNWindowInfoList){0};
    if (extraCount && !extraWindowIDs) return RNStatusInvalidArgument;
    RNCapabilities caps = rn_capabilities();
    if (!caps.spaces || !caps.windowQuery) return RNStatusUnavailable;

    const RNFunctions *f = rn_fn();
    const RNOptionalFunctions *opt = rn_opt_fn();
    bool fastIterator = has_fast_iterator(opt);
    int32_t cid = rn_main_connection();
    int32_t owner = 0;
    if (ownerPid) {
        owner = rn_connection_for_pid(ownerPid);
        if (!owner) return RNStatusNotFound;
    }

    CFArrayRef spaces = rn_copy_all_space_ids_array();
    CFArrayRef spaceWindows = NULL;
    if (spaces && CFArrayGetCount(spaces) > 0) {
        uint32_t queryOpts = (options & (RNWindowListMinimized | RNWindowListAppHidden | RNWindowListOrderedOut)) ? 0x7 : 0x2;
        uint64_t setTags = 0;
        uint64_t clearTags = 0;
        spaceWindows = f->SLSCopyWindowsWithOptionsAndTags(cid, (uint32_t)owner, spaces, queryOpts, &setTags, &clearTags);
    }
    if (spaces) CFRelease(spaces);

    CFIndex spaceWinCount = spaceWindows ? CFArrayGetCount(spaceWindows) : 0;
    if (spaceWinCount == 0 && extraCount == 0) {
        if (spaceWindows) CFRelease(spaceWindows);
        return RNStatusSuccess;
    }

    size_t maxTotal = (size_t)spaceWinCount + extraCount;
    size_t mapCap = next_pow2_win(maxTotal * 2);
    size_t mapMask = mapCap - 1;
    RNWinMapSlot stackMap[256];
    RNWinMapSlot *map = mapCap <= 256 ? stackMap : calloc(mapCap, sizeof(RNWinMapSlot));
    if (map == stackMap) memset(stackMap, 0, mapCap * sizeof(RNWinMapSlot));
    if (!map) {
        if (spaceWindows) CFRelease(spaceWindows);
        return RNStatusNoMemory;
    }

    CFArrayRef queryWindows = NULL;
    bool ownsQueryWindows = false;
    if (extraCount == 0) {
        queryWindows = spaceWindows;
    } else {
        for (size_t i = 0; i < extraCount; i++) {
            if (!extraWindowIDs[i]) continue;
            RNWinMapSlot *slot = win_map_find(map, mapMask, extraWindowIDs[i], true);
            slot->flags |= kSlotExtra;
        }
        CFMutableArrayRef mutableWindows = spaceWindows
            ? CFArrayCreateMutableCopy(kCFAllocatorDefault, (CFIndex)maxTotal, spaceWindows)
            : CFArrayCreateMutable(kCFAllocatorDefault, (CFIndex)extraCount, &kCFTypeArrayCallBacks);
        if (!mutableWindows) {
            if (map != stackMap) free(map);
            if (spaceWindows) CFRelease(spaceWindows);
            return RNStatusNoMemory;
        }
        for (CFIndex i = 0; i < spaceWinCount; i++) {
            uint32_t wid = (uint32_t)rn_number_u64(CFArrayGetValueAtIndex(spaceWindows, i));
            if (!wid) continue;
            RNWinMapSlot *slot = win_map_find(map, mapMask, wid, false);
            if (slot) slot->flags |= kSlotInSpace;
        }
        for (size_t i = 0; i < extraCount; i++) {
            uint32_t wid = extraWindowIDs[i];
            if (!wid) continue;
            RNWinMapSlot *slot = win_map_find(map, mapMask, wid, false);
            if (slot && !(slot->flags & kSlotInSpace)) {
                slot->flags |= kSlotInSpace;
                int32_t swid = (int32_t)wid;
                CFNumberRef num = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &swid);
                if (!num) {
                    CFRelease(mutableWindows);
                    if (map != stackMap) free(map);
                    if (spaceWindows) CFRelease(spaceWindows);
                    return RNStatusNoMemory;
                }
                CFArrayAppendValue(mutableWindows, num);
                CFRelease(num);
            }
        }
        queryWindows = mutableWindows;
        ownsQueryWindows = true;
    }

    CFIndex queryCount = queryWindows ? CFArrayGetCount(queryWindows) : 0;
    if (queryCount == 0) {
        if (ownsQueryWindows && queryWindows) CFRelease(queryWindows);
        if (spaceWindows) CFRelease(spaceWindows);
        if (map != stackMap) free(map);
        return RNStatusSuccess;
    }

    CFTypeRef query = f->SLSWindowQueryWindows(cid, queryWindows, (int32_t)queryCount);
    if (ownsQueryWindows) CFRelease(queryWindows);
    if (spaceWindows) CFRelease(spaceWindows);
    if (!query) {
        if (map != stackMap) free(map);
        return RNStatusFailed;
    }
    CFTypeRef iterator = f->SLSWindowQueryResultCopyWindows(query);
    if (!iterator) {
        CFRelease(query);
        if (map != stackMap) free(map);
        return RNStatusFailed;
    }

    RNWindowInfo *infos = malloc((size_t)queryCount * sizeof(RNWindowInfo));
    if (!infos) {
        CFRelease(iterator);
        CFRelease(query);
        if (map != stackMap) free(map);
        return RNStatusNoMemory;
    }

    size_t found = 0;
    while (f->SLSWindowIteratorAdvance(iterator) && found < (size_t)queryCount) {
        uint32_t wid = f->SLSWindowIteratorGetWindowID(iterator);
        if (!wid) continue;
        RNWinMapSlot *slot = win_map_find(map, mapMask, wid, true);
        if (slot->flags & kSlotEmitted) continue;
        slot->flags |= kSlotEmitted;
        bool isExtra = (slot->flags & kSlotExtra) != 0;
        if (!isExtra && !rn_window_listed(options, f->SLSWindowIteratorGetParentID(iterator),
                                          f->SLSWindowIteratorGetLevel(iterator),
                                          f->SLSWindowIteratorGetTags(iterator),
                                          f->SLSWindowIteratorGetAttributes(iterator))) {
            continue;
        }
        fill_from_iterator(iterator, f, opt, fastIterator, &infos[found]);
        found++;
    }

    CFRelease(iterator);
    CFRelease(query);
    if (map != stackMap) free(map);

    if (found == 0) {
        free(infos);
        return RNStatusSuccess;
    }
    if (!fastIterator) fill_fallback(f, cid, infos, found);
    out->infos = infos;
    out->count = found;
    return RNStatusSuccess;
}

void rn_window_info_list_free(RNWindowInfoList *list)
{
    if (!list) return;
    free(list->infos);
    *list = (RNWindowInfoList){0};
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
