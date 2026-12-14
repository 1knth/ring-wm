// The private Accessibility calls. Unlike the rest of this package these send messages to the target app and
// wait for its answer, so call them from that app's Accessibility queue, never from the main thread.
#pragma once

#include <ApplicationServices/ApplicationServices.h>
#include "RNCore.h"

CF_EXTERN_C_BEGIN
CF_ASSUME_NONNULL_BEGIN

/// The WindowServer window id of an Accessibility element (_AXUIElementGetWindow).
RNStatus rn_ax_window_id(AXUIElementRef element, uint32_t *windowID);

typedef struct RNAXWindow {
    /// Retained by the list; rn_ax_window_list_free releases it. Retain it to keep it longer.
    AXUIElementRef element;
    uint32_t windowID;
} RNAXWindow;

typedef struct RNAXWindowList {
    RNAXWindow *_Nullable windows;
    size_t count;
} RNAXWindowList;

/// Finds an app's window elements by remote token, including windows on Spaces that are not on screen, which
/// the app's kAXWindowsAttribute leaves out. An AppKit app numbers the elements it has handed out; the token
/// of one is 20 bytes (pid, 0, 'coco', element number), and this tries element numbers 0 to 0x7fff, keeping
/// the elements whose role is AXWindow and that have a window id. A window no Accessibility client has ever
/// asked about has no number and is not found.
///
/// With `wanted` (window ids), stops as soon as all of them are found and keeps only those; with NULL, sweeps
/// the whole range (about 0.7 s for an idle app on macOS 15.7.7). Stops with RNStatusTimedOut, keeping what it
/// found, once `timeoutSeconds` passes (0 or less: no limit), and with RNStatusAppNotResponding if the app
/// does not answer a message within 0.25 s. Release the result with rn_ax_window_list_free.
RNStatus rn_ax_copy_windows_by_token(pid_t pid, const uint32_t *_Nullable wanted, size_t wantedCount,
                                     double timeoutSeconds, RNAXWindowList *out);
void rn_ax_window_list_free(RNAXWindowList *list);

CF_ASSUME_NONNULL_END
CF_EXTERN_C_END
