#import "RNInternal.h"

#import <math.h>
#import <os/lock.h>
#import <os/log.h>
#import <stdatomic.h>
#import <stdlib.h>
#import <string.h>

@protocol RNVirtualDisplayDescriptor <NSObject>
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, copy) NSString *name;
@property (nonatomic) uint32_t maxPixelsWide;
@property (nonatomic) uint32_t maxPixelsHigh;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) uint32_t productID;
@property (nonatomic) uint32_t vendorID;
@property (nonatomic) uint32_t serialNum;
@end

@protocol RNVirtualDisplayMode <NSObject>
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)refreshRate;
@end

@protocol RNVirtualDisplaySettings <NSObject>
@property (nonatomic, copy) NSArray *modes;
@property (nonatomic) uint32_t hiDPI;
@end

@protocol RNVirtualDisplayObject <NSObject>
@property (nonatomic, readonly) CGDirectDisplayID displayID;
- (instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@end

struct RNVirtualDisplayRef {
    CFTypeRef display;
    CGDirectDisplayID displayID;
    uint32_t createdSerialNum;
};

typedef struct {
    RNPhysicalDisplayState *states;
    CGDisplayModeRef *modes;
    CGRect *bounds;
    size_t count;
} RNPhysicalDisplaySnapshot;

typedef enum {
    RNRestoreNoDrift = 0,
    RNRestoreSucceeded = 1,
    RNRestoreFailed = 2,
} RNRestoreOutcome;

typedef struct {
    uint64_t generation;
    CGDirectDisplayID vdid;
    bool expectOnline;
    bool sawVirtualTransition;
    bool settleScheduled;
    RNPhysicalDisplaySnapshot expected;
    bool active;
} RNDisplayRestoreGuard;

static atomic_bool g_fade_config_unsupported = false;
static os_unfair_lock g_guard_lock = OS_UNFAIR_LOCK_INIT;
static RNDisplayRestoreGuard *g_active_guard = NULL;
static uint64_t g_guard_generation = 0;

static dispatch_queue_t rn_virtual_display_descriptor_queue(void)
{
    static dispatch_queue_t queue = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.ring.virtual-display.descriptor", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static dispatch_queue_t rn_display_config_queue(void)
{
    static dispatch_queue_t queue = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.ring.virtual-display.config", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

bool rn_is_virtual_display(uint32_t displayID)
{
    if (displayID == 0) return false;
    return CGDisplayVendorNumber(displayID) == RNVirtualDisplayVendorID
        && CGDisplayModelNumber(displayID) == RNVirtualDisplayModelID;
}

CGRect rn_virtual_display_bounds(uint32_t displayID)
{
    if (displayID == 0) return CGRectNull;
    return CGDisplayBounds(displayID);
}

static int32_t normalize_rotation(int32_t rotation)
{
    int32_t mod = rotation % 360;
    return mod < 0 ? mod + 360 : mod;
}

static int32_t rounded_hz_from_millihz(int64_t refreshMilliHz)
{
    if (refreshMilliHz <= 0) return 0;
    return (int32_t)((refreshMilliHz + 500) / 1000);
}

static void fnv1a_update(uint32_t *hash, const void *bytes, size_t len)
{
    const uint8_t *p = (const uint8_t *)bytes;
    uint32_t h = *hash;
    for (size_t i = 0; i < len; i++) {
        h ^= (uint32_t)p[i];
        h *= 16777619u;
    }
    *hash = h;
}

static int compare_display_states(const void *lhs, const void *rhs)
{
    const RNPhysicalDisplayState *a = (const RNPhysicalDisplayState *)lhs;
    const RNPhysicalDisplayState *b = (const RNPhysicalDisplayState *)rhs;
    if (a->hasUUID != b->hasUUID) return a->hasUUID ? -1 : 1;
    if (a->hasUUID) {
        int cmp = memcmp(a->uuid, b->uuid, sizeof(a->uuid));
        if (cmp != 0) return cmp;
    }
    if (a->displayID < b->displayID) return -1;
    if (a->displayID > b->displayID) return 1;
    return 0;
}

static bool state_is_mirror_slave(const RNPhysicalDisplayState *d)
{
    return d->mirrorOfDisplayID != 0 || d->hasMirrorOfUUID;
}

uint32_t rn_virtual_display_serial_for_displays(const RNPhysicalDisplayState *displays, size_t count)
{
    uint32_t hash = 2166136261u;
    static const char tag[] = "ring-vd-v2";
    fnv1a_update(&hash, tag, sizeof(tag) - 1);

    RNPhysicalDisplayState stackBuf[16];
    RNPhysicalDisplayState *included = NULL;
    bool heapAllocated = false;
    size_t includedCount = 0;

    if (displays && count > 0) {
        if (count <= 16) {
            included = stackBuf;
        } else {
            included = calloc(count, sizeof(RNPhysicalDisplayState));
            heapAllocated = (included != NULL);
        }
        if (included) {
            for (size_t i = 0; i < count; i++) {
                const RNPhysicalDisplayState *d = &displays[i];
                if (!d->isActive && !state_is_mirror_slave(d)) continue;
                included[includedCount++] = *d;
            }
            if (includedCount > 1) {
                qsort(included, includedCount, sizeof(RNPhysicalDisplayState), compare_display_states);
            }
        }
    }

    uint64_t count64 = (uint64_t)includedCount;
    fnv1a_update(&hash, &count64, sizeof(count64));

    for (size_t i = 0; i < includedCount; i++) {
        const RNPhysicalDisplayState *d = &included[i];
        uint8_t hasUUID = d->hasUUID ? 1 : 0;
        uint8_t isMain = d->isMain ? 1 : 0;
        uint8_t isMirrorSlave = state_is_mirror_slave(d) ? 1 : 0;
        fnv1a_update(&hash, &hasUUID, sizeof(hasUUID));
        if (d->hasUUID) {
            fnv1a_update(&hash, d->uuid, sizeof(d->uuid));
        } else {
            fnv1a_update(&hash, &d->displayID, sizeof(d->displayID));
        }
        fnv1a_update(&hash, &isMain, sizeof(isMain));
        fnv1a_update(&hash, &isMirrorSlave, sizeof(isMirrorSlave));
        if (isMirrorSlave) {
            uint8_t hasMirrorUUID = d->hasMirrorOfUUID ? 1 : 0;
            fnv1a_update(&hash, &hasMirrorUUID, sizeof(hasMirrorUUID));
            if (d->hasMirrorOfUUID) {
                fnv1a_update(&hash, d->mirrorOfUUID, sizeof(d->mirrorOfUUID));
            } else {
                fnv1a_update(&hash, &d->mirrorOfDisplayID, sizeof(d->mirrorOfDisplayID));
            }
        } else {
            int32_t roundedHz = rounded_hz_from_millihz(d->refreshMilliHz);
            int32_t rotation = normalize_rotation(d->rotation);
            fnv1a_update(&hash, &d->width, sizeof(d->width));
            fnv1a_update(&hash, &d->height, sizeof(d->height));
            fnv1a_update(&hash, &d->pixelWidth, sizeof(d->pixelWidth));
            fnv1a_update(&hash, &d->pixelHeight, sizeof(d->pixelHeight));
            fnv1a_update(&hash, &roundedHz, sizeof(roundedHz));
            fnv1a_update(&hash, &d->originX, sizeof(d->originX));
            fnv1a_update(&hash, &d->originY, sizeof(d->originY));
            fnv1a_update(&hash, &rotation, sizeof(rotation));
        }
    }

    if (heapAllocated) free(included);
    if (hash < 2) hash += 2;
    return hash;
}

static bool modes_equal(const RNPhysicalDisplayState *a, const RNPhysicalDisplayState *b)
{
    return a->ioDisplayModeID == b->ioDisplayModeID
        && a->width == b->width
        && a->height == b->height
        && a->pixelWidth == b->pixelWidth
        && a->pixelHeight == b->pixelHeight
        && a->refreshMilliHz == b->refreshMilliHz
        && a->modeIOFlags == b->modeIOFlags;
}

static const RNPhysicalDisplayState *find_matching_state(const RNPhysicalDisplayState *needle,
                                                         const RNPhysicalDisplayState *haystack,
                                                         size_t count)
{
    if (!needle || !haystack || count == 0) return NULL;
    if (needle->hasUUID) {
        for (size_t i = 0; i < count; i++) {
            if (haystack[i].hasUUID && memcmp(needle->uuid, haystack[i].uuid, sizeof(needle->uuid)) == 0) {
                return &haystack[i];
            }
        }
        return NULL;
    }
    for (size_t i = 0; i < count; i++) {
        if (haystack[i].displayID == needle->displayID && needle->displayID != 0) {
            return &haystack[i];
        }
    }
    return NULL;
}

static const RNPhysicalDisplayState *find_matching_mirror_master(const RNPhysicalDisplayState *slave,
                                                                 const RNPhysicalDisplayState *haystack,
                                                                 size_t count)
{
    if (!slave || !haystack || count == 0) return NULL;
    if (slave->hasMirrorOfUUID) {
        for (size_t i = 0; i < count; i++) {
            if (haystack[i].hasUUID
                && memcmp(slave->mirrorOfUUID, haystack[i].uuid, sizeof(slave->mirrorOfUUID)) == 0) {
                return &haystack[i];
            }
        }
        return NULL;
    }
    if (slave->mirrorOfDisplayID == 0) return NULL;
    for (size_t i = 0; i < count; i++) {
        if (haystack[i].displayID == slave->mirrorOfDisplayID) {
            return &haystack[i];
        }
    }
    return NULL;
}

static bool mirror_target_matches(const RNPhysicalDisplayState *cur, const RNPhysicalDisplayState *master)
{
    if (cur->mirrorOfDisplayID != 0 && master->displayID != 0 && cur->mirrorOfDisplayID == master->displayID) {
        return true;
    }
    if (cur->hasMirrorOfUUID && master->hasUUID
        && memcmp(cur->mirrorOfUUID, master->uuid, sizeof(cur->mirrorOfUUID)) == 0) {
        return true;
    }
    return false;
}

bool rn_physical_displays_drifted(const RNPhysicalDisplayState *expected,
                                  size_t expectedCount,
                                  const RNPhysicalDisplayState *current,
                                  size_t currentCount)
{
    if (!expected || expectedCount == 0 || !current || currentCount == 0) return false;
    if (expectedCount != currentCount) return false;

    for (size_t i = 0; i < expectedCount; i++) {
        const RNPhysicalDisplayState *exp = &expected[i];
        const RNPhysicalDisplayState *cur = find_matching_state(exp, current, currentCount);
        if (!cur) return false;
        bool expInactive = !exp->isActive && !state_is_mirror_slave(exp);
        bool curInactive = !cur->isActive && !state_is_mirror_slave(cur);
        if (expInactive != curInactive) return false;
    }
    for (size_t i = 0; i < currentCount; i++) {
        if (!find_matching_state(&current[i], expected, expectedCount)) return false;
    }

    for (size_t i = 0; i < expectedCount; i++) {
        const RNPhysicalDisplayState *exp = &expected[i];
        const RNPhysicalDisplayState *cur = find_matching_state(exp, current, currentCount);
        if (!cur) return false;

        if (state_is_mirror_slave(exp)) {
            const RNPhysicalDisplayState *master = find_matching_mirror_master(exp, current, currentCount);
            if (!master) continue;
            if (!mirror_target_matches(cur, master)) return true;
            continue;
        }

        if (!exp->isActive) continue;
        if (state_is_mirror_slave(cur)) return true;
        if (exp->hasMode && (!cur->hasMode || !modes_equal(exp, cur))) return true;
        if (cur->originX != exp->originX || cur->originY != exp->originY) return true;
    }
    return false;
}

static bool copy_display_uuid(CGDirectDisplayID displayID, uint8_t outUUID[16])
{
    if (displayID == 0) return false;
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(displayID);
    if (!uuid) return false;
    CFUUIDBytes bytes = CFUUIDGetUUIDBytes(uuid);
    CFRelease(uuid);
    memcpy(outUUID, &bytes, sizeof(bytes));
    return true;
}

static void free_physical_snapshot(RNPhysicalDisplaySnapshot *snapshot)
{
    if (!snapshot) return;
    if (snapshot->modes) {
        for (size_t i = 0; i < snapshot->count; i++) {
            if (snapshot->modes[i]) CGDisplayModeRelease(snapshot->modes[i]);
        }
        free(snapshot->modes);
        snapshot->modes = NULL;
    }
    free(snapshot->states);
    snapshot->states = NULL;
    free(snapshot->bounds);
    snapshot->bounds = NULL;
    snapshot->count = 0;
}

static RNPhysicalDisplaySnapshot capture_physical_displays(CGDirectDisplayID excludeID)
{
    RNPhysicalDisplaySnapshot snapshot = {0};
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(0, NULL, &count) != kCGErrorSuccess || count == 0) return snapshot;

    CGDirectDisplayID stackList[32];
    uint32_t capacity = count + 4;
    CGDirectDisplayID *list = stackList;
    bool heapList = false;
    if (capacity > 32) {
        list = calloc(capacity, sizeof(CGDirectDisplayID));
        if (!list) return snapshot;
        heapList = true;
    }

    uint32_t actual = 0;
    if (CGGetOnlineDisplayList(capacity, list, &actual) != kCGErrorSuccess || actual == 0) {
        if (heapList) free(list);
        return snapshot;
    }

    snapshot.states = calloc(actual, sizeof(RNPhysicalDisplayState));
    snapshot.modes = calloc(actual, sizeof(CGDisplayModeRef));
    snapshot.bounds = calloc(actual, sizeof(CGRect));
    if (!snapshot.states || !snapshot.modes || !snapshot.bounds) {
        if (heapList) free(list);
        free_physical_snapshot(&snapshot);
        return snapshot;
    }

    for (uint32_t i = 0; i < actual; i++) {
        CGDirectDisplayID candidate = list[i];
        if (candidate == excludeID || rn_is_virtual_display(candidate)) continue;

        size_t idx = snapshot.count++;
        RNPhysicalDisplayState *state = &snapshot.states[idx];
        state->displayID = candidate;
        state->hasUUID = copy_display_uuid(candidate, state->uuid);
        state->isActive = CGDisplayIsActive(candidate);
        state->isMain = CGDisplayIsMain(candidate);

        CGDirectDisplayID mirrorOf = CGDisplayMirrorsDisplay(candidate);
        if (mirrorOf != kCGNullDirectDisplay && mirrorOf != candidate) {
            state->mirrorOfDisplayID = mirrorOf;
            state->hasMirrorOfUUID = copy_display_uuid(mirrorOf, state->mirrorOfUUID);
        }

        CGDisplayModeRef mode = CGDisplayCopyDisplayMode(candidate);
        snapshot.modes[idx] = mode;
        if (mode) {
            state->hasMode = true;
            state->ioDisplayModeID = CGDisplayModeGetIODisplayModeID(mode);
            state->width = (uint32_t)CGDisplayModeGetWidth(mode);
            state->height = (uint32_t)CGDisplayModeGetHeight(mode);
            state->pixelWidth = (uint32_t)CGDisplayModeGetPixelWidth(mode);
            state->pixelHeight = (uint32_t)CGDisplayModeGetPixelHeight(mode);
            double rate = CGDisplayModeGetRefreshRate(mode);
            state->refreshMilliHz = isfinite(rate) ? llround(rate * 1000.0) : 0;
            state->modeIOFlags = CGDisplayModeGetIOFlags(mode);
        }

        CGRect bounds = CGDisplayBounds(candidate);
        snapshot.bounds[idx] = bounds;
        if (!CGRectIsNull(bounds) && !CGRectIsEmpty(bounds) && !CGRectIsInfinite(bounds)) {
            state->originX = (int32_t)llround(CGRectGetMinX(bounds));
            state->originY = (int32_t)llround(CGRectGetMinY(bounds));
        }
        double rot = CGDisplayRotation(candidate);
        state->rotation = isfinite(rot) ? normalize_rotation((int32_t)llround(rot)) : 0;
    }

    if (heapList) free(list);
    return snapshot;
}

static bool anchor_origin_from_snapshot(const RNPhysicalDisplaySnapshot *snapshot,
                                        int32_t *outOriginX,
                                        int32_t *outOriginY)
{
    if (!snapshot || snapshot->count == 0) return false;
    for (int pass = 0; pass < 2; pass++) {
        bool requireActive = (pass == 0);
        bool hasChosen = false;
        CGRect chosen = CGRectNull;
        for (size_t i = 0; i < snapshot->count; i++) {
            const RNPhysicalDisplayState *state = &snapshot->states[i];
            if (requireActive && (!state->isActive || state_is_mirror_slave(state))) continue;
            CGRect bounds = snapshot->bounds[i];
            if (CGRectIsNull(bounds) || CGRectIsEmpty(bounds) || CGRectIsInfinite(bounds)) continue;
            if (!hasChosen) {
                chosen = bounds;
                hasChosen = true;
            } else {
                double candidateMaxX = CGRectGetMaxX(bounds);
                double chosenMaxX = CGRectGetMaxX(chosen);
                double candidateMaxY = CGRectGetMaxY(bounds);
                double chosenMaxY = CGRectGetMaxY(chosen);
                if (candidateMaxX > chosenMaxX
                    || (candidateMaxX == chosenMaxX && candidateMaxY > chosenMaxY)) {
                    chosen = bounds;
                }
            }
        }
        if (hasChosen) {
            *outOriginX = (int32_t)llround(CGRectGetMaxX(chosen));
            *outOriginY = (int32_t)llround(CGRectGetMaxY(chosen));
            return true;
        }
    }
    return false;
}

static CGDisplayModeRef copy_matching_display_mode(CGDirectDisplayID displayID,
                                                   const RNPhysicalDisplayState *target,
                                                   CGDisplayModeRef fallbackMode)
{
    if (!target || !target->hasMode) return NULL;
    CFArrayRef modes = NULL;
    @autoreleasepool {
        NSDictionary *options = @{ (__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES };
        modes = CGDisplayCopyAllDisplayModes(displayID, (__bridge CFDictionaryRef)options);
    }
    CGDisplayModeRef exactIDMatch = NULL;
    CGDisplayModeRef exactFieldMatch = NULL;
    CGDisplayModeRef roundedHzMatch = NULL;

    if (modes) {
        CFIndex count = CFArrayGetCount(modes);
        int32_t targetHz = rounded_hz_from_millihz(target->refreshMilliHz);
        for (CFIndex i = 0; i < count; i++) {
            CGDisplayModeRef candidate = (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, i);
            if (!candidate) continue;
            uint32_t w = (uint32_t)CGDisplayModeGetWidth(candidate);
            uint32_t h = (uint32_t)CGDisplayModeGetHeight(candidate);
            uint32_t pw = (uint32_t)CGDisplayModeGetPixelWidth(candidate);
            uint32_t ph = (uint32_t)CGDisplayModeGetPixelHeight(candidate);
            if (w != target->width || h != target->height || pw != target->pixelWidth || ph != target->pixelHeight) {
                continue;
            }
            int32_t modeID = CGDisplayModeGetIODisplayModeID(candidate);
            double rate = CGDisplayModeGetRefreshRate(candidate);
            int64_t milliHz = isfinite(rate) ? llround(rate * 1000.0) : 0;
            uint32_t flags = CGDisplayModeGetIOFlags(candidate);

            if (!exactIDMatch && modeID == target->ioDisplayModeID) {
                exactIDMatch = candidate;
            }
            if (!exactFieldMatch && milliHz == target->refreshMilliHz && flags == target->modeIOFlags) {
                exactFieldMatch = candidate;
            }
            if (!roundedHzMatch && rounded_hz_from_millihz(milliHz) == targetHz) {
                roundedHzMatch = candidate;
            }
        }
    }

    CGDisplayModeRef chosen = exactIDMatch ?: (exactFieldMatch ?: roundedHzMatch);
    CGDisplayModeRef retained = chosen ? CGDisplayModeRetain(chosen) : NULL;
    if (modes) CFRelease(modes);
    if (!retained && fallbackMode && displayID == target->displayID) {
        retained = CGDisplayModeRetain(fallbackMode);
    }
    return retained;
}

static CGError commit_display_config(bool suppressFade,
                                     CGConfigureOption option,
                                     CGError (^configure)(CGDisplayConfigRef cfg))
{
    CGDisplayConfigRef cfg = NULL;
    CGError err = CGBeginDisplayConfiguration(&cfg);
    if (err != kCGErrorSuccess) return err;
    if (!cfg) return kCGErrorFailure;

    if (suppressFade) {
        err = CGConfigureDisplayFadeEffect(cfg, 0, 0, 0, 0, 0);
        if (err != kCGErrorSuccess) {
            CGCancelDisplayConfiguration(cfg);
            return err;
        }
    }
    err = configure(cfg);
    if (err != kCGErrorSuccess) {
        CGCancelDisplayConfiguration(cfg);
        return err;
    }
    return CGCompleteDisplayConfiguration(cfg, option);
}

static CGError apply_display_config(bool persist, CGError (^configure)(CGDisplayConfigRef cfg))
{
    bool suppressFade = !atomic_load(&g_fade_config_unsupported);
    CGConfigureOption primaryOption = persist ? kCGConfigurePermanently : kCGConfigureForSession;
    CGError err = commit_display_config(suppressFade, primaryOption, configure);
    if (err == kCGErrorNotImplemented && suppressFade) {
        atomic_store(&g_fade_config_unsupported, true);
        suppressFade = false;
        err = commit_display_config(false, primaryOption, configure);
    }
    if (err != kCGErrorSuccess && persist) {
        err = commit_display_config(suppressFade, kCGConfigureForSession, configure);
        if (err == kCGErrorNotImplemented && suppressFade) {
            atomic_store(&g_fade_config_unsupported, true);
            err = commit_display_config(false, kCGConfigureForSession, configure);
        }
    }
    return err;
}

static CGError run_physical_restore_transaction(const RNPhysicalDisplaySnapshot *expected,
                                                const RNPhysicalDisplaySnapshot *current,
                                                CGDisplayModeRef *resolvedModes,
                                                CGDirectDisplayID vdid,
                                                bool includeVirtualOrigin,
                                                int32_t anchorX,
                                                int32_t anchorY)
{
    return apply_display_config(true, ^CGError(CGDisplayConfigRef cfg) {
        if (vdid != 0 && CGDisplayMirrorsDisplay(vdid) != kCGNullDirectDisplay) {
            CGError err = CGConfigureDisplayMirrorOfDisplay(cfg, vdid, kCGNullDirectDisplay);
            if (err != kCGErrorSuccess) return err;
        }

        for (size_t i = 0; i < expected->count; i++) {
            const RNPhysicalDisplayState *exp = &expected->states[i];
            const RNPhysicalDisplayState *cur = find_matching_state(exp, current->states, current->count);
            if (!cur || cur->mirrorOfDisplayID == 0) continue;

            bool shouldUnmirror = !state_is_mirror_slave(exp);
            if (!shouldUnmirror) {
                const RNPhysicalDisplayState *master = find_matching_mirror_master(exp, current->states, current->count);
                shouldUnmirror = (!master || master->displayID == 0 || cur->mirrorOfDisplayID != master->displayID);
            }
            if (shouldUnmirror) {
                CGError err = CGConfigureDisplayMirrorOfDisplay(cfg, cur->displayID, kCGNullDirectDisplay);
                if (err != kCGErrorSuccess) return err;
            }
        }

        for (int mainPass = 0; mainPass < 2; mainPass++) {
            bool wantMain = (mainPass == 0);
            for (size_t i = 0; i < expected->count; i++) {
                const RNPhysicalDisplayState *exp = &expected->states[i];
                if (!exp->isActive || state_is_mirror_slave(exp)) continue;
                bool isMain = exp->isMain || (exp->originX == 0 && exp->originY == 0);
                if (isMain != wantMain) continue;

                const RNPhysicalDisplayState *cur = find_matching_state(exp, current->states, current->count);
                if (!cur) continue;

                bool wasMirrored = state_is_mirror_slave(cur);
                if (resolvedModes[i] && (wasMirrored || !cur->hasMode || !modes_equal(exp, cur))) {
                    CGError err = CGConfigureDisplayWithDisplayMode(cfg, cur->displayID, resolvedModes[i], NULL);
                    if (err != kCGErrorSuccess) return err;
                }
                CGError err = CGConfigureDisplayOrigin(cfg, cur->displayID, exp->originX, exp->originY);
                if (err != kCGErrorSuccess) return err;
            }
        }

        if (includeVirtualOrigin && vdid != 0 && CGDisplayIsOnline(vdid)) {
            CGError err = CGConfigureDisplayOrigin(cfg, vdid, anchorX, anchorY);
            if (err != kCGErrorSuccess) return err;
        }

        for (size_t i = 0; i < expected->count; i++) {
            const RNPhysicalDisplayState *exp = &expected->states[i];
            if (!state_is_mirror_slave(exp)) continue;
            const RNPhysicalDisplayState *cur = find_matching_state(exp, current->states, current->count);
            const RNPhysicalDisplayState *master = find_matching_mirror_master(exp, current->states, current->count);
            if (!cur || !master || master->displayID == 0) continue;
            if (cur->mirrorOfDisplayID != master->displayID) {
                CGError err = CGConfigureDisplayMirrorOfDisplay(cfg, cur->displayID, master->displayID);
                if (err != kCGErrorSuccess) return err;
            }
        }

        return kCGErrorSuccess;
    });
}

static RNRestoreOutcome restore_physical_displays_if_drifted(const RNPhysicalDisplaySnapshot *expected,
                                                             CGDirectDisplayID vdid)
{
    if (!expected || expected->count == 0) return RNRestoreNoDrift;
    RNPhysicalDisplaySnapshot current = capture_physical_displays(vdid);
    if (!rn_physical_displays_drifted(expected->states, expected->count, current.states, current.count)) {
        free_physical_snapshot(&current);
        return RNRestoreNoDrift;
    }

    CGDisplayModeRef *resolvedModes = calloc(expected->count, sizeof(CGDisplayModeRef));
    if (!resolvedModes) {
        free_physical_snapshot(&current);
        return RNRestoreFailed;
    }
    for (size_t i = 0; i < expected->count; i++) {
        const RNPhysicalDisplayState *exp = &expected->states[i];
        if (!exp->isActive || state_is_mirror_slave(exp) || !exp->hasMode) continue;
        const RNPhysicalDisplayState *cur = find_matching_state(exp, current.states, current.count);
        if (!cur) continue;
        resolvedModes[i] = copy_matching_display_mode(cur->displayID, exp, expected->modes[i]);
    }

    int32_t anchorX = 0;
    int32_t anchorY = 0;
    bool hasAnchor = (vdid != 0) && CGDisplayIsOnline(vdid)
        && anchor_origin_from_snapshot(expected, &anchorX, &anchorY);

    CGError err = run_physical_restore_transaction(expected, &current, resolvedModes,
                                                   vdid, hasAnchor, anchorX, anchorY);
    if (err != kCGErrorSuccess && hasAnchor) {
        err = run_physical_restore_transaction(expected, &current, resolvedModes,
                                               vdid, false, 0, 0);
    }
    if (err != kCGErrorSuccess) {
        os_log_error(OS_LOG_DEFAULT, "ring: failed to restore drifted physical display configuration (CGError=%d)", err);
    }

    for (size_t i = 0; i < expected->count; i++) {
        if (resolvedModes[i]) CGDisplayModeRelease(resolvedModes[i]);
    }
    free(resolvedModes);
    free_physical_snapshot(&current);
    return err == kCGErrorSuccess ? RNRestoreSucceeded : RNRestoreFailed;
}

static void destroy_guard(RNDisplayRestoreGuard *guard)
{
    if (!guard) return;
    free_physical_snapshot(&guard->expected);
    free(guard);
}

static void disarm_active_guard_on_config_queue(void)
{
    RNDisplayRestoreGuard *stale = NULL;
    os_unfair_lock_lock(&g_guard_lock);
    g_guard_generation++;
    if (g_active_guard) {
        stale = g_active_guard;
        stale->active = false;
        g_active_guard = NULL;
    }
    os_unfair_lock_unlock(&g_guard_lock);
    destroy_guard(stale);
}

static void disarm_active_guard(void)
{
    dispatch_sync(rn_display_config_queue(), ^{
        disarm_active_guard_on_config_queue();
    });
}

static bool virtual_display_reached_target(CGDirectDisplayID vdid, bool expectOnline)
{
    if (!expectOnline) return !CGDisplayIsOnline(vdid);
    if (!CGDisplayIsOnline(vdid)) return false;
    CGRect bounds = CGDisplayBounds(vdid);
    return !CGRectIsNull(bounds) && !CGRectIsEmpty(bounds) && !CGRectIsInfinite(bounds);
}

static void evaluate_restore_guard_on_config_queue(uint64_t generation, bool finalize)
{
    CGDirectDisplayID vdid = 0;
    bool expectOnline = false;

    os_unfair_lock_lock(&g_guard_lock);
    if (g_active_guard && g_active_guard->active && g_active_guard->generation == generation) {
        vdid = g_active_guard->vdid;
        expectOnline = g_active_guard->expectOnline;
    }
    os_unfair_lock_unlock(&g_guard_lock);

    if (vdid == 0) return;

    bool ready = virtual_display_reached_target(vdid, expectOnline);
    if (!ready && !finalize) return;

    RNDisplayRestoreGuard *finished = NULL;
    bool scheduleSettle = false;

    if (ready) {
        RNRestoreOutcome outcome = RNRestoreNoDrift;
        os_unfair_lock_lock(&g_guard_lock);
        RNDisplayRestoreGuard *guard = (g_active_guard && g_active_guard->active && g_active_guard->generation == generation)
            ? g_active_guard
            : NULL;
        if (guard) {
            guard->sawVirtualTransition = true;
        }
        os_unfair_lock_unlock(&g_guard_lock);
        if (!guard) return;

        outcome = restore_physical_displays_if_drifted(&guard->expected, expectOnline ? vdid : 0);

        os_unfair_lock_lock(&g_guard_lock);
        if (g_active_guard == guard && guard->active && guard->generation == generation) {
            if (outcome == RNRestoreSucceeded || finalize) {
                g_active_guard = NULL;
                guard->active = false;
                finished = guard;
            } else if (!guard->settleScheduled) {
                guard->settleScheduled = true;
                scheduleSettle = true;
            }
        }
        os_unfair_lock_unlock(&g_guard_lock);
    } else if (finalize) {
        os_unfair_lock_lock(&g_guard_lock);
        if (g_active_guard && g_active_guard->active && g_active_guard->generation == generation) {
            finished = g_active_guard;
            finished->active = false;
            g_active_guard = NULL;
        }
        os_unfair_lock_unlock(&g_guard_lock);
    }

    destroy_guard(finished);
    if (scheduleSettle) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)),
                       rn_display_config_queue(), ^{
            evaluate_restore_guard_on_config_queue(generation, true);
        });
    }
}

