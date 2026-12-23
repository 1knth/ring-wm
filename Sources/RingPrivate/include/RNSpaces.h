// Displays and Spaces, and the bridged WindowServer operations that move windows between Spaces and create
// and remove Spaces. All of these talk to WindowServer only (never to another app) and may be called from any
// thread unless noted.
#pragma once

#include "RNCore.h"

CF_EXTERN_C_BEGIN
CF_ASSUME_NONNULL_BEGIN

/// SLSSpaceGetType values.
typedef CF_ENUM(int32_t, RNSpaceType) {
    /// The private call is missing, or reported something else. On macOS 15.7.7 an id that is no Space reads
    /// as type 3, which is reported as this.
    RNSpaceTypeUnknown = -1,
    /// A desktop the user made in Mission Control.
    RNSpaceTypeUser = 0,
    RNSpaceTypeSystem = 2,
    /// A full-screen app's Space.
    RNSpaceTypeFullscreen = 4,
};

typedef struct RNSpace {
    uint64_t spaceID;
    RNSpaceType type;
    const char *uuid;
} RNSpace;

typedef struct RNDisplay {
    /// The display as SLSCopyManagedDisplaySpaces names it: a UUID, or "Main" while displays do not have
    /// separate Spaces. Pass either this or `uuid` wherever a function takes a display.
    const char *identifier;
    /// The display's real UUID, even when `identifier` is "Main". Equals `identifier` if it cannot be
    /// resolved (the display is going away).
    const char *uuid;
    /// 0 while the display is going away.
    CGDirectDisplayID displayID;
    uint64_t currentSpaceID;
    /// The display's Spaces in Mission Control order.
    const RNSpace *spaces;
    size_t spaceCount;
} RNDisplay;

typedef struct RNDisplayList {
    const RNDisplay *_Nullable displays;
    size_t count;
} RNDisplayList;

typedef struct RNSpaceIDList {
    uint64_t *_Nullable ids;
    size_t count;
} RNSpaceIDList;

typedef struct RNWindowIDList {
    uint32_t *_Nullable ids;
    size_t count;
} RNWindowIDList;

/// The managed displays in SLSCopyManagedDisplaySpaces order, each with its Spaces. On success `out` owns one
/// allocation; release it with rn_display_list_free. On failure `out` is empty.
RNStatus rn_copy_displays(RNDisplayList *out);
void rn_display_list_free(RNDisplayList *list);

/// The current Space of a display, by its reported identifier or real UUID; 0 if unknown.
uint64_t rn_display_current_space(const char *display);

/// The Space of the display that has keyboard focus (SLSGetActiveSpace); 0 if unknown.
uint64_t rn_active_space(void);

RNSpaceType rn_space_type(uint64_t spaceID);

/// The first Space a window is on (SLSCopySpacesForWindows, all Spaces); 0 if it is on none: closed, or an
/// inactive tab of a native tab group, which macOS keeps on no Space.
uint64_t rn_window_space(uint32_t windowID);

/// Every Space a window is on (more than one for a window on all desktops). Release with rn_space_id_list_free.
RNStatus rn_copy_window_spaces(uint32_t windowID, RNSpaceIDList *out);
void rn_space_id_list_free(RNSpaceIDList *list);

/// What rn_copy_space_windows returns. The default is yabai's space_window_list: shown top-level document
/// windows, of any level.
typedef CF_OPTIONS(uint32_t, RNWindowListOptions) {
    RNWindowListDefault = 0,
    /// Also minimized windows.
    RNWindowListMinimized = 1u << 0,
    /// Also windows of hidden apps (Cmd-H).
    RNWindowListAppHidden = 1u << 1,
    /// Also windows their app ordered out (closed but kept, or not shown yet).
    RNWindowListOrderedOut = 1u << 2,
    /// Every window, not only top-level document windows: children, panels without document tags, ring's own.
    RNWindowListAnyKind = 1u << 3,
    /// Only the normal (0), floating (3) and modal panel (8) levels.
    RNWindowListStandardLevels = 1u << 4,
};

/// The windows on the given Spaces, as WindowServer orders them, optionally only those of one process
/// (`ownerPid` 0 for every process). A window on more than one of the Spaces is listed once. Windows on no
/// Space (inactive tabs) are never listed. Release with rn_window_id_list_free.
RNStatus rn_copy_space_windows(const uint64_t *spaceIDs, size_t spaceCount, pid_t ownerPid,
                               RNWindowListOptions options, RNWindowIDList *out);

/// rn_copy_space_windows over every Space of every display.
RNStatus rn_copy_all_space_windows(pid_t ownerPid, RNWindowListOptions options, RNWindowIDList *out);

void rn_window_id_list_free(RNWindowIDList *list);

/// Moves windows of any app to a Space with SLSBridgedMoveWindowsToManagedSpaceOperation, through SkyLight's
/// asynchronous bridged dispatcher. One call for the whole list; the windows keep their frame and stacking.
/// Returns once the operation is sent: RNStatusSuccess means dispatched, not arrived. Measured on macOS
/// 15.7.7: about 1 ms per window, 2-3 ms for a few. Use rn_wait_windows_on_space to wait for arrival.
RNStatus rn_move_windows_to_space(const uint32_t *windowIDs, size_t count, uint64_t spaceID);

