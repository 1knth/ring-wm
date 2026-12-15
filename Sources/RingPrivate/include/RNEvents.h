// WindowServer notifications and Mission Control state.
//
// Delivery: SkyLight runs notify procs when this process drains its WindowServer connection's event port, a
// source on the main run loop. With AppKit set up (NSApplication.shared), events arrive whenever the main
// run loop runs in the default mode: [NSApp run], -nextEventMatchingMask: or CFRunLoopRunInMode on the main
// thread (all three seen on macOS 15.7.7; a process without AppKit was not tried). A busy main thread holds
// them back. The callback always runs on the main thread: should SkyLight ever call in on another thread, the
// event is handed to the main queue. Treat every event as a hint to read the current state, not as the state
// itself: events come late, twice, or out of order.
#pragma once

#include "RNCore.h"

CF_EXTERN_C_BEGIN
CF_ASSUME_NONNULL_BEGIN

/// The WindowServer notification numbers, as SLSRegisterNotifyProc takes them.
typedef CF_ENUM(uint32_t, RNEventKind) {
    /// An event record WindowServer sends a window's owner (0xf8 bytes, the window id at 0x3c). On macOS 15.7.7
    /// it arrived only for this process's own windows, watched or not.
    RNEventKindWindowUpdate = 723,
    // Per-window kinds: for other processes' windows, delivered only for windows named in
    // rn_events_watch_windows (this process's own windows were seen to get them regardless).
    RNEventKindWindowClose = 804,
    RNEventKindWindowMove = 806,
    RNEventKindWindowResize = 807,
    RNEventKindWindowReorder = 808,
    RNEventKindWindowLevel = 811,
    RNEventKindWindowUnhide = 815,
    RNEventKindWindowHide = 816,
    RNEventKindWindowTitle = 1322,
    // Every window, with the Space it was created on or removed from.
    RNEventKindWindowCreate = 1325,
    RNEventKindWindowDestroy = 1326,
    /// A Space was created or removed. macOS also makes short-lived Spaces of its own that are on no display's
    /// list and read as RNSpaceTypeUnknown: Mission Control one for as long as it is open, the minimize and
    /// unminimize animations one each (macOS 15.7.7).
    RNEventKindSpaceCreated = 1327,
    RNEventKindSpaceDestroyed = 1328,
    /// The current Space of a display changed.
    RNEventKindSpaceChange = 1401,
    /// The front process changed. `pid` is the new front process.
    RNEventKindFrontAppChange = 1508,
    /// Mission Control was entered (yabai: connection notification 1204). Not posted on macOS 15.7.7 when
    /// Mission Control is opened with `open -a "Mission Control"`; use the Space events and
    /// rn_mission_control_is_showing instead.
    RNEventKindMissionControlEnter = 1204,
};

typedef struct RNEvent {
    RNEventKind kind;
    /// The window for window kinds; 0 otherwise.
    uint32_t windowID;
    /// The Space for WindowCreate/WindowDestroy and SpaceCreated/SpaceDestroyed; 0 otherwise.
    uint64_t spaceID;
    /// The owner for WindowCreate, the new front process for FrontAppChange; 0 otherwise (read the window's
    /// owner with rn_window_info when needed).
    pid_t pid;
} RNEvent;

typedef void (*RNEventCallback)(const RNEvent *event, void *_Nullable context);

/// Registers for every RNEventKind and sends them to `callback`. Calling it again replaces the callback and
/// context. Each kind is registered on its own, so one that WindowServer refuses costs only itself:
/// RNStatusSuccess means at least one was accepted (rn_events_unregistered_kinds lists the others),
/// RNStatusFailed none, RNStatusUnavailable that SLSRegisterNotifyProc is missing.
RNStatus rn_events_start(RNEventCallback callback, void *_Nullable context);
RNStatus rn_events_start_filtered(RNEventCallback callback, void *_Nullable context,
                                  const RNEventKind *_Nullable kinds, size_t kindCount);

/// While started: the kinds whose registration was refused (all accepted on macOS 15.7.7 except, when
/// SLSRegisterConnectionNotifyProc is missing, MissionControlEnter). Writes up to `capacity` kinds and
/// returns how many there are; 0 when not started.
size_t rn_events_unregistered_kinds(RNEventKind *_Nullable kinds, size_t capacity);

/// Stops delivery and removes the registrations.
void rn_events_stop(void);

/// The windows whose per-window events are wanted (SLSRequestNotificationsForWindows). Each call replaces the
/// previous list; an empty list stops them.
RNStatus rn_events_watch_windows(const uint32_t *_Nullable windowIDs, size_t count);

/// Whether Mission Control is on screen: the Dock orders in a display-sized window at level 18, on no Space,
/// while Mission Control shows, and has none otherwise. Read from WindowServer's on-screen window list (no
/// message to the Dock); costs about 3 ms, so check it when a hint arrives (an unlisted Space created), not on
/// a timer. On macOS 15.7.7, with Mission Control opened by `open -a "Mission Control"`: true from about 150 ms
/// after the Space event of its opening, false again by the time its Space is removed; one reading of about 60
/// taken while it was open came back false, so confirm a change with a second reading 50-100 ms later. App
/// Exposé and Show Desktop were not tried.
bool rn_mission_control_is_showing(void);

CF_ASSUME_NONNULL_END
CF_EXTERN_C_END
