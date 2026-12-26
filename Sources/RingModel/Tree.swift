import CoreGraphics
import Foundation

/// What the tree operations and the layout pass need to know from the config. The app fills this in from the
/// parsed config; nothing in the tree packages reads a config file.
public struct TreeSettings: Sendable, Equatable {
    public enum DefaultOrientation: String, Sendable { case horizontal, vertical, auto }
    public enum FocusWrapping: String, Sendable { case yes, no, force, workspace }
    public enum HideEdgeBorders: String, Sendable {
        case none, vertical, horizontal, both, smart
        case smartNoGaps = "smart_no_gaps"
    }
    public enum SmartBorders: String, Sendable {
        case off, on
        case noGaps = "no_gaps"
    }
    public enum SmartGaps: String, Sendable {
        case off, on
        case inverseOuter = "inverse_outer"
    }
    public enum PopupDuringFullscreen: String, Sendable {
        case smart, ignore
        case leaveFullscreen = "leave_fullscreen"
    }
    public enum TitleAlign: String, Sendable { case left, center, right }

    /// `workspace <name> output <outputs...>`: the first connected output in the list gets the workspace.
    public struct WorkspaceAssignment: Sendable, Equatable {
        public var workspace: String
        public var outputs: [String]
        public init(workspace: String, outputs: [String]) {
            self.workspace = workspace
            self.outputs = outputs
        }
    }

    /// `default_orientation`. `auto` splits along the output's longer side.
    public var defaultOrientation: DefaultOrientation = .auto
    /// `workspace_layout`.
    public var workspaceLayout: WorkspaceLayout = .default
    public var workspaceScope: WorkspaceScope = .global
    /// `default_border` and `default_floating_border`.
    public var defaultBorderStyle: BorderStyle = .pixel
    public var defaultBorderWidth: Int = 2
    public var defaultFloatingBorderStyle: BorderStyle = .pixel
    public var defaultFloatingBorderWidth: Int = 2
    public var hideEdgeBorders: HideEdgeBorders = .none
    public var smartBorders: SmartBorders = .off
    public var smartGaps: SmartGaps = .off
    /// Global `gaps`.
    public var gaps: Gaps = .zero
    /// `workspace <name> gaps ...`: per-workspace gaps, by workspace name or number as written in the config.
    public var workspaceGaps: [String: Gaps] = [:]
    /// Space kept free at each edge of an output for an external bar (ring's `output <name> reserve ...`),
    /// by output name. The key "*" applies to every output without its own entry.
    public var reserved: [String: Gaps] = [:]
    public var focusWrapping: FocusWrapping = .yes
    public var workspaceAutoBackAndForth = false
    public var popupDuringFullscreen: PopupDuringFullscreen = .smart
    /// `floating_minimum_size` and `floating_maximum_size`. A 0 component leaves i3's default, -1 means no limit.
    public var floatingMinimumSize = CGSize(width: 75, height: 50)
    public var floatingMaximumSize = CGSize(width: 0, height: 0)
    public var workspaceAssignments: [WorkspaceAssignment] = []
    /// Workspace names the config's bindings switch to, in the order they appear. A new output takes the
    /// first one that is neither in use nor assigned to another output, as i3 does.
    public var bindingWorkspaceNames: [String] = []
    public var titleAlign: TitleAlign = .left
    /// Height of a title bar in points, from the configured font.
    public var titleBarHeight: Int = 22
    /// ring's `tab_bars`: whether tabbed and stacked containers draw their row of titles. Without it their
    /// children are laid out in the whole container and drawn with a border on all four sides, and an
    /// external bar can show the tabs from the IPC tree.
    public var tabBars = false
    public var showMarks = true
    public var accordionPadding: Int = 30

    public init() {}
}

/// Something the tree operations did that IPC subscribers hear about. The operations append these to
/// `Tree.events`; the app drains the list after every command and turns each into an i3 event.
/// Containers are held strongly, so one that has left the tree can still be described.
public enum TreeEvent {
    public enum WorkspaceChange: String, Sendable {
        case `init`, empty, focus, move, rename, urgent, reload, restored
    }
    public enum WindowChange: String, Sendable {
        case new, close, focus, title, move, floating, urgent, mark
        case fullscreenMode = "fullscreen_mode"
    }

    /// `current` is the workspace the change is about; `old` the one focus left, for `.focus`.
    case workspace(WorkspaceChange, current: Con?, old: Con?)
    case window(WindowChange, container: Con)
    /// Outputs were added, removed or changed.
    case output
}

/// The whole container tree and the one focused container. i3's `croot` and `focused`.
///
/// Not thread safe: the app owns one tree and touches it on the main thread only.
public final class Tree {
    public static let scratchpadOutputName = "__i3"
    public static let scratchpadWorkspaceName = "__i3_scratch"