/// Polls (every 0.25 ms, WindowServer only) until every window reports `spaceID` as one of its Spaces or
/// `timeoutSeconds` passes. Writes the windows that did not arrive to `notArrived` (room for `count`, may be
/// NULL) and returns how many there were: 0 means all arrived.
size_t rn_wait_windows_on_space(const uint32_t *windowIDs, size_t count, uint64_t spaceID,
                                double timeoutSeconds, uint32_t *_Nullable notArrived);

/// Creates a user Space at the end of a display's Spaces (SLSBridgedSpaceCreateOperation through SkyLight's
/// synchronous bridged dispatcher) without switching to it. Returns the new Space's id, already listed by
/// rn_copy_displays, or 0 with the reason in `status`. Needs AppKit set up in this process, but not the main
/// thread or its run loop.
uint64_t rn_create_space(const char *display, RNStatus *_Nullable status);

/// Removes a user Space (SLSBridgedSpaceDestroyOperation, -performWithWMBridgeDelegate). Windows on it go to
/// the display's current Space. Refuses (RNStatusInvalidArgument) a Space that is not a user Space, the
/// current Space of its display (removing it would switch the display) and a display's last user Space.
/// Needs AppKit set up in this process. Asynchronous: the Space leaves rn_copy_displays 2-20 ms after this
/// returns (macOS 15.7.7).
RNStatus rn_destroy_space(uint64_t spaceID);

/// Slides a Space and every window on it by an offset, or back with a zero offset
/// (SLSBridgedSpaceSetTransformOperation, a translation). The offset replaces the one before. One call whatever
/// the number of windows: measured on macOS 15.7.7, two Spaces with six tiled windows each trade places in
/// about 2 ms, where moving the same windows between Spaces takes 9 to 13. While a Space is slid away
/// WindowServer reports its windows' frames moved by the offset the other way (a window at y 40 on a Space slid
/// by 50000 reads y -49960), their apps are told they are no longer visible, and nothing at their old place
/// takes the mouse. Asynchronous: sent when this returns. Needs AppKit set up in this process.
RNStatus rn_space_set_offset(uint64_t spaceID, double dx, double dy);

/// Has a display draw Spaces besides its current one (SLSBridgedShowSpacesOperation): the windows on them
/// come on screen, below the current Space's, and stay until the Spaces are hidden again. The Dock's idea of
/// the current Space does not change. Asynchronous. Needs AppKit set up in this process.
RNStatus rn_show_spaces(const uint64_t *spaceIDs, size_t count);
RNStatus rn_hide_spaces(const uint64_t *spaceIDs, size_t count);

/// Makes a Space the current one of a display, by its reported identifier or real UUID, without the Dock
/// (SLSBridgedManagedDisplaySetCurrentSpaceOperation). WindowServer and every app then take it for the
/// active Space: new windows open on it and Accessibility lists the windows on it. It does not draw the
/// Space or stop drawing the one before; use rn_show_spaces and rn_space_set_offset for that. The Dock
/// keeps believing in the Space it switched to last. Asynchronous; WindowServer is busy for about a
/// millisecond per window on the two Spaces afterwards. Needs AppKit set up in this process.
RNStatus rn_display_set_current_space(const char *display, uint64_t spaceID);

/// Tells WindowServer which process is in front on a Space (SLSBridgedSpaceSetFrontPSNOperation). When a
/// Space becomes a display's current one, WindowServer brings the process it has for that Space to the
/// front, whatever was focused a moment before. Asynchronous. Needs AppKit set up in this process.
RNStatus rn_space_set_front_process(uint64_t spaceID, pid_t pid);

/// Has every window a process shows from now on come up on a Space, whichever Space its display shows
/// (SLSProcessAssignToSpace, what the Dock's "Assign To" does); a Space of 0 ends that. Windows that are up
/// stay where they are. Measured on macOS 15.7.7 with a Java popup, a window at level 101 that is not attached
/// to its app's window: it came up on the assigned Space with no moment on the current one, and on the
/// current one again after the assignment was ended.
RNStatus rn_process_assign_to_space(pid_t pid, uint64_t spaceID);

typedef struct RNRoundedClip {
    uint32_t windowID;
    CGRect frame;
    double topLeft;
    double topRight;
    double bottomRight;
    double bottomLeft;
    double borderTop;
    double borderRight;
    double borderBottom;
    double borderLeft;
} RNRoundedClip;

typedef struct RNSpaceWindowRect {
    uint32_t windowID;
    CGRect frame;
} RNSpaceWindowRect;

RNStatus rn_space_set_rounded_clip(uint64_t spaceID,
                                   const RNRoundedClip *_Nullable clips, size_t clipCount,
                                   const RNSpaceWindowRect *_Nullable windows, size_t windowCount);

CF_ASSUME_NONNULL_END
CF_EXTERN_C_END