static void virtual_display_reconfig_callback(CGDirectDisplayID display,
                                              CGDisplayChangeSummaryFlags flags,
                                              void *userInfo)
{
    (void)userInfo;
    if (flags & kCGDisplayBeginConfigurationFlag) return;

    uint64_t gen = 0;
    os_unfair_lock_lock(&g_guard_lock);
    if (g_active_guard && g_active_guard->active) {
        CGDirectDisplayID targetVdid = g_active_guard->vdid;
        bool expectOnline = g_active_guard->expectOnline;
        CGDisplayChangeSummaryFlags transitionMask = expectOnline
            ? (kCGDisplayAddFlag | kCGDisplayEnabledFlag)
            : (kCGDisplayRemoveFlag | kCGDisplayDisabledFlag);
        bool isVirtualTransition = (display == targetVdid) && ((flags & transitionMask) != 0);
        if (isVirtualTransition) {
            g_active_guard->sawVirtualTransition = true;
            gen = g_active_guard->generation;
        } else if (g_active_guard->sawVirtualTransition && display != targetVdid) {
            gen = g_active_guard->generation;
        }
    }
    os_unfair_lock_unlock(&g_guard_lock);

    if (gen != 0) {
        dispatch_async(rn_display_config_queue(), ^{
            evaluate_restore_guard_on_config_queue(gen, false);
        });
    }
}

