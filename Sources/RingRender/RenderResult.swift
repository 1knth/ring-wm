import CoreGraphics
import RingModel
import Foundation

/// Which of i3's `client.*` colour sets a border or a title is drawn in. The raw values are the names i3's
/// config uses after `client.`.
public enum ColorClass: String, Sendable, CaseIterable {
    /// The focused container, or a container inside it.
    case focused
    /// The most recently focused child of its parent, while focus is elsewhere.
    case focusedInactive = "focused_inactive"
    /// The tab of a split container that holds the focused container. i3 only uses this colour set when the
    /// config sets `client.focused_tab_title`; without it, draw `focusedInactive`.
    case focusedTabTitle = "focused_tab_title"
    case unfocused
    case urgent
}

public enum Edge: String, Sendable, CaseIterable {
    case top, right, bottom, left
}

/// A width in points for each edge of a rect.
public struct EdgeWidths: Equatable, Sendable {
    public var top: Int
    public var right: Int
    public var bottom: Int
    public var left: Int

    public init(top: Int = 0, right: Int = 0, bottom: Int = 0, left: Int = 0) {
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
    }

    public static let zero = EdgeWidths()

    public var isZero: Bool { top == 0 && right == 0 && bottom == 0 && left == 0 }

    public subscript(edge: Edge) -> Int {
        switch edge {
        case .top: top
        case .right: right
        case .bottom: bottom
        case .left: left
        }
    }
}

/// Where one managed window goes. There is one of these for every window in the tree, hidden ones included.
public struct WindowPlacement: Equatable, Sendable {
    public var window: WindowID
    public var con: ConID
    /// The frame the window should have, in global points. For a window that is not visible this is the
    /// frame it will have when it is shown again; a scratchpad window keeps the frame it had.
    public var frame: CGRect
    /// False when the window's workspace is not the one its output shows, when it is not the shown child of
    /// a tabbed or stacked container, when a fullscreen container covers its workspace, or when it is in
    /// the scratchpad.
    public var isVisible: Bool
    /// `OutputInfo.uuid` of the output the window is on. Nil for scratchpad windows.
    public var outputUUID: String?
    /// The window is inside a floating container.
    public var isFloating: Bool
    /// The window is its workspace's fullscreen container or inside it.
    public var isFullscreen: Bool
    /// The window's workspace. Nil for scratchpad windows.
    public var workspace: ConID?
    /// What `isVisible` would be if the window's workspace were the one its output shows: false for a window
    /// that is not the shown child of a tabbed or stacked container, for one a fullscreen container covers,
    /// and for the scratchpad.
    public var isShownInWorkspace: Bool

    public init(window: WindowID, con: ConID, frame: CGRect, isVisible: Bool, outputUUID: String?,
                isFloating: Bool, isFullscreen: Bool, workspace: ConID? = nil, isShownInWorkspace: Bool? = nil) {
        self.window = window
        self.con = con
        self.frame = frame
        self.isVisible = isVisible
        self.outputUUID = outputUUID
        self.isFloating = isFloating
        self.isFullscreen = isFullscreen
        self.workspace = workspace
        self.isShownInWorkspace = isShownInWorkspace ?? isVisible
    }
}

/// The border of a visible window. Windows whose border is `none`, hidden by `hide_edge_borders` or the
/// smart rules on every edge, or fullscreen, have no entry.
public struct WindowBorder: Equatable, Sendable {
    public var con: ConID
    public var window: WindowID
    /// The outer edge of the border: the window's frame grown by `widths`.
    public var rect: CGRect
    /// The width of each edge. 0 for an edge that is not drawn: the top of a window under a title bar, and
    /// edges hidden by `hide_edge_borders`.
    public var widths: EdgeWidths
    public var colorClass: ColorClass
    /// The edge drawn in the colour set's indicator colour, showing where the next window would open: the
    /// right edge in a horizontal split, the bottom edge in a vertical one. As in i3's `x_draw_decoration`
    /// it is set on a window that is the only tiling child of its split container (otherwise a split
    /// container looks no different from no split at all), whatever its colour class, and never on a
    /// floating window or for an edge of width 0. Draw it in the indicator colour of `colorClass`; an app
    /// that only wants it on the focused window checks `colorClass == .focused`.
    public var indicator: Edge?

