#import "RNInternal.h"

#import <math.h>
#import <stdlib.h>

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
};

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

static bool find_anchor_display_in_list(CGDirectDisplayID vdid,
                                        CGError (*fetch)(uint32_t, CGDirectDisplayID *, uint32_t *),
                                        CGRect *outChosen)
{
    uint32_t count = 0;
    if (fetch(0, NULL, &count) != kCGErrorSuccess || count == 0) return false;
    CGDirectDisplayID *list = calloc(count, sizeof(CGDirectDisplayID));
    if (!list) return false;
    uint32_t actual = 0;
    CGError err = fetch(count, list, &actual);
    if (err != kCGErrorSuccess || actual == 0) {
        free(list);
        return false;
    }

    bool hasChosen = false;
    CGRect chosen = CGRectNull;
    for (uint32_t i = 0; i < actual; i++) {
        CGDirectDisplayID candidate = list[i];
        if (candidate == vdid || rn_is_virtual_display(candidate)) continue;
        CGRect bounds = CGDisplayBounds(candidate);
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
    free(list);
    if (!hasChosen) return false;
    *outChosen = chosen;
    return true;
}

static CGError configure_virtual_display_origin(CGDirectDisplayID vdid,
                                                int32_t originX,
                                                int32_t originY,
                                                bool suppressFade)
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
    if (CGDisplayIsInMirrorSet(vdid)) {
        err = CGConfigureDisplayMirrorOfDisplay(cfg, vdid, kCGNullDirectDisplay);
        if (err != kCGErrorSuccess) {
            CGCancelDisplayConfiguration(cfg);
            return err;
        }
    }
    err = CGConfigureDisplayOrigin(cfg, vdid, originX, originY);
    if (err != kCGErrorSuccess) {
        CGCancelDisplayConfiguration(cfg);
        return err;
    }
    return CGCompleteDisplayConfiguration(cfg, kCGConfigureForSession);
}

static bool position_virtual_display(CGDirectDisplayID vdid)
{
    if (vdid == 0) return false;
    CGRect chosen = CGRectNull;
    if (!find_anchor_display_in_list(vdid, CGGetActiveDisplayList, &chosen)
        && !find_anchor_display_in_list(vdid, CGGetOnlineDisplayList, &chosen)) {
        return false;
    }

    int32_t originX = (int32_t)llround(CGRectGetMaxX(chosen));
    int32_t originY = (int32_t)llround(CGRectGetMaxY(chosen));

    CGRect currentBounds = CGDisplayBounds(vdid);
    if (!CGRectIsEmpty(currentBounds)
        && llround(CGRectGetMinX(currentBounds)) == originX
        && llround(CGRectGetMinY(currentBounds)) == originY) {
        return true;
    }

    CGError err = configure_virtual_display_origin(vdid, originX, originY, true);
    if (err == kCGErrorNotImplemented) {
        err = configure_virtual_display_origin(vdid, originX, originY, false);
    }
    return err == kCGErrorSuccess;
}

RNVirtualDisplayHandle rn_virtual_display_create(uint32_t width, uint32_t height, bool hiDPI)
{
    if (width == 0 || height == 0) return NULL;
    @autoreleasepool {
        Class descriptorClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
        Class displayClass = NSClassFromString(@"CGVirtualDisplay");
        Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
        Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
        if (!descriptorClass || !displayClass || !settingsClass || !modeClass) return NULL;

        id<RNVirtualDisplayDescriptor> descriptor = [[descriptorClass alloc] init];
        if (!descriptor) return NULL;
        descriptor.name = @"Ring Agent Display";
        descriptor.vendorID = RNVirtualDisplayVendorID;
        descriptor.productID = RNVirtualDisplayModelID;
        descriptor.serialNum = 1;
        descriptor.sizeInMillimeters = CGSizeMake(480, 270);
        descriptor.maxPixelsWide = hiDPI ? width * 2 : width;
        descriptor.maxPixelsHigh = hiDPI ? height * 2 : height;
        descriptor.queue = dispatch_get_main_queue();

        id<RNVirtualDisplayObject> display = [(id<RNVirtualDisplayObject>)[displayClass alloc] initWithDescriptor:descriptor];
        if (!display) return NULL;

        id<RNVirtualDisplayMode> mode = [(id<RNVirtualDisplayMode>)[modeClass alloc] initWithWidth:width
                                                                                           height:height
                                                                                      refreshRate:60.0];
        if (!mode) return NULL;

        id<RNVirtualDisplaySettings> settings = [[settingsClass alloc] init];
        if (!settings) return NULL;
        settings.hiDPI = hiDPI ? 1 : 0;
        settings.modes = @[mode];

        if (![display applySettings:settings]) return NULL;
        CGDirectDisplayID vdid = display.displayID;
        if (vdid == 0) return NULL;

        RNVirtualDisplayHandle handle = calloc(1, sizeof(struct RNVirtualDisplayRef));
        if (!handle) return NULL;
        handle->display = CFBridgingRetain(display);
        handle->displayID = vdid;
        return handle;
    }
}

uint32_t rn_virtual_display_id(RNVirtualDisplayHandle handle)
{
    return handle ? handle->displayID : 0;
}

bool rn_virtual_display_reposition(RNVirtualDisplayHandle handle)
{
    if (!handle || handle->displayID == 0) return false;
    return position_virtual_display(handle->displayID);
}

void rn_virtual_display_destroy(RNVirtualDisplayHandle handle)
{
    if (!handle) return;
    @autoreleasepool {
        if (handle->display) {
            CFBridgingRelease(handle->display);
            handle->display = NULL;
        }
    }
    handle->displayID = 0;
    free(handle);
}
