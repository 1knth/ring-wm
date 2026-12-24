import CoreGraphics
import Foundation

// Deciding what a window is to ring. i3 manages every window X maps unless it is override-redirect; macOS has
// no such flag, so the decision is made from what WindowServer and Accessibility say about the window. The rules
// are pure functions of those facts, so every one of them is tested without a window on screen.

/// What WindowServer says about a window, read without asking its app.
public struct ServerFacts: Equatable, Sendable {
    public var exists: Bool
    public var pid: Int32
    /// Window level: 0 is a normal window, 3 a floating panel, 8 a modal panel.
    public var level: Int
    /// Non-zero for sheets, drawers and other windows attached to a parent.
    public var parentID: UInt32
    /// Tagged as a document or modal window rather than a menu, tooltip or other chrome.
    public var isDocument: Bool
    /// Shown by its app: not ordered out, minimized or hidden. A window parked on another Space is still visible
    /// in this sense.
    public var isVisible: Bool
    public var isMinimized: Bool
    /// Its app is hidden (Cmd-H).
    public var isAppHidden: Bool
    public var isChangingFullscreen: Bool
    /// The Space it is on, 0 for none. An inactive tab of a native tab group is on no Space.
    public var spaceID: UInt64
    /// Whether that Space is a macOS full-screen Space.
    public var isOnFullscreenSpace: Bool
    public var frame: CGRect
    public var cornerRadius: CGFloat?

    public init(exists: Bool = true, pid: Int32, level: Int = 0, parentID: UInt32 = 0, isDocument: Bool = true,
                isVisible: Bool = true, isMinimized: Bool = false, isAppHidden: Bool = false,
                isChangingFullscreen: Bool = false, spaceID: UInt64 = 1, isOnFullscreenSpace: Bool = false,
                frame: CGRect = .zero, cornerRadius: CGFloat? = nil) {
        self.exists = exists
        self.pid = pid
        self.level = level
        self.parentID = parentID
        self.isDocument = isDocument
        self.isVisible = isVisible
        self.isMinimized = isMinimized
        self.isAppHidden = isAppHidden
        self.isChangingFullscreen = isChangingFullscreen
        self.spaceID = spaceID
        self.isOnFullscreenSpace = isOnFullscreenSpace
        self.frame = frame
        self.cornerRadius = cornerRadius
    }
}

/// What a window is doing right now, as far as managing it goes.
public enum Presence: Equatable, Sendable {
    /// Gone, or never something ring manages (a sheet, a menu, a window at a level above panels, its own).
    case absent
    /// On screen, or parked on a Space by ring: a window to manage.
    case present
    /// Still there, but out of the layout until it comes back.
    case suspended(SuspendReason)
    /// Not shown and on no Space: the unselected tab of a native tab group. It may be shown again in place of
    /// the selected tab; which window it then replaces is the tab tracker's call.
    case offSpace
}

public enum SuspendReason: String, Equatable, Sendable, Codable {
    case minimized, appHidden, nativeFullscreen
}

/// What the Accessibility API says about a window, asked of its app once when the window is first seen.
public struct AccessibilityFacts: Equatable, Sendable {
    public var role: String
    /// `AXStandardWindow`, `AXDialog`, `AXSystemDialog`, `AXFloatingWindow`, `AXSystemFloatingWindow`, `AXUnknown`...
    public var subrole: String
    public var title: String
    public var identifier: String?
    public var isResizable: Bool
    public var isMovable: Bool
    public var hasCloseButton: Bool
    public var hasMinimizeButton: Bool
    public var hasZoomButton: Bool
    /// The full-screen button exists and is enabled.
    public var hasFullscreenButton: Bool
    public var isModal: Bool

    public init(role: String = "AXWindow", subrole: String = "AXStandardWindow", title: String = "", identifier: String? = nil,
                isResizable: Bool = true, isMovable: Bool = true, hasCloseButton: Bool = true, hasMinimizeButton: Bool = true,
                hasZoomButton: Bool = true, hasFullscreenButton: Bool = true, isModal: Bool = false) {
        self.role = role
        self.subrole = subrole
        self.title = title
        self.identifier = identifier
        self.isResizable = isResizable
        self.isMovable = isMovable
        self.hasCloseButton = hasCloseButton
        self.hasMinimizeButton = hasMinimizeButton
        self.hasZoomButton = hasZoomButton
        self.hasFullscreenButton = hasFullscreenButton
        self.isModal = isModal
    }
}

