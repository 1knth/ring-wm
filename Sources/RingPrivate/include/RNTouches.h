#pragma once

#include "RNCore.h"

CF_EXTERN_C_BEGIN
CF_ASSUME_NONNULL_BEGIN

typedef struct RNTouch {
    int64_t finger;
    double x;
    double y;
} RNTouch;

enum { RNTouchesNotReported = -1 };

CFIndex rn_gesture_touches(CGEventRef event, RNTouch *touches, CFIndex capacity);

CF_ASSUME_NONNULL_END
CF_EXTERN_C_END
