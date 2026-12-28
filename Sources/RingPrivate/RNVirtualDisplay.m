#import "RNInternal.h"

#import <math.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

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

uint32_t rn_virtual_display_serial_for_displays(const RNPhysicalDisplayState *displays, size_t count)
{
    uint32_t hash = 2166136261u;
    static const char tag[] = "ring-vd-v2";
    fnv1a_update(&hash, tag, sizeof(tag) - 1);
    uint64_t count64 = (uint64_t)count;
    fnv1a_update(&hash, &count64, sizeof(count64));

    if (displays && count > 0) {
        RNPhysicalDisplayState *sorted = calloc(count, sizeof(RNPhysicalDisplayState));
        if (sorted) {
            memcpy(sorted, displays, count * sizeof(RNPhysicalDisplayState));
            qsort(sorted, count, sizeof(RNPhysicalDisplayState), compare_display_states);
            for (size_t i = 0; i < count; i++) {
                const RNPhysicalDisplayState *d = &sorted[i];
                uint8_t hasUUID = d->hasUUID ? 1 : 0;
                uint8_t isActive = d->isActive ? 1 : 0;
                uint8_t isMain = d->isMain ? 1 : 0;
                uint8_t isMirrorSlave = (d->mirrorOfDisplayID != 0 || d->hasMirrorOfUUID) ? 1 : 0;
                fnv1a_update(&hash, &hasUUID, sizeof(hasUUID));
                if (d->hasUUID) {
                    fnv1a_update(&hash, d->uuid, sizeof(d->uuid));
                } else {
                    fnv1a_update(&hash, &d->displayID, sizeof(d->displayID));
                }
                fnv1a_update(&hash, &isActive, sizeof(isActive));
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
                    fnv1a_update(&hash, &d->ioDisplayModeID, sizeof(d->ioDisplayModeID));
                    fnv1a_update(&hash, &d->width, sizeof(d->width));
                    fnv1a_update(&hash, &d->height, sizeof(d->height));
                    fnv1a_update(&hash, &d->pixelWidth, sizeof(d->pixelWidth));
                    fnv1a_update(&hash, &d->pixelHeight, sizeof(d->pixelHeight));
                    fnv1a_update(&hash, &d->refreshMilliHz, sizeof(d->refreshMilliHz));
                    fnv1a_update(&hash, &d->modeIOFlags, sizeof(d->modeIOFlags));
                    fnv1a_update(&hash, &d->originX, sizeof(d->originX));
                    fnv1a_update(&hash, &d->originY, sizeof(d->originY));
                    fnv1a_update(&hash, &d->rotation, sizeof(d->rotation));
                }
            }
            free(sorted);
        }
    }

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

bool rn_physical_displays_drifted(const RNPhysicalDisplayState *expected,
                                  size_t expectedCount,
                                  const RNPhysicalDisplayState *current,
                                  size_t currentCount)
{
    if (!expected || expectedCount == 0 || !current || currentCount == 0) return false;
    for (size_t i = 0; i < expectedCount; i++) {
        const RNPhysicalDisplayState *exp = &expected[i];
        const RNPhysicalDisplayState *cur = find_matching_state(exp, current, currentCount);
        if (!cur) continue;

        bool expIsMirrorSlave = (exp->mirrorOfDisplayID != 0 || exp->hasMirrorOfUUID);
        if (expIsMirrorSlave) {
            const RNPhysicalDisplayState *master = find_matching_mirror_master(exp, current, currentCount);
            if (!master) continue;
            bool curMirrorsMaster = (cur->mirrorOfDisplayID == master->displayID && master->displayID != 0);
            if (!curMirrorsMaster && cur->hasMirrorOfUUID && master->hasUUID) {
                curMirrorsMaster = (memcmp(cur->mirrorOfUUID, master->uuid, sizeof(cur->mirrorOfUUID)) == 0);
            }
            if (!curMirrorsMaster) return true;
            continue;
        }

        if (!exp->isActive) continue;
        if (cur->mirrorOfDisplayID != 0 || cur->hasMirrorOfUUID) return true;
        if (!modes_equal(exp, cur)) return true;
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
    CGDirectDisplayID *list = calloc(count, sizeof(CGDirectDisplayID));
    if (!list) return snapshot;
    uint32_t actual = 0;
    if (CGGetOnlineDisplayList(count, list, &actual) != kCGErrorSuccess || actual == 0) {
        free(list);
        return snapshot;
    }

    snapshot.states = calloc(actual, sizeof(RNPhysicalDisplayState));
    snapshot.modes = calloc(actual, sizeof(CGDisplayModeRef));
    snapshot.bounds = calloc(actual, sizeof(CGRect));
    if (!snapshot.states || !snapshot.modes || !snapshot.bounds) {
        free(list);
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
            state->ioDisplayModeID = CGDisplayModeGetIODisplayModeID(mode);
            state->width = (uint32_t)CGDisplayModeGetWidth(mode);
            state->height = (uint32_t)CGDisplayModeGetHeight(mode);
            state->pixelWidth = (uint32_t)CGDisplayModeGetPixelWidth(mode);
            state->pixelHeight = (uint32_t)CGDisplayModeGetPixelHeight(mode);
            state->refreshMilliHz = llround(CGDisplayModeGetRefreshRate(mode) * 1000.0);
            state->modeIOFlags = CGDisplayModeGetIOFlags(mode);
        }

        CGRect bounds = CGDisplayBounds(candidate);
        snapshot.bounds[idx] = bounds;
        if (!CGRectIsEmpty(bounds)) {
            state->originX = (int32_t)llround(CGRectGetMinX(bounds));
            state->originY = (int32_t)llround(CGRectGetMinY(bounds));
        }
        state->rotation = (int32_t)llround(CGDisplayRotation(candidate));
    }

    free(list);
    return snapshot;
}

