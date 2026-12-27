#pragma once

#include "RNCore.h"

CF_EXTERN_C_BEGIN
CF_ASSUME_NONNULL_BEGIN

static const uint32_t RNVirtualDisplayVendorID = 0x5249;
static const uint32_t RNVirtualDisplayModelID = 0x4147;

typedef struct RNVirtualDisplayRef *RNVirtualDisplayHandle;

RNVirtualDisplayHandle _Nullable rn_virtual_display_create(uint32_t width, uint32_t height, bool hiDPI);
uint32_t rn_virtual_display_id(RNVirtualDisplayHandle handle);
bool rn_virtual_display_reposition(RNVirtualDisplayHandle handle);
void rn_virtual_display_destroy(RNVirtualDisplayHandle handle);
bool rn_is_virtual_display(uint32_t displayID);
CGRect rn_virtual_display_bounds(uint32_t displayID);

CF_ASSUME_NONNULL_END
CF_EXTERN_C_END
