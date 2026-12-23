// Window facts as WindowServer reports them. These talk to WindowServer only, never to the window's app, and
// may be called from any thread.
//
// What the raw state means, measured on macOS 15.7.7 (attributes bit 0x2 is "shown"):
//   shown window, on screen or parked on a Space that is not:  attributes 0x3, ordered in, on its Space
//   ordered out by its app (orderOut:):                        attributes 0x1, not ordered in, Space unchanged
//   minimized:                                                 attributes 0x1, tag 0x1000000000000000, not ordered in
//   app hidden (Cmd-H):                                        attributes 0x1, tag 0x8000000000, not ordered in
//   inactive tab of a native tab group:                        attributes 0x1, not ordered in, on no Space
#pragma once

#include "RNCore.h"

CF_EXTERN_C_BEGIN
CF_ASSUME_NONNULL_BEGIN

typedef struct RNWindowInfo {
    uint32_t windowID;
    /// False if WindowServer does not know the window; every other field is then zero.
    bool exists;
    /// The owner, through its connection; 0 if unknown.
    pid_t pid;
    int32_t ownerConnection;
    /// Global coordinates, origin at the top left of the main display, in points.
    CGRect frame;
    int32_t level;
    uint32_t parentID;
    uint64_t tags;
    uint64_t attributes;
    bool isOrderedIn;
    /// The first Space the window is on; 0 if on none.
    uint64_t spaceID;

    /// Shown on its Space (attributes 0x2), whether or not that Space is on screen.
    bool isVisible;
    bool isMinimized;
    /// Its app is hidden (Cmd-H).
    bool isAppHidden;
    bool isChangingFullscreen;
    /// Not shown, not minimized, not hidden, but still on a Space: its app ordered it out.
    bool isOrderedOut;
    /// A document window not shown and on no Space: an unselected tab of a native macOS tab group. Selecting it
    /// shows it on the current Space, even if the group was on another. A window its app closed but has not
    /// released yet looks the same to WindowServer (seen on macOS 15.7.7); Accessibility tells them apart.
    bool isInactiveTab;
    /// A top-level document or modal window, shown or not (JankyBorders window_suitable, yabai's tag test): no
    /// parent, the document tags, not attached, not excluded from the window cycle.
    bool isDocument;

    /// The window's corner radius in points: from SkyLight on macOS 26 and later, else the standard radius
    /// of a titled window.
    double cornerRadius;
    /// True when SkyLight reported the radius, false when it is the fallback constant.
    bool cornerRadiusReported;
} RNWindowInfo;

/// The radius rn_window_info reports where SkyLight does not expose one (before macOS 26).
extern const double RNFallbackCornerRadius;

RNWindowInfo rn_window_info(uint32_t windowID);

/// rn_window_info for several windows with one WindowServer query. `out` has room for `count`; entry i
/// describes windowIDs[i].
RNStatus rn_copy_window_infos(const uint32_t *windowIDs, size_t count, RNWindowInfo *out);

typedef struct RNWindowInfoList {
    RNWindowInfo *_Nullable infos;
    size_t count;
} RNWindowInfoList;

RNStatus rn_copy_all_window_infos(pid_t ownerPid, RNWindowListOptions options,
                                  const uint32_t *_Nullable extraWindowIDs, size_t extraCount,
                                  RNWindowInfoList *out);
void rn_window_info_list_free(RNWindowInfoList *list);

/// The frame alone, one WindowServer call; CGRectNull if the window is gone.
CGRect rn_window_frame(uint32_t windowID);

/// The topmost window at a point in global top-left coordinates (SLSFindWindowAndOwner, as yabai's
/// window_manager_find_window_at_point), skipping windows of `excludedConnection` (0 skips none; pass
/// rn_main_connection() to look through this process's own windows). Any level and kind: the menu bar,
/// the Dock and overlays count. Returns 0 if there is none; `ownerConnection` gets the owner's connection.
uint32_t rn_window_at_point(CGPoint point, int32_t excludedConnection, int32_t *_Nullable ownerConnection);

CF_ASSUME_NONNULL_END
CF_EXTERN_C_END
