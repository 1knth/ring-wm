// Connection, status codes, capabilities and symbol lookup.
//
// Every private function, class and non-exported symbol this package uses is resolved once, at first use, by
// name: nothing private is bound at link time. A missing one makes the functions that need it return
// RNStatusUnavailable (or the documented empty value) instead of crashing, and rn_capabilities() says which
// facilities resolved, for degrading and for `ring doctor`. Nothing here logs.
#pragma once

#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>

CF_EXTERN_C_BEGIN
CF_ASSUME_NONNULL_BEGIN

typedef CF_ENUM(int32_t, RNStatus) {
    RNStatusSuccess = 0,
    /// A private function, class or symbol this needs is missing on the running macOS.
    RNStatusUnavailable = 1,
    RNStatusInvalidArgument = 2,
    /// The window, Space, display or process does not exist (any more).
    RNStatusNotFound = 3,
    /// The private call ran and reported failure.
    RNStatusFailed = 4,
    RNStatusTimedOut = 5,
    RNStatusNoMemory = 6,
    /// Needs AppKit set up in this process (`NSApplication.shared` called): the bridged Space operations go
    /// through AppKit's window-management bridge delegate, and a bare process gets nothing.
    RNStatusNeedsAppKit = 7,
    /// The target app did not answer (Accessibility only).
    RNStatusAppNotResponding = 8,
};

/// Which private facilities resolved on this macOS. Computed once; `appKitReady` is read live.
typedef struct RNCapabilities {
    /// SLSMainConnectionID returned a connection.
    bool connection;
    /// Managed displays, current Space, Space type, Spaces of a window, windows of a Space.
    bool spaces;
    /// The SLSWindowQuery iterator, bounds, ordered-in state and window owner: rn_window_info.
    bool windowQuery;
    /// The asynchronous bridged dispatcher (non-exported, found in SkyLight's symbol table) and
    /// SLSBridgedMoveWindowsToManagedSpaceOperation: rn_move_windows_to_space.
    bool bridgedMove;
    /// The synchronous bridged dispatcher and SLSBridgedSpaceCreateOperation: rn_create_space.
    bool spaceCreate;
    /// SLSBridgedSpaceDestroyOperation with -performWithWMBridgeDelegate: rn_destroy_space.
    bool spaceDestroy;
    /// A Space can be slid off screen and back (SLSBridgedSpaceSetTransformOperation) and shown beside the
    /// display's current one (SLSBridgedShowSpacesOperation), and a display can be told which Space is current
    /// without the Dock (SLSBridgedManagedDisplaySetCurrentSpaceOperation).
    bool stages;
    bool spaceShape;
    /// SLSRegisterNotifyProc and SLSRequestNotificationsForWindows: rn_events_start.
    bool notifyProcs;
    /// SLSRegisterConnectionNotifyProc, used for the Mission Control event 1204.
    bool connectionNotifyProcs;
    /// _SLPSSetFrontProcessWithOptions, SLPSPostEventRecordTo, _SLPSGetFrontProcess, GetProcessForPID and
    /// GetProcessPID: rn_focus_window, rn_focus_window_without_raise, rn_front_process.
    bool focus;
    /// SLSFindWindowAndOwner: rn_window_at_point.
    bool windowAtPoint;
    /// SLSWindowIteratorGetCornerRadii (macOS 26 and later). Without it the corner radius is a constant.
    bool cornerRadii;
    /// _AXUIElementGetWindow.
    bool axWindowID;
    /// _AXUIElementCreateWithRemoteToken: rn_ax_copy_windows_by_token.
    bool axRemoteToken;
    /// AppKit is set up in this process (NSApp exists), which Space create and destroy need.
    bool appKitReady;
} RNCapabilities;

RNCapabilities rn_capabilities(void);

/// The names of the private functions, classes and symbols that did not resolve, as static strings. Writes up
/// to `capacity` names into `names` (which may be NULL when `capacity` is 0) and returns how many are missing.
size_t rn_missing_symbols(const char *_Nullable *_Nullable names, size_t capacity);

/// This process's main WindowServer connection (SLSMainConnectionID), or 0 if unavailable.
int32_t rn_main_connection(void);

/// The pid that owns a WindowServer connection, or 0 if unknown or gone.
pid_t rn_connection_pid(int32_t connection);

/// The WindowServer connection of a running process, or 0 if unknown.
int32_t rn_connection_for_pid(pid_t pid);

/// The address of a symbol in SkyLight's Mach-O symbol table, by its mangled name as the table spells it
/// (C symbols with their leading underscore, e.g. "_SLSMainConnectionID"). Finds non-exported statics that
/// dlsym cannot. NULL if SkyLight is not loaded or the name is not there.
void *_Nullable rn_skylight_symbol(const char *mangledName);

CF_ASSUME_NONNULL_END
CF_EXTERN_C_END