static bool display_is_online(CGDirectDisplayID displayID)
{
    if (displayID == 0) return false;
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(0, NULL, &count) != kCGErrorSuccess || count == 0) return false;
    CGDirectDisplayID *list = calloc(count, sizeof(CGDirectDisplayID));
    if (!list) return false;
    uint32_t actual = 0;
    bool found = false;
    if (CGGetOnlineDisplayList(count, list, &actual) == kCGErrorSuccess) {
        for (uint32_t i = 0; i < actual; i++) {
            if (list[i] == displayID) {
                found = true;
                break;
            }
        }
    }
    free(list);
    return found;
}

static void wait_for_display_presence(CGDirectDisplayID displayID, bool expectedOnline, int timeoutMs)
{
    int elapsed = 0;
    while (display_is_online(displayID) != expectedOnline && elapsed < timeoutMs) {
        usleep(5000);
        elapsed += 5;
    }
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
            if (requireActive && (!state->isActive || state->mirrorOfDisplayID != 0)) continue;
            CGRect bounds = snapshot->bounds[i];
            if (CGRectIsEmpty(bounds)) continue;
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
    CGConfigureOption primaryOption = persist ? kCGConfigurePermanently : kCGConfigureForSession;
    CGError err = commit_display_config(true, primaryOption, configure);
    if (err == kCGErrorNotImplemented) {
        err = commit_display_config(false, primaryOption, configure);
    }
    if (err != kCGErrorSuccess && persist) {
        err = commit_display_config(true, kCGConfigureForSession, configure);
        if (err == kCGErrorNotImplemented) {
            err = commit_display_config(false, kCGConfigureForSession, configure);
        }
    }
    return err;
}

static void restore_physical_displays_if_drifted(const RNPhysicalDisplaySnapshot *expected,
                                                 CGDirectDisplayID vdid)
{
    if (!expected || expected->count == 0) return;
    RNPhysicalDisplaySnapshot current = capture_physical_displays(vdid);
    if (!rn_physical_displays_drifted(expected->states, expected->count, current.states, current.count)) {
        free_physical_snapshot(&current);
        return;
    }

    int32_t anchorX = 0;
    int32_t anchorY = 0;
    bool hasAnchor = (vdid != 0) && anchor_origin_from_snapshot(expected, &anchorX, &anchorY);
    const RNPhysicalDisplaySnapshot *currentPtr = &current;

    apply_display_config(true, ^CGError(CGDisplayConfigRef cfg) {
        if (vdid != 0) {
            if (CGDisplayIsInMirrorSet(vdid)) {
                CGError err = CGConfigureDisplayMirrorOfDisplay(cfg, vdid, kCGNullDirectDisplay);
                if (err != kCGErrorSuccess) return err;
            }
            if (hasAnchor) {
                CGError err = CGConfigureDisplayOrigin(cfg, vdid, anchorX, anchorY);
                if (err != kCGErrorSuccess) return err;
            }
        }

        for (size_t i = 0; i < expected->count; i++) {
            const RNPhysicalDisplayState *exp = &expected->states[i];
            const RNPhysicalDisplayState *cur = find_matching_state(exp, currentPtr->states, currentPtr->count);
            if (!cur) continue;

            bool expIsMirrorSlave = (exp->mirrorOfDisplayID != 0 || exp->hasMirrorOfUUID);
            if (expIsMirrorSlave) {
                const RNPhysicalDisplayState *master = find_matching_mirror_master(exp, currentPtr->states, currentPtr->count);
                if (!master || master->displayID == 0) continue;
                if (cur->mirrorOfDisplayID != master->displayID) {
                    CGError err = CGConfigureDisplayMirrorOfDisplay(cfg, cur->displayID, master->displayID);
                    if (err != kCGErrorSuccess) return err;
                }
                continue;
            }

            if (!exp->isActive) continue;
            bool nowMirrored = (cur->mirrorOfDisplayID != 0 || cur->hasMirrorOfUUID);
            if (nowMirrored) {
                CGError err = CGConfigureDisplayMirrorOfDisplay(cfg, cur->displayID, kCGNullDirectDisplay);
                if (err != kCGErrorSuccess) return err;
            }
            if (expected->modes[i] && (nowMirrored || !modes_equal(exp, cur))) {
                CGError err = CGConfigureDisplayWithDisplayMode(cfg, cur->displayID, expected->modes[i], NULL);
                if (err != kCGErrorSuccess) return err;
            }
            if (nowMirrored || cur->originX != exp->originX || cur->originY != exp->originY) {
                CGError err = CGConfigureDisplayOrigin(cfg, cur->displayID, exp->originX, exp->originY);
                if (err != kCGErrorSuccess) return err;
            }
        }
        return kCGErrorSuccess;
    });

    free_physical_snapshot(&current);
}