static void ensure_reconfig_callback_registered(void)
{
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CGDisplayRegisterReconfigurationCallback(virtual_display_reconfig_callback, NULL);
    });
}

static uint64_t arm_restore_guard_on_config_queue(RNPhysicalDisplaySnapshot *expectedOwnership,
                                                  CGDirectDisplayID vdid,
                                                  bool expectOnline,
                                                  uint64_t timeoutMs)
{
    if (!expectedOwnership || expectedOwnership->count == 0 || vdid == 0) return 0;

    RNDisplayRestoreGuard *guard = calloc(1, sizeof(RNDisplayRestoreGuard));
    if (!guard) return 0;

    guard->vdid = vdid;
    guard->expectOnline = expectOnline;
    guard->expected = *expectedOwnership;
    memset(expectedOwnership, 0, sizeof(*expectedOwnership));
    guard->active = true;

    RNDisplayRestoreGuard *stale = NULL;
    uint64_t gen = 0;
    os_unfair_lock_lock(&g_guard_lock);
    gen = ++g_guard_generation;
    guard->generation = gen;
    if (g_active_guard) {
        stale = g_active_guard;
        stale->active = false;
    }
    g_active_guard = guard;
    os_unfair_lock_unlock(&g_guard_lock);

    destroy_guard(stale);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeoutMs * NSEC_PER_MSEC)),
                   rn_display_config_queue(), ^{
        evaluate_restore_guard_on_config_queue(gen, true);
    });
    return gen;
}

