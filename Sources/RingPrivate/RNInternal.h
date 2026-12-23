// Private declarations shared by the .m files. Nothing here is bound at link time: every function is looked up
// by name once (rn_fn), so a missing one is a NULL pointer, never a launch failure.
// Signatures follow yabai src/misc/extern.h and JankyBorders src/misc/extern.h, checked on macOS 15.7.7.
#pragma once

#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import "RingPrivate.h"

#define DK_HIDDEN __attribute__((visibility("hidden")))

typedef void (*RNNotifyProc)(uint32_t type, void *data, size_t length, void *context);
typedef void (*RNConnectionNotifyProc)(uint32_t type, void *data, size_t length, void *context, int32_t connection);
typedef void *RNCGSRegionRef;

// X(name, return type, parameters). The symbol is looked up with dlsym under exactly this name.
#define DK_PRIVATE_FUNCTIONS(X)                                                                                  \
    X(SLSMainConnectionID, int32_t, (void))                                                                     \
    X(SLSCopyManagedDisplaySpaces, CFArrayRef, (int32_t cid))                                                   \
    X(SLSManagedDisplayGetCurrentSpace, uint64_t, (int32_t cid, CFStringRef display))                           \
    X(SLSGetActiveSpace, uint64_t, (int32_t cid))                                                               \
    X(SLSSpaceGetType, int32_t, (int32_t cid, uint64_t sid))                                                    \
    X(SLSCopySpacesForWindows, CFArrayRef, (int32_t cid, int32_t selector, CFArrayRef windows))                 \
    X(SLSCopyWindowsWithOptionsAndTags, CFArrayRef,                                                             \
      (int32_t cid, uint32_t owner, CFArrayRef spaces, uint32_t options, uint64_t *setTags, uint64_t *clearTags)) \
    X(SLSWindowQueryWindows, CFTypeRef, (int32_t cid, CFArrayRef windows, int32_t count))                       \
    X(SLSWindowQueryResultCopyWindows, CFTypeRef, (CFTypeRef query))                                            \
    X(SLSWindowIteratorAdvance, bool, (CFTypeRef iterator))                                                     \
    X(SLSWindowIteratorGetWindowID, uint32_t, (CFTypeRef iterator))                                             \
    X(SLSWindowIteratorGetParentID, uint32_t, (CFTypeRef iterator))                                             \
    X(SLSWindowIteratorGetTags, uint64_t, (CFTypeRef iterator))                                                 \
    X(SLSWindowIteratorGetAttributes, uint64_t, (CFTypeRef iterator))                                           \
    X(SLSWindowIteratorGetLevel, int32_t, (CFTypeRef iterator))                                                 \
    X(SLSWindowIteratorGetCornerRadii, CFArrayRef, (CFTypeRef iterator))                                        \
    X(SLSGetWindowBounds, CGError, (int32_t cid, uint32_t wid, CGRect *frame))                                  \
    X(SLSWindowIsOrderedIn, CGError, (int32_t cid, uint32_t wid, uint8_t *orderedIn))                           \
    X(SLSGetWindowOwner, CGError, (int32_t cid, uint32_t wid, int32_t *owner))                                  \
    X(SLSConnectionGetPID, CGError, (int32_t cid, pid_t *pid))                                                  \
    X(SLSGetConnectionIDForPSN, CGError, (int32_t cid, ProcessSerialNumber *psn, int32_t *psnConnection))       \
    X(SLSFindWindowAndOwner, CGError,                                                                           \
      (int32_t cid, uint32_t startWindow, int32_t direction, int32_t zero, CGPoint *screenPoint,                \
       CGPoint *windowPoint, uint32_t *wid, int32_t *owner))                                                    \
    X(SLSRegisterNotifyProc, CGError, (RNNotifyProc proc, uint32_t type, void *context))                        \
    X(SLSRemoveNotifyProc, CGError, (RNNotifyProc proc, uint32_t type, void *context))                          \
    X(SLSRegisterConnectionNotifyProc, CGError,                                                                 \
      (int32_t cid, RNConnectionNotifyProc proc, uint32_t type, void *context))                                 \
    X(SLSRemoveConnectionNotifyProc, CGError,                                                                   \
      (int32_t cid, RNConnectionNotifyProc proc, uint32_t type, void *context))                                 \
    X(SLSRequestNotificationsForWindows, CGError, (int32_t cid, const uint32_t *windows, int32_t count))        \
    X(SLSProcessAssignToSpace, CGError, (int32_t cid, pid_t pid, uint64_t sid))                                 \
    X(_SLPSSetFrontProcessWithOptions, CGError, (ProcessSerialNumber *psn, uint32_t wid, uint32_t mode))        \
    X(SLPSPostEventRecordTo, CGError, (ProcessSerialNumber *psn, uint8_t *bytes))                               \
    X(_SLPSGetFrontProcess, OSStatus, (ProcessSerialNumber *psn))                                               \
    X(GetProcessForPID, OSStatus, (pid_t pid, ProcessSerialNumber *psn))                                        \
    X(GetProcessPID, OSStatus, (const ProcessSerialNumber *psn, pid_t *pid))                                    \
    X(CGEventSetWindowLocation, void, (CGEventRef event, CGPoint point))                                        \
    X(_AXUIElementGetWindow, AXError, (AXUIElementRef element, uint32_t *wid))                                  \
    X(_AXUIElementCreateWithRemoteToken, AXUIElementRef, (CFDataRef token))