RNVirtualDisplayHandle rn_virtual_display_create(uint32_t width, uint32_t height, bool hiDPI)
{
    if (width == 0 || height == 0) return NULL;
    RNPhysicalDisplaySnapshot before = capture_physical_displays(0);
    uint32_t serialNum = rn_virtual_display_serial_for_displays(before.states, before.count);
    RNVirtualDisplayHandle result = NULL;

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
            descriptor.queue = dispatch_get_main_queue();

            id<RNVirtualDisplayObject> display = [(id<RNVirtualDisplayObject>)[displayClass alloc] initWithDescriptor:descriptor];
            id<RNVirtualDisplayMode> mode = display
                ? [(id<RNVirtualDisplayMode>)[modeClass alloc] initWithWidth:width height:height refreshRate:60.0]
                : nil;
            id<RNVirtualDisplaySettings> settings = mode ? [[settingsClass alloc] init] : nil;
            if (settings) {
                settings.hiDPI = hiDPI ? 1 : 0;
                settings.modes = @[mode];
                if ([display applySettings:settings] && display.displayID != 0) {
                    CGDirectDisplayID vdid = display.displayID;
                    if (before.count > 0) {
                        wait_for_display_presence(vdid, true, 100);
                        restore_physical_displays_if_drifted(&before, vdid);
                    }
                    result = calloc(1, sizeof(struct RNVirtualDisplayRef));
                    if (result) {
                        result->display = CFBridgingRetain(display);
                        result->displayID = vdid;
                        result->createdSerialNum = serialNum;
                    }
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
    RNPhysicalDisplaySnapshot physical = capture_physical_displays(vdid);
    int32_t originX = 0;
    int32_t originY = 0;
    if (!anchor_origin_from_snapshot(&physical, &originX, &originY)) {
        free_physical_snapshot(&physical);
        return false;
    }

    CGRect currentBounds = CGDisplayBounds(vdid);
    if (!CGRectIsEmpty(currentBounds)
        && !CGDisplayIsInMirrorSet(vdid)
        && llround(CGRectGetMinX(currentBounds)) == originX
        && llround(CGRectGetMinY(currentBounds)) == originY) {
        free_physical_snapshot(&physical);
        return true;
    }

    uint32_t currentSerial = rn_virtual_display_serial_for_displays(physical.states, physical.count);
    free_physical_snapshot(&physical);

    bool persist = (currentSerial == handle->createdSerialNum);
    CGError err = apply_display_config(persist, ^CGError(CGDisplayConfigRef cfg) {
        if (CGDisplayIsInMirrorSet(vdid)) {
            CGError mirrorErr = CGConfigureDisplayMirrorOfDisplay(cfg, vdid, kCGNullDirectDisplay);
            if (mirrorErr != kCGErrorSuccess) return mirrorErr;
        }
        return CGConfigureDisplayOrigin(cfg, vdid, originX, originY);
    });
    return err == kCGErrorSuccess;
}

void rn_virtual_display_destroy(RNVirtualDisplayHandle handle)
{
    if (!handle) return;
    CGDirectDisplayID vdid = handle->displayID;
    RNPhysicalDisplaySnapshot before = capture_physical_displays(vdid);

    @autoreleasepool {
        if (handle->display) {
            CFBridgingRelease(handle->display);
            handle->display = NULL;
        }
    }
    handle->displayID = 0;
    free(handle);

    if (vdid != 0 && before.count > 0) {
        wait_for_display_presence(vdid, false, 200);
        restore_physical_displays_if_drifted(&before, 0);
    }
    free_physical_snapshot(&before);
}