static uint64_t arm_restore_guard(RNPhysicalDisplaySnapshot *expectedOwnership,
                                  CGDirectDisplayID vdid,
                                  bool expectOnline,
                                  uint64_t timeoutMs)
{
    __block uint64_t gen = 0;
    dispatch_sync(rn_display_config_queue(), ^{
        gen = arm_restore_guard_on_config_queue(expectedOwnership, vdid, expectOnline, timeoutMs);
    });
    return gen;
}

RNVirtualDisplayHandle rn_virtual_display_create(uint32_t width, uint32_t height, bool hiDPI)
{
    if (width == 0 || height == 0) return NULL;
    disarm_active_guard();
    ensure_reconfig_callback_registered();

    RNPhysicalDisplaySnapshot before = capture_physical_displays(0);
    uint32_t serialNum = rn_virtual_display_serial_for_displays(before.states, before.count);
    RNVirtualDisplayHandle result = NULL;
    uint64_t armedGeneration = 0;

    @autoreleasepool {
        Class descriptorClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
        Class displayClass = NSClassFromString(@"CGVirtualDisplay");
        Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
        Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
        id<RNVirtualDisplayDescriptor> descriptor = descriptorClass ? [[descriptorClass alloc] init] : nil;
        if (descriptor && displayClass && settingsClass && modeClass) {
            descriptor.name = @"Ring Agent Display";
            descriptor.vendorID = RNVirtualDisplayVendorID;
            descriptor.productID = RNVirtualDisplayModelID;
            descriptor.serialNum = serialNum;
            descriptor.sizeInMillimeters = CGSizeMake(480, 270);
            descriptor.maxPixelsWide = hiDPI ? width * 2 : width;
            descriptor.maxPixelsHigh = hiDPI ? height * 2 : height;
            descriptor.queue = rn_virtual_display_descriptor_queue();

            id<RNVirtualDisplayObject> display = [(id<RNVirtualDisplayObject>)[displayClass alloc] initWithDescriptor:descriptor];
            id<RNVirtualDisplayMode> mode = display
                ? [(id<RNVirtualDisplayMode>)[modeClass alloc] initWithWidth:width height:height refreshRate:60.0]
                : nil;
            id<RNVirtualDisplaySettings> settings = mode ? [[settingsClass alloc] init] : nil;
            if (settings) {
                settings.hiDPI = hiDPI ? 1 : 0;
                settings.modes = @[mode];
                CGDirectDisplayID preVdid = display.displayID;
                if (preVdid != 0 && before.count > 0) {
                    armedGeneration = arm_restore_guard(&before, preVdid, true, 1200);
                }
                if ([display applySettings:settings] && display.displayID != 0) {
                    CGDirectDisplayID vdid = display.displayID;
                    result = calloc(1, sizeof(struct RNVirtualDisplayRef));
                    if (result) {
                        result->display = CFBridgingRetain(display);
                        result->displayID = vdid;
                        result->createdSerialNum = serialNum;
                        if (armedGeneration != 0 && vdid != preVdid) {
                            os_unfair_lock_lock(&g_guard_lock);
                            if (g_active_guard && g_active_guard->generation == armedGeneration) {
                                g_active_guard->vdid = vdid;
                            }
                            os_unfair_lock_unlock(&g_guard_lock);
                        } else if (armedGeneration == 0 && before.count > 0) {
                            armedGeneration = arm_restore_guard(&before, vdid, true, 1200);
                        }
                        if (armedGeneration != 0) {
                            dispatch_sync(rn_display_config_queue(), ^{
                                evaluate_restore_guard_on_config_queue(armedGeneration, false);
                            });
                        }
                    } else if (armedGeneration != 0) {
                        disarm_active_guard();
                    }
                } else if (armedGeneration != 0) {
                    disarm_active_guard();
                }
            }
        }
    }

    free_physical_snapshot(&before);
    return result;
}