    public init(con: ConID, window: WindowID, rect: CGRect, widths: EdgeWidths, colorClass: ColorClass,
                indicator: Edge?) {
        self.con = con
        self.window = window
        self.rect = rect
        self.widths = widths
        self.colorClass = colorClass
        self.indicator = indicator
    }
}

/// A visible row of titles: the tabs of a tabbed container, the title rows of a stacked container, or the
/// title bar of a single window with a `normal` border.
public struct TitleBar: Equatable, Sendable {
    public enum Kind: String, Sendable {
        /// One row, a tab per child side by side.
        case tabbed
        /// One row per child, top to bottom.
        case stacked
        /// A window's own title bar. It has one tab, for the window itself.
        case window
    }

    public struct Tab: Equatable, Sendable {
        /// The container the tab stands for: a child of the tabbed or stacked container, or the window.
        public var con: ConID
        /// Nil when the tab stands for a split container.
        public var window: WindowID?
        public var rect: CGRect
        /// The text to draw: the window's title run through its `title_format`, or i3's tree
        /// representation (`H[Safari Terminal]`) for a split container.
        public var title: String
        /// The marks to draw next to the title, each of which i3 shows as `[mark]`. Empty when `show_marks`
        /// is off; marks starting with an underscore are never shown.
        public var marks: [String]
        public var colorClass: ColorClass
        public var isUrgent: Bool

        public init(con: ConID, window: WindowID?, rect: CGRect, title: String, marks: [String],
                    colorClass: ColorClass, isUrgent: Bool) {
            self.con = con
            self.window = window
            self.rect = rect
            self.title = title
            self.marks = marks
            self.colorClass = colorClass
            self.isUrgent = isUrgent
        }
    }

    /// The tabbed or stacked container, or the window whose own title bar this is.
    public var con: ConID
    public var kind: Kind
    /// The whole bar: every tab together.
    public var rect: CGRect
    /// In child order: left to right for `tabbed`, top to bottom for `stacked`.
    public var tabs: [Tab]
    /// The workspace the bar is on.
    public var workspace: ConID?

    public init(con: ConID, kind: Kind, rect: CGRect, tabs: [Tab], workspace: ConID? = nil) {
        self.con = con
        self.kind = kind
        self.rect = rect
        self.tabs = tabs
        self.workspace = workspace
    }
}

/// How one output was divided up.
public struct OutputLayout: Equatable, Sendable {
    public var con: ConID
    public var name: String
    public var uuid: String
    /// The whole display.
    public var frame: CGRect
    /// The display without the menu bar and the Dock: what a fullscreen container fills.
    public var visibleFrame: CGRect
    /// `visibleFrame` without the space reserved for an external bar.
    public var usableFrame: CGRect
    /// The workspace the output shows. Nil when it has none.
    public var workspace: ConID?
    /// That workspace's rect: `usableFrame` without the outer gaps in effect on it. `usableFrame` when
    /// there is no workspace.
    public var workspaceRect: CGRect

    public init(con: ConID, name: String, uuid: String, frame: CGRect, visibleFrame: CGRect, usableFrame: CGRect,
                workspace: ConID?, workspaceRect: CGRect) {
        self.con = con
        self.name = name
        self.uuid = uuid
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.usableFrame = usableFrame
        self.workspace = workspace
        self.workspaceRect = workspaceRect
    }
}

/// The visible windows of one shown workspace, front to back.
public struct WorkspaceStacking: Equatable, Sendable {
    public var workspace: ConID
    /// `OutputInfo.uuid` of the output showing the workspace.
    public var outputUUID: String
    /// Front to back: the fullscreen container's windows if there is one (then nothing else, since it
    /// covers the workspace); otherwise the floating windows, the last entry of `floatingNodes` first,
    /// then the tiled windows. Windows that share a container are ordered most recently focused first.
    public var windows: [WindowID]