/// How a newly seen window enters the tree.
public enum Disposition: Equatable, Sendable {
    /// Not managed: left exactly where its app put it, on every workspace.
    case ignore
    case tile
    case float
}

/// i3's `window_type` values, as far as macOS can tell them apart.
public enum WindowKind: String, Equatable, Sendable {
    case normal, dialog, utility, popup = "popup_menu", unknown
}

public enum WindowClassifier {
    /// Levels ring manages. Anything else (the Dock, the menu bar, screen savers, overlays that float above
    /// every app) is not a window in the window manager's sense.
    public static let managedLevels: Set<Int> = [0, 3, 8]

    /// Whether the window is there to be managed, from WindowServer's facts alone. `ownPID` is ring's own
    /// process: its overlays are never managed.
    public static func presence(_ facts: ServerFacts, ownPID: Int32) -> Presence {
        guard facts.exists, facts.pid != 0, facts.pid != ownPID, facts.parentID == 0, facts.isDocument,
              managedLevels.contains(facts.level) else { return .absent }
        if facts.isMinimized { return .suspended(.minimized) }
        if facts.isAppHidden { return .suspended(.appHidden) }
        if facts.isChangingFullscreen { return .present }
        guard facts.isVisible else { return facts.spaceID == 0 ? .offSpace : .absent }
        // Shown but on no Space: on its way between two Spaces, where a move leaves it for a moment. It is
        // still a window to manage; taking it for gone would throw it out of the layout on every switch.
        if facts.spaceID != 0, facts.isOnFullscreenSpace { return .suspended(.nativeFullscreen) }
        return .present
    }

    public static func isWindow(role: String, subrole: String) -> Bool {
        role == "AXWindow" || subrole == "AXStandardWindow"
    }

    /// i3's window type for the window.
    public static func kind(_ ax: AccessibilityFacts) -> WindowKind {
        guard isWindow(role: ax.role, subrole: ax.subrole) else { return .unknown }
        switch ax.subrole {
        case "AXStandardWindow": return .normal
        case "AXDialog", "AXSystemDialog", "AXSheet": return .dialog
        case "AXFloatingWindow", "AXSystemFloatingWindow": return .utility
        default: return .popup
        }
    }

    /// Apps whose ordinary windows hide their title bar buttons, so a missing full-screen button says nothing
    /// about them. Terminals and editors mostly.
    public static let titleBarOptional: Set<String> = [
        "com.mitchellh.ghostty", "org.alacritty", "net.kovidgoyal.kitty", "com.github.wez.wezterm",
        "com.googlecode.iterm2", "org.gnu.Emacs", "com.microsoft.VSCode", "com.vscodium", "dev.zed.Zed",
        "com.google.Chrome", "org.qutebrowser.qutebrowser", "com.apple.ActivityMonitor", "org.gimp.gimp-2.10",
        "com.valvesoftware.steam.helper",
    ]

    /// How a window enters the tree when no `for_window` rule says otherwise.
    ///
    /// - A window at a panel level, a dialog, or a floating utility window floats.
    /// - A window that cannot be resized floats: tiling it would do nothing.
    /// - A standard window without a usable full-screen button was not made to be big (About boxes, copy
    ///   progress, Calculator): it floats, unless its app is known to hide those buttons.
    /// - A window with no title bar buttons at all and an unknown subrole is a popup: ignored.
    public static func disposition(server: ServerFacts, ax: AccessibilityFacts, bundleID: String) -> Disposition {
        let kind = kind(ax)
        if kind == .unknown { return .ignore }
        if kind == .popup {
            // A borderless window an app draws itself (a launcher bar, a tooltip, a picture-in-picture panel).
            let hasChrome = ax.hasCloseButton || ax.hasMinimizeButton || ax.hasZoomButton
            return hasChrome && ax.isMovable ? .float : .ignore
        }
        guard ax.isMovable else { return .ignore }
        if server.level != 0 || kind != .normal || ax.isModal { return .float }
        if !ax.isResizable { return .float }
        if !ax.hasFullscreenButton, !titleBarOptional.contains(bundleID) { return .float }
        return .tile
    }
}