uint32_t rn_virtual_display_id(RNVirtualDisplayHandle handle)
{
    return handle ? handle->displayID : 0;
}

bool rn_virtual_display_reposition(RNVirtualDisplayHandle handle)
{
    if (!handle || handle->displayID == 0) return false;
    CGDirectDisplayID vdid = handle->displayID;
    uint32_t createdSerial = handle->createdSerialNum;

    __block bool succeeded = false;
    dispatch_sync(rn_display_config_queue(), ^{
        if (!CGDisplayIsOnline(vdid)) return;

        RNPhysicalDisplaySnapshot physical = capture_physical_displays(vdid);
        int32_t originX = 0;
        int32_t originY = 0;
        if (!anchor_origin_from_snapshot(&physical, &originX, &originY)) {
            free_physical_snapshot(&physical);
            return;
        }

        CGRect currentBounds = CGDisplayBounds(vdid);
        if (!CGRectIsNull(currentBounds)
            && !CGRectIsEmpty(currentBounds)
            && !CGRectIsInfinite(currentBounds)
            && CGDisplayMirrorsDisplay(vdid) == kCGNullDirectDisplay
            && llround(CGRectGetMinX(currentBounds)) == originX
            && llround(CGRectGetMinY(currentBounds)) == originY) {
            free_physical_snapshot(&physical);
            succeeded = true;
            return;
        }

        uint32_t currentSerial = rn_virtual_display_serial_for_displays(physical.states, physical.count);
        free_physical_snapshot(&physical);

        bool persist = (currentSerial == createdSerial);
        CGError err = apply_display_config(persist, ^CGError(CGDisplayConfigRef cfg) {
            if (CGDisplayMirrorsDisplay(vdid) != kCGNullDirectDisplay) {
                CGError mirrorErr = CGConfigureDisplayMirrorOfDisplay(cfg, vdid, kCGNullDirectDisplay);
                if (mirrorErr != kCGErrorSuccess) return mirrorErr;
            }
            return CGConfigureDisplayOrigin(cfg, vdid, originX, originY);
        });
        succeeded = (err == kCGErrorSuccess);
    });
    return succeeded;
}

