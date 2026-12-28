#pragma once

#include "RNCore.h"

CF_EXTERN_C_BEGIN
CF_ASSUME_NONNULL_BEGIN

static const uint32_t RNVirtualDisplayVendorID = 0x5249;
static const uint32_t RNVirtualDisplayModelID = 0x4147;

typedef struct RNVirtualDisplayRef *RNVirtualDisplayHandle;

typedef struct {
    uint32_t displayID;
    uint8_t uuid[16];
    bool hasUUID;
    bool isActive;
    bool isMain;
    bool hasMode;
    int32_t ioDisplayModeID;
    uint32_t width;
    uint32_t height;
    uint32_t pixelWidth;
    uint32_t pixelHeight;
    int64_t refreshMilliHz;
    uint32_t modeIOFlags;
    int32_t originX;
    int32_t originY;
    int32_t rotation;
    uint32_t mirrorOfDisplayID;
    uint8_t mirrorOfUUID[16];
    bool hasMirrorOfUUID;
} RNPhysicalDisplayState;

RNVirtualDisplayHandle _Nullable rn_virtual_display_create(uint32_t width, uint32_t height, bool hiDPI);
uint32_t rn_virtual_display_id(RNVirtualDisplayHandle handle);
bool rn_virtual_display_reposition(RNVirtualDisplayHandle handle);
void rn_virtual_display_destroy(RNVirtualDisplayHandle handle);
bool rn_virtual_display_has_pending_restore_guard(void);
bool rn_is_virtual_display(uint32_t displayID);
CGRect rn_virtual_display_bounds(uint32_t displayID);
uint32_t rn_virtual_display_serial_for_displays(const RNPhysicalDisplayState * _Nullable displays, size_t count);
bool rn_physical_displays_drifted(const RNPhysicalDisplayState * _Nullable expected,
                                  size_t expectedCount,
                                  const RNPhysicalDisplayState * _Nullable current,
                                  size_t currentCount);

CF_ASSUME_NONNULL_END
CF_EXTERN_C_END
