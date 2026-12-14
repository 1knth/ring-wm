import Foundation

// Who decides focus. In i3 the window manager owns input focus outright. On macOS the system moves focus on its
// own: an app activates, a window closes and its app picks another, the user clicks. ring's tree stays the
// record of what should have focus, and every time macOS reports something else this policy decides whether
// the tree follows macOS or macOS is put back.
//
// The decision never trusts an event's payload or its timing. The caller reads the present state (the front
// app, its key window, whether the window the tree focuses is still there) and asks.

/// i3's `focus_on_window_activation`.
public enum ActivationPolicy: String, Sendable {
    /// Follow a user's own switch (Cmd-Tab, the Dock, a click) to a window on a hidden workspace; mark the
    /// window urgent when an app activates itself.
    case smart
    /// Never switch workspaces for an activation: mark the window urgent.
    case urgent
    /// Always go to the activated window.
    case focus
    /// Ignore activations of windows that are not on screen.
    case none
}

/// Where the window macOS says has focus stands in the tree.
public enum ObservedFocus: Equatable, Sendable {
    /// The front app has no key window, or it is not one ring manages (Spotlight, a menu bar popover, a panel).
    case unmanaged
    /// The desktop has the keyboard: the Finder is in front with none of its windows key.
    case desktop
    /// A managed window that is on screen.
    case visible(UInt32)
    /// A managed window that is not: on a hidden workspace, behind a tab, or in the scratchpad.
    case hidden(UInt32)
}

public struct FocusSituation: Equatable, Sendable {
    /// What macOS has focused now.
    public var observed: ObservedFocus
    /// The window the tree wants focused, nil when the focused workspace is empty.
    public var wanted: UInt32?
    /// A focus request ring made that macOS has not confirmed yet, and how long ago.
    public var pending: UInt32?
    public var pendingAge: TimeInterval
    /// The window that had focus before this change is gone from the screen: closed, minimized, hidden, or its
    /// app quit. macOS then picks a window on its own, and that pick is not the user's.
    public var previousFocusGone: Bool
    /// The user pressed a key or a mouse button, or used Cmd-Tab, moments before this change.
    public var userActed: Bool
    public var policy: ActivationPolicy

    public init(observed: ObservedFocus, wanted: UInt32?, pending: UInt32? = nil, pendingAge: TimeInterval = 0,
                previousFocusGone: Bool = false, userActed: Bool = false, policy: ActivationPolicy = .smart) {
        self.observed = observed
        self.wanted = wanted
        self.pending = pending
        self.pendingAge = pendingAge
        self.previousFocusGone = previousFocusGone
        self.userActed = userActed
        self.policy = policy
    }
}

public enum FocusDecision: Equatable, Sendable {
    /// macOS and the tree agree, or the difference is not ring's business.
    case nothing
    /// A request is still on its way: look again after the grace period.
    case wait
    /// The tree takes the observed window as focused. It is on screen already.
    case adopt(UInt32)
    /// Show the observed window's workspace (or tab) and focus it.
    case follow(UInt32)
    /// Put focus back on the window the tree wants. Nil when the workspace is empty: focus the desktop.
    case reassert(UInt32?)
    /// Mark the observed window urgent, then put focus back as `reassert` does.
    case markUrgent(UInt32, thenFocus: UInt32?)
}

public enum FocusPolicy {
    /// How long macOS gets to confirm a focus request before a different observation counts.
    public static let grace: TimeInterval = 0.25

    public static func decide(_ s: FocusSituation) -> FocusDecision {
        switch s.observed {
        case .visible(let window) where window == s.wanted:
            return .nothing
        case .unmanaged:
            // A panel or popover took the keyboard for a moment. The tree's focus stands, and macOS gives the
            // keyboard back to the app's window when the panel closes.
            return .nothing
        case .desktop where s.wanted == nil:
            // An empty workspace: the desktop is where focus belongs.
            return .nothing
        default:
            break
        }

        // An answer other than the one asked for, while the request may still land.
        if let pending = s.pending, s.pendingAge < grace, s.observed != .visible(pending) {
            return .wait
        }

        switch s.observed {
        case .visible(let window):
            // The user clicked another window on screen, or its app made it key. If the previous window is gone,
            // the tree has already chosen its successor from the focus stack, as i3 does, and that choice wins
            // over the app's.
            return s.previousFocusGone ? .reassert(s.wanted) : .adopt(window)
        case .hidden(let window):
            // macOS fell back to another app because the focused window went away. Stay where the user is.
            if s.previousFocusGone { return .reassert(s.wanted) }
            switch s.policy {
            case .focus: return .follow(window)
            case .smart: return s.userActed ? .follow(window) : .markUrgent(window, thenFocus: s.wanted)
            case .urgent: return .markUrgent(window, thenFocus: s.wanted)
            case .none: return .reassert(s.wanted)
            }
        case .desktop:
            // macOS fell back to the desktop because the focused window went away, which happens when it was
            // its app's last window: the tree's successor gets focus. A click on the desktop is the user's
            // business (renaming a file there needs the keyboard) and is left alone; the tree's focus stands
            // and the next focus command applies it again.
            return s.previousFocusGone ? .reassert(s.wanted) : .nothing
        case .unmanaged:
            return .nothing
        }
    }
}