    public init(workspace: ConID, outputUUID: String, windows: [WindowID]) {
        self.workspace = workspace
        self.outputUUID = outputUUID
        self.windows = windows
    }
}

/// What is under a point. See `RenderResult.target(at:)`.
public enum HitTarget: Equatable, Sendable {
    /// A window or its border.
    case window(con: ConID, window: WindowID)
    /// A tab. `container` is the tabbed or stacked container and `con` the child the tab stands for. For a
    /// window's own title bar both are the window's container.
    case tab(container: ConID, con: ConID)
}

/// A rect that answers to the mouse, with what it stands for.
struct HitRegion: Equatable, Sendable {
    var rect: CGRect
    var target: HitTarget
}

/// Everything the layout pass worked out, as flat lists the app can push to the screen.
///
/// The lists follow the tree: outputs in the order they were added, each output's workspaces in order, then
/// tiling containers depth first before floating ones, and the scratchpad last.
public struct RenderResult: Equatable, Sendable {
    /// Every managed window, hidden ones included.
    public var windows: [WindowPlacement]
    /// The borders to draw. Visible windows only.
    public var borders: [WindowBorder]
    /// The borders of the windows that will be on screen when their workspace is shown, as they are drawn
    /// then: with the focus the workspace gets by being shown. For an app that keeps a hidden workspace's
    /// borders with its windows instead of drawing them again at every switch.
    public var stagedBorders: [WindowBorder] = []
    /// The same for title bars: those of workspaces that are not shown, as they are drawn when they are.
    public var stagedTitleBars: [TitleBar] = []
    /// The title bars to draw. Visible containers only.
    public var titleBars: [TitleBar]
    /// The window that should have keyboard focus: the leaf reached from the focused container by following
    /// each container's most recently focused child. Nil when there is no such window or it is not visible.
    public var focusedWindow: WindowID?
    /// Every visible window from front to back, across outputs. All fullscreen windows come first, then
    /// floating windows (within a workspace the later entries of `floatingNodes` are nearer the front),
    /// then tiled windows, so a floating window that hangs over onto another display stays above that
    /// display's tiled windows, as in i3's `render_root`. Within each of the three bands the focused
    /// workspace's windows come first, and windows that share a container are ordered most recently
    /// focused first.
    public var stacking: [WindowID]
    /// The same order for each shown workspace on its own, in output order.
    public var workspaceStacking: [WorkspaceStacking]
    /// One entry per output, in the order the outputs were added.
    public var outputs: [OutputLayout]

    /// What the mouse can hit, front to back, in the order of `stacking`.
    var regions: [HitRegion]

    var placementIndex: [WindowID: Int] = [:]

    public static func == (lhs: RenderResult, rhs: RenderResult) -> Bool {
        lhs.windows == rhs.windows
            && lhs.borders == rhs.borders
            && lhs.stagedBorders == rhs.stagedBorders
            && lhs.stagedTitleBars == rhs.stagedTitleBars
            && lhs.titleBars == rhs.titleBars
            && lhs.focusedWindow == rhs.focusedWindow
            && lhs.stacking == rhs.stacking
            && lhs.workspaceStacking == rhs.workspaceStacking
            && lhs.outputs == rhs.outputs
            && lhs.regions == rhs.regions
    }

    /// The placement of a window, if the tree manages it.
    public func placement(of window: WindowID) -> WindowPlacement? {
        if !placementIndex.isEmpty {
            guard let index = placementIndex[window], index < windows.count else { return nil }
            let found = windows[index]
            if found.window == window { return found }
        }
        return windows.first { $0.window == window }
    }

    /// The border of a window, if it has one and is visible.
    public func border(of window: WindowID) -> WindowBorder? {
        borders.first { $0.window == window }
    }

    /// The title bar a container owns: a tabbed or stacked container's tabs, or a window's own title bar.
    public func titleBar(of con: ConID) -> TitleBar? {
        titleBars.first { $0.con == con }
    }

    /// How an output was laid out, by its container id.
    public func output(_ con: ConID) -> OutputLayout? {
        outputs.first { $0.con == con }
    }
}