typedef struct RNFunctions {
#define DK_FIELD(name, ret, params) ret (*name) params;
    DK_PRIVATE_FUNCTIONS(DK_FIELD)
#undef DK_FIELD
} RNFunctions;

#define DK_OPTIONAL_PRIVATE_FUNCTIONS(X)                                                                               \
    X(SLSWindowIteratorGetBounds, CGRect, (CFTypeRef iterator))                                                        \
    X(SLSWindowIteratorGetOwner, int32_t, (CFTypeRef iterator))                                                        \
    X(SLSWindowIteratorGetPID, pid_t, (CFTypeRef iterator))                                                            \
    X(SLSGetOnScreenWindowCount, CGError, (int32_t cid, int32_t targetCid, int32_t *count))                            \
    X(SLSGetOnScreenWindowList, CGError,                                                                               \
      (int32_t cid, int32_t targetCid, int32_t count, uint32_t *list, int32_t *outCount))                              \
    X(SLSGetWindowLevel, CGError, (int32_t cid, uint32_t wid, int32_t *level))                                         \
    X(CGSNewRegionWithRect, CGError, (const CGRect *rect, RNCGSRegionRef *outRegion))                                  \
    X(CGSNewRegionWithRectList, CGError, (const CGRect *rects, int32_t count, RNCGSRegionRef *outRegion))              \
    X(CGSReleaseRegion, CGError, (RNCGSRegionRef region))                                                              \
    X(CGRegionCreateDifferenceWithRegion, RNCGSRegionRef, (RNCGSRegionRef a, RNCGSRegionRef b))                        \
    X(CGRegionCreateUnionWithRegion, RNCGSRegionRef, (RNCGSRegionRef a, RNCGSRegionRef b))

typedef struct RNOptionalFunctions {
#define DK_FIELD(name, ret, params) ret (*name) params;
    DK_OPTIONAL_PRIVATE_FUNCTIONS(DK_FIELD)
#undef DK_FIELD
} RNOptionalFunctions;

/// The resolved functions; any field may be NULL.
DK_HIDDEN const RNFunctions *rn_fn(void);
DK_HIDDEN const RNOptionalFunctions *rn_opt_fn(void);

/// SkyLight's non-exported bridged dispatchers (C++ statics, found in its symbol table).
typedef int64_t (*RNAsyncDispatcher)(void *operation);
typedef id (*RNSyncDispatcher)(id operation);
DK_HIDDEN RNAsyncDispatcher rn_async_dispatcher(void);
DK_HIDDEN RNSyncDispatcher rn_sync_dispatcher(void);

/// The bridged operation classes, Nil if missing or lacking the selectors used.
DK_HIDDEN Class rn_move_operation_class(void);
DK_HIDDEN Class rn_create_operation_class(void);
DK_HIDDEN Class rn_destroy_operation_class(void);
DK_HIDDEN Class rn_transform_operation_class(void);
DK_HIDDEN Class rn_show_operation_class(void);
DK_HIDDEN Class rn_hide_operation_class(void);
DK_HIDDEN Class rn_set_current_operation_class(void);
DK_HIDDEN Class rn_set_front_operation_class(void);
DK_HIDDEN Class rn_set_shape_operation_class(void);

/// Arrays in the number types WindowServer expects: window ids as SInt32, Space ids as SInt64.
DK_HIDDEN CFArrayRef rn_create_window_array(const uint32_t *windowIDs, size_t count);
DK_HIDDEN CFArrayRef rn_create_space_array(const uint64_t *spaceIDs, size_t count);
DK_HIDDEN uint64_t rn_number_u64(CFTypeRef number);

DK_HIDDEN bool rn_psn_for_pid(pid_t pid, ProcessSerialNumber *psn);

/// The display entry of SLSCopyManagedDisplaySpaces matching `display` (reported identifier or real UUID),
/// as the identifier WindowServer knows it. NULL if none matches. The caller releases the result.
DK_HIDDEN CFStringRef rn_copy_managed_display_identifier(const char *display);

