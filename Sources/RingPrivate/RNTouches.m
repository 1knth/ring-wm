#import "RNInternal.h"
#import <math.h>

enum {
    kDigitizerEventType = 11,
    kDigitizerX = kDigitizerEventType << 16,
    kDigitizerY = kDigitizerX | 0x01,
    kDigitizerIndex = kDigitizerX | 0x05,
    kDigitizerEventMask = kDigitizerX | 0x07,
    kDigitizerTouch = kDigitizerX | 0x09,
    kDigitizerCollection = kDigitizerX | 0x16,
    kDigitizerIsDisplayIntegrated = kDigitizerX | 0x19,
    kEventMaskResting = 1 << 9,
};

static CFIndex rn_gesture_touches_appkit(CGEventRef event, RNTouch *touches, CFIndex capacity)
{
    @autoreleasepool {
        @try {
            NSEvent *nsEvent = [NSEvent eventWithCGEvent:event];
            if (!nsEvent || nsEvent.type != NSEventTypeGesture) return RNTouchesNotReported;
            bool hasIndirect = false;
            CFIndex touching = 0;
            for (NSTouch *touch in [nsEvent touchesMatchingPhase:NSTouchPhaseAny inView:nil]) {
                if (touch.type != NSTouchTypeIndirect) continue;
                hasIndirect = true;
                if (touch.isResting || !(touch.phase & NSTouchPhaseTouching)) continue;
                NSPoint position = touch.normalizedPosition;
                if (!isfinite(position.x) || !isfinite(position.y)) return RNTouchesNotReported;
                if (touching >= capacity) return RNTouchesNotReported;
                touches[touching++] = (RNTouch){
                    .finger = (int64_t)[touch.identity hash],
                    .x = position.x,
                    .y = position.y,
                };
            }
            return hasIndirect ? touching : RNTouchesNotReported;
        } @catch (NSException *exception) {
            (void)exception;
            return RNTouchesNotReported;
        }
    }
}

CFIndex rn_gesture_touches(CGEventRef event, RNTouch *touches, CFIndex capacity)
{
    if (!event || !touches || capacity <= 0) return RNTouchesNotReported;
    const RNOptionalFunctions *f = rn_opt_fn();
    if (!f->CGEventCopyIOHIDEvent || !f->IOHIDEventGetChildren || !f->IOHIDEventGetType
        || !f->IOHIDEventGetIntegerValue || !f->IOHIDEventGetFloatValue) {
        return rn_gesture_touches_appkit(event, touches, capacity);
    }
    CFTypeRef hidEvent = f->CGEventCopyIOHIDEvent(event);
    if (!hidEvent) return RNTouchesNotReported;

    if (f->IOHIDEventGetType(hidEvent) == kDigitizerEventType
        && f->IOHIDEventGetIntegerValue(hidEvent, kDigitizerIsDisplayIntegrated)) {
        CFRelease(hidEvent);
        return RNTouchesNotReported;
    }

    CFArrayRef children = f->IOHIDEventGetChildren(hidEvent);
    CFIndex childCount = children ? CFArrayGetCount(children) : 0;
    bool hasFingers = false;
    CFIndex touching = 0;
    for (CFIndex i = 0; i < childCount; i++) {
        CFTypeRef child = CFArrayGetValueAtIndex(children, i);
        if (!child) continue;
        if (f->IOHIDEventGetType(child) != kDigitizerEventType) continue;
        if (f->IOHIDEventGetIntegerValue(child, kDigitizerCollection)) continue;
        if (f->IOHIDEventGetIntegerValue(child, kDigitizerIsDisplayIntegrated)) continue;
        hasFingers = true;
        bool isResting = (f->IOHIDEventGetIntegerValue(child, kDigitizerEventMask) & kEventMaskResting) != 0;
        if (isResting || !f->IOHIDEventGetIntegerValue(child, kDigitizerTouch)) continue;
        double x = f->IOHIDEventGetFloatValue(child, kDigitizerX);
        double y = f->IOHIDEventGetFloatValue(child, kDigitizerY);
        if (!isfinite(x) || !isfinite(y) || touching >= capacity) {
            CFRelease(hidEvent);
            return RNTouchesNotReported;
        }
        touches[touching++] = (RNTouch){
            .finger = f->IOHIDEventGetIntegerValue(child, kDigitizerIndex),
            .x = x,
            .y = y,
        };
    }
    CFRelease(hidEvent);
    return hasFingers ? touching : RNTouchesNotReported;
}