void rn_virtual_display_destroy(RNVirtualDisplayHandle handle)
{
    if (!handle) return;
    disarm_active_guard();
    ensure_reconfig_callback_registered();

    CGDirectDisplayID vdid = handle->displayID;
    bool wasOnline = (vdid != 0) && CGDisplayIsOnline(vdid);
    uint64_t armedGeneration = 0;
    if (wasOnline) {
        RNPhysicalDisplaySnapshot before = capture_physical_displays(vdid);
        if (before.count > 0) {
            armedGeneration = arm_restore_guard(&before, vdid, false, 2000);
        }
        free_physical_snapshot(&before);
    }

    @autoreleasepool {
        if (handle->display) {
            CFBridgingRelease(handle->display);
            handle->display = NULL;
        }
    }
    handle->displayID = 0;
    free(handle);

    if (armedGeneration != 0) {
        dispatch_sync(rn_display_config_queue(), ^{
            evaluate_restore_guard_on_config_queue(armedGeneration, false);
        });
    }
}

bool rn_virtual_display_has_pending_restore_guard(void)
{
    os_unfair_lock_lock(&g_guard_lock);
    bool pending = (g_active_guard != NULL && g_active_guard->active);
    os_unfair_lock_unlock(&g_guard_lock);
    return pending;
}