/// The real UUID and display id behind a reported identifier ("Main" or a UUID). The caller releases the UUID.
DK_HIDDEN CFStringRef rn_copy_real_display_uuid(CFStringRef identifier, CGDirectDisplayID *displayID);
DK_HIDDEN CFArrayRef rn_copy_all_space_ids_array(void);
DK_HIDDEN bool rn_window_listed(RNWindowListOptions options, uint32_t parentID, int32_t level, uint64_t tags, uint64_t attributes);

/// Monotonic seconds.
DK_HIDDEN double rn_now(void);

// The bridged operations' initialisers and results, declared so ARC knows the init family returns +1.
// Runtime encodings on macOS 15.7.7: initWithWindows:spaceID: @32@0:8@16Q24, initWithOptions:values:
// @28@0:8I16@20, initWithSpaceID: @24@0:8Q16, -spaceID Q16@0:8
@protocol RNBridgedMoveOperation <NSObject>
- (instancetype)initWithWindows:(NSArray *)windows spaceID:(uint64_t)spaceID;
@end

@protocol RNBridgedSpaceCreateOperation <NSObject>
- (instancetype)initWithOptions:(uint32_t)options values:(NSDictionary *)values;
@end

@protocol RNBridgedSpaceDestroyOperation <NSObject>
- (instancetype)initWithSpaceID:(uint64_t)spaceID;
- (id)performWithWMBridgeDelegate;
@end

// Encodings on macOS 15.7.7: initWithSpaceID:transform:options: @76@0:8Q16{CGAffineTransform=dddddd}24I72,
// initWithSpaces: @24@0:8@16, initWithDisplayIdentifier:spaceID: @32@0:8@16Q24.
@protocol RNBridgedSpaceTransformOperation <NSObject>
- (instancetype)initWithSpaceID:(uint64_t)spaceID transform:(CGAffineTransform)transform options:(uint32_t)options;
- (void)performWithWMBridgeDelegate;
@end

@protocol RNBridgedSpacesOperation <NSObject>
- (instancetype)initWithSpaces:(NSArray *)spaces;
- (void)performWithWMBridgeDelegate;
@end

@protocol RNBridgedSetCurrentSpaceOperation <NSObject>
- (instancetype)initWithDisplayIdentifier:(NSString *)identifier spaceID:(uint64_t)spaceID;
- (void)performWithWMBridgeDelegate;
@end

// initWithSpaceID:psn: @32@0:8Q16{CPSProcessSerNum=II}24
@protocol RNBridgedSpaceSetFrontOperation <NSObject>
- (instancetype)initWithSpaceID:(uint64_t)spaceID psn:(ProcessSerialNumber)psn;
- (void)performWithWMBridgeDelegate;
@end

@protocol RNBridgedSpaceSetShapeOperation <NSObject>
- (instancetype)initWithSpaceID:(uint64_t)spaceID shape:(RNCGSRegionRef)shape;
- (void)performWithWMBridgeDelegate;
@end

@protocol RNBridgedSpaceIDResult <NSObject>
- (uint64_t)spaceID;
@end

// Window tag and attribute tests (yabai space_window_list, JankyBorders window_suitable), named for what they
// mean on macOS 15.7.7 (see RNWindows.h).
static const uint64_t RNAttributeShown = 0x2;
static const uint64_t RNTagShownAlternate = 0x0400000000000000ULL;  // yabai counts it as shown too
static const uint64_t RNTagMinimized = 0x1000000000000000ULL;
static const uint64_t RNTagAppHidden = 0x0000008000000000ULL;
static const uint64_t RNTagChangingFullscreen = 1ULL << 62;
static const uint64_t RNTagDocument = 1ULL << 0;
static const uint64_t RNTagFloating = 1ULL << 1;
static const uint64_t RNTagAttached = 1ULL << 7;
static const uint64_t RNTagIgnoresCycle = 1ULL << 18;
static const uint64_t RNTagModal = 1ULL << 31;

static inline bool rn_is_shown(uint64_t attributes, uint64_t tags)
{
    return (attributes & RNAttributeShown) || (tags & RNTagShownAlternate);
}

static inline bool rn_is_minimized(uint64_t attributes, uint64_t tags)
{
    return !rn_is_shown(attributes, tags) && (tags & RNTagMinimized);
}

static inline bool rn_is_app_hidden(uint64_t attributes, uint64_t tags)
{
    return !rn_is_shown(attributes, tags) && (tags & RNTagAppHidden);
}

// A real document or modal window with no parent, not attached and not excluded from the window cycle.
static inline bool rn_is_document(uint32_t parentID, uint64_t tags)
{
    bool documentTags = (tags & RNTagDocument) || ((tags & RNTagFloating) && (tags & RNTagModal));
    return parentID == 0 && documentTags && !(tags & RNTagAttached) && !(tags & RNTagIgnoresCycle);
}