    public let root: Con
    /// The focused container: a window leaf, a split container (after `focus parent`), or an empty workspace.
    /// Before the first output is added it is the root.
    public var focused: Con
    public var settings: TreeSettings
    public var clientReserved: [UInt64: Gaps] = [:]
    /// Appended to by the operations, drained by the app.
    public var events: [TreeEvent] = []
    /// The workspace `workspace back_and_forth` returns to.
    public var previousWorkspaceName: String?

    private struct WeakCon {
        weak var value: Con?
    }

    private var nextID: ConID = 1
    private var conByID: [ConID: WeakCon] = [:]
    private var conByWindow: [WindowID: WeakCon] = [:]

    /// An empty tree: the root, the internal output and its scratchpad workspace.
    public init(settings: TreeSettings = TreeSettings()) {
        self.settings = settings
        root = Con(id: 0, kind: .root, layout: .output)
        root.name = "root"
        focused = root

        let internalOutput = makeCon(.output, layout: .output)
        internalOutput.name = Tree.scratchpadOutputName
        internalOutput.parent = root
        root.nodes.append(internalOutput)
        root.focusOrder.append(internalOutput)

        let scratch = makeCon(.workspace, layout: .splith)
        scratch.name = Tree.scratchpadWorkspaceName
        scratch.parent = internalOutput
        internalOutput.nodes.append(scratch)
        internalOutput.focusOrder.append(scratch)
    }

    /// A new container with a fresh id, attached to nothing.
    public func makeCon(_ kind: Con.Kind, layout: Layout = .splith) -> Con {
        defer { nextID += 1 }
        let con = Con(id: nextID, kind: kind, layout: layout)
        if conByID.count > 256 {
            conByID = conByID.filter { $0.value.value != nil }
        }
        conByID[con.id] = WeakCon(value: con)
        return con
    }

    /// Makes sure ids handed out from now on are above `id`. For restoring a saved tree.
    public func reserveIDs(through id: ConID) {
        nextID = max(nextID, id + 1)
    }

    /// The real outputs, in the order they were added. The internal `__i3` output is left out.
    public var outputs: [Con] { root.nodes.filter { $0.kind == .output && !$0.isInternal } }

    public var scratchpadWorkspace: Con {
        root.nodes.first { $0.name == Tree.scratchpadOutputName }!.nodes[0]
    }

    /// Every workspace on a real output, in output order then child order.
    public var workspaces: [Con] {
        var result: [Con] = []
        for output in root.nodes where output.kind == .output && !output.isInternal {
            for child in output.nodes where child.kind == .workspace {
                result.append(child)
            }
        }
        return result
    }

    /// Every container in the tree, the root included.
    public var allCons: [Con] { [root] + root.descendants }

    public func con(id: ConID) -> Con? {
        if id == root.id { return root }
        if let entry = conByID[id] {
            if let hit = entry.value, hit.id == id, hit.isDescendant(of: root) {
                return hit
            }
            conByID.removeValue(forKey: id)
        }
        guard let found = findCon(id: id, in: root) else { return nil }
        conByID[id] = WeakCon(value: found)
        return found
    }

    /// The leaf holding the window, wherever it is, the scratchpad included.
    public func con(window: WindowID) -> Con? {
        if let entry = conByWindow[window] {
            if let hit = entry.value, hit.window?.id == window, hit.isDescendant(of: root) {
                return hit
            }
            conByWindow.removeValue(forKey: window)
        }
        guard let found = findCon(window: window, in: root) else { return nil }
        if conByWindow.count > 256 {
            conByWindow = conByWindow.filter { $0.value.value != nil }
        }
        conByWindow[window] = WeakCon(value: found)
        return found
    }

    private func findCon(id: ConID, in con: Con) -> Con? {
        if con.id == id { return con }
        for child in con.nodes {
            if let found = findCon(id: id, in: child) { return found }
        }
        for child in con.floatingNodes {
            if let found = findCon(id: id, in: child) { return found }
        }
        return nil
    }

    private func findCon(window: WindowID, in con: Con) -> Con? {
        if con.window?.id == window { return con }
        for child in con.nodes {
            if let found = findCon(window: window, in: child) { return found }
        }
        for child in con.floatingNodes {
            if let found = findCon(window: window, in: child) { return found }
        }
        return nil
    }

    /// The visible workspace of an output container: the first workspace in its focus order.
    public func visibleWorkspace(of output: Con) -> Con? { output.focusOrder.first { $0.kind == .workspace } }

    /// Whether the workspace is the one its output shows.
    public func isVisible(workspace: Con) -> Bool {
        guard let output = workspace.parent, !output.isInternal else { return false }
        return visibleWorkspace(of: output) === workspace
    }

    /// The workspace that has focus: the focused container's workspace.
    public var focusedWorkspace: Con? { focused.workspace }

    /// The output that has focus.
    public var focusedOutput: Con? { focused.outputCon }
}
