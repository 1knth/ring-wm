import CoreGraphics
import Foundation

// The vocabulary of the container tree. ring keeps i3's model: one tree, root at the top, outputs under it,
// workspaces under outputs, split containers and windows under workspaces. Everything here is plain data;
// the operations live in RingTree, the layout pass in RingRender.
//
// Coordinates everywhere in ring are global display points with the origin at the top left of the main
// display and y growing downward: what CoreGraphics and Accessibility use. AppKit's bottom-left coordinates
// are converted at the platform edge and never appear in the tree.

/// A WindowServer window number (CGWindowID).
public typealias WindowID = UInt32

/// A container's identity, unique for the life of the process. What i3 calls `con_id`.
public typealias ConID = Int

public enum Orientation: String, Codable, Sendable, CaseIterable {
    case horizontal, vertical

    public var other: Orientation { self == .horizontal ? .vertical : .horizontal }
}

public enum Direction: String, Codable, Sendable, CaseIterable {
    case left, right, up, down

    public var orientation: Orientation { self == .left || self == .right ? .horizontal : .vertical }
    /// Toward the end of a container's child list: right and down.
    public var isForward: Bool { self == .right || self == .down }
    public var opposite: Direction {
        switch self {
        case .left: .right
        case .right: .left
        case .up: .down
        case .down: .up
        }
    }
}

/// How a container arranges its children. i3's `layout_t` without the dock area.
public enum Layout: String, Codable, Sendable, CaseIterable {
    /// Children side by side.
    case splith
    /// Children one above the other.
    case splitv
    /// One child shown, every child's title bar stacked above it.
    case stacked
    /// One child shown, a tab per child above it.
    case tabbed
    case accordion
    /// The root's and an output's own layout: children are not arranged against each other.
    case output

    public var isSplit: Bool { self == .splith || self == .splitv }
    public var orientation: Orientation? {
        switch self {
        case .splith, .accordion: .horizontal
        case .splitv: .vertical
        default: nil
        }
    }

    public static func split(_ orientation: Orientation) -> Layout { orientation == .horizontal ? .splith : .splitv }
}

/// What new containers on a workspace are wrapped in. i3's `workspace_layout`.
public enum WorkspaceLayout: String, Codable, Sendable {
    case `default`, stacked, tabbed, accordion
}

public enum WorkspaceScope: String, Codable, Equatable, Sendable {
    case global, output
}

/// i3's `fullscreen_mode_t`.
public enum FullscreenMode: String, Codable, Sendable {
    case none
    /// Fills its output.
    case output
    /// Fills every output. ring renders it on its own output; see RingRender.
    case global
}

/// i3's four floating states: whether a container floats and who decided.
public enum FloatingState: String, Codable, Sendable {
    case autoOff, userOff, autoOn, userOn

    public var isFloating: Bool { self == .autoOn || self == .userOn }
}

public enum ScratchpadState: String, Codable, Sendable {
    case none
    /// Moved to the scratchpad and not resized since: shown centred at the default size.
    case fresh
    /// The user moved or resized it while it was shown: keeps its geometry.
    case changed
}

public enum BorderStyle: String, Codable, Sendable {
    /// No border and no title bar.
    case none
    /// A border of `borderWidth` points, no title bar (except in tabbed and stacked containers).
    case pixel
    /// A title bar above the window and a border around it.
    case normal
}

/// The kind of window, from its Accessibility subrole. The names are i3's `window_type` values.
public enum WindowType: String, Codable, Sendable, CaseIterable {
    case normal, dialog, utility, toolbar, splash, menu
    case dropdownMenu = "dropdown_menu"
    case popupMenu = "popup_menu"
    case tooltip, notification
    case unknown
}

/// What ring knows about a managed window. Criteria match against these, IPC reports them.
public struct WindowInfo: Codable, Sendable, Equatable {
    public var id: WindowID
    public var pid: Int32
    /// The app's name as the Dock shows it. i3's `class`.
    public var appName: String
    /// The app's bundle identifier, empty if it has none. i3's `instance` and sway's `app_id`.
    public var bundleID: String
    public var title: String
    /// The Accessibility subrole, such as `AXStandardWindow` or `AXDialog`. i3's `window_role`.
    public var role: String
    public var type: WindowType
    public var isResizable: Bool
    /// False for windows the app does not let enter macOS full screen: a hint that it is a panel.
    public var hasFullscreenButton: Bool
    /// The Accessibility identifier, when the app sets one.
    public var identifier: String?

    public init(id: WindowID, pid: Int32, appName: String, bundleID: String = "", title: String = "",
                role: String = "AXStandardWindow", type: WindowType = .normal, isResizable: Bool = true,
                hasFullscreenButton: Bool = true, identifier: String? = nil) {
        self.id = id
        self.pid = pid
        self.appName = appName
        self.bundleID = bundleID
        self.title = title
        self.role = role
        self.type = type
        self.isResizable = isResizable
        self.hasFullscreenButton = hasFullscreenButton
        self.identifier = identifier
    }
}

/// A display as the tree sees it. Stored on output containers.
public struct OutputInfo: Codable, Sendable, Equatable {
    /// The display's name, unique among connected displays: its localized name, with " (2)" and so on
    /// appended when two displays share one.
    public var name: String
    /// A stable identifier for the physical display (its UUID string).
    public var uuid: String
    /// The whole display, menu bar included.
    public var frame: CGRect
    /// The display without the menu bar and the Dock: where a fullscreen container goes.
    public var visibleFrame: CGRect
    public var isPrimary: Bool
    /// Backing scale factor, 1 or 2.
    public var scale: Double

    public init(name: String, uuid: String, frame: CGRect, visibleFrame: CGRect, isPrimary: Bool, scale: Double = 2) {
        self.name = name
        self.uuid = uuid
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.isPrimary = isPrimary
        self.scale = scale
    }
}

/// Gap sizes in points. Inner gaps separate windows from each other, outer gaps from the screen edges;
/// the space at an edge is the outer gap plus the inner gap, as in i3.
public struct Gaps: Codable, Sendable, Equatable {
    public var inner: Int
    public var top: Int
    public var right: Int
    public var bottom: Int
    public var left: Int

    public init(inner: Int = 0, top: Int = 0, right: Int = 0, bottom: Int = 0, left: Int = 0) {
        self.inner = inner
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
    }

    public static let zero = Gaps()

    public static func + (a: Gaps, b: Gaps) -> Gaps {
        Gaps(inner: a.inner + b.inner, top: a.top + b.top, right: a.right + b.right,
             bottom: a.bottom + b.bottom, left: a.left + b.left)
    }
}
