import CoreGraphics
import Foundation

/// A node of the container tree. i3's `Con`.
///
/// The shape of the tree, top down:
///
///     root
///     ├── output "__i3"                  internal, never rendered
///     │   └── workspace "__i3_scratch"   the scratchpad: its floatingNodes are the hidden scratchpad windows
///     └── output "Built-in Retina Display"
///         ├── workspace "1"              exactly one workspace per output is visible: the output's
///         │   ├── con (window)             first entry in `focusOrder`
///         │   ├── con splitv
///         │   │   ├── con (window)
///         │   │   └── con (window)
///         │   └── floatingNodes
///         │       └── floatingCon        a wrapper whose `rect` is the floating frame
///         │           └── con (window)
///         └── workspace "2"
///
/// Unlike i3, an output's workspaces are its direct children: there is no "content" container and there are
/// no dock areas. The IPC tree dump adds the "content" level back for clients that expect it.
///
/// A `con` is either a leaf holding a window (`window != nil`, no children) or a split container (children,
/// no window). Classes are compared and hashed by identity.
public final class Con {
    public enum Kind: String, Codable, Sendable {
        case root, output, workspace, con, floatingCon
    }

    public let id: ConID
    public var kind: Kind
    public weak var parent: Con?

    /// Tiling children, in layout order (left to right, top to bottom).
    public var nodes: [Con] = []
    /// Floating children. Workspaces only. Each is a `.floatingCon` wrapper. Later entries are nearer the front.
    public var floatingNodes: [Con] = []
    /// Every child, tiling and floating, most recently focused first. i3's `focus_head`.
    /// An output's first entry is its visible workspace.
    public var focusOrder: [Con] = []

    public var layout: Layout
    /// The split layout to go back to on `layout toggle split` from tabbed or stacked.
    public var lastSplitLayout: Layout = .splith
    /// Workspaces only: what new top-level containers are wrapped in.
    public var workspaceLayout: WorkspaceLayout = .default

    /// This container's share of its parent along the parent's axis. The tiling children of a split, tabbed or
    /// stacked container sum to 1.
    public var percent: Double = 0

    // Written by the layout pass (RingRender). All absolute, in global points.

    /// The space the container takes, title bar and border included.
    public var rect: CGRect = .zero
    /// Leaves only: the frame the window itself should have.
    public var windowRect: CGRect = .zero
    /// The title bar, `.zero` when the container has none.
    public var decoRect: CGRect = .zero

    /// The frame a window prefers when it floats: where it was before it was tiled, or where its app put it.
    public var geometry: CGRect = .zero

    /// A workspace's or output's name, a window's title for leaves, empty otherwise.
    public var name: String = ""
    /// Workspaces only: the number its name starts with, or -1.
    public var num: Int = -1

    /// Leaves only.
    public var window: WindowInfo?
    /// Outputs only.
    public var output: OutputInfo?

    public var marks: [String] = []
    public var fullscreenMode: FullscreenMode = .none
    public var floating: FloatingState = .autoOff
    public var sticky = false
    public var scratchpadState: ScratchpadState = .none

    public var urgent = false
    public var urgentSince: Date?

    public var borderStyle: BorderStyle = .pixel
    /// Points. -1 means the configured default for the container's kind (tiling or floating).
    public var borderWidth: Int = -1
    /// i3's `title_format`, nil for the default (`%title`).
    public var titleFormat: String?

    /// Workspaces only: gaps set for this workspace by the `gaps ... current` command, on top of the settings.
    public var gapsOffset: Gaps = .zero

    public init(id: ConID, kind: Kind, layout: Layout = .splith) {
        self.id = id
        self.kind = kind
        self.layout = layout
    }
}

extension Con: Hashable {
    public static func == (a: Con, b: Con) -> Bool { a === b }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

extension Con: CustomStringConvertible {
    public var description: String {
        switch kind {
        case .root: "root"
        case .output: "output(\(name))"
        case .workspace: "workspace(\(name))"
        case .floatingCon: "floating#\(id)"
        case .con:
            if let window { "window#\(id)(\(window.id) \(window.appName))" } else { "\(layout.rawValue)#\(id)" }
        }
    }
}

// Structure queries that need no policy. Anything that changes the tree is in RingTree.
public extension Con {
    var isLeaf: Bool { nodes.isEmpty && floatingNodes.isEmpty }
    /// A leaf holding a window.
    var isWindow: Bool { window != nil }
    /// A `.con` without a window: a split, tabbed or stacked container.
    var isSplitContainer: Bool { kind == .con && window == nil }
    /// i3 keeps hidden scaffolding in workspaces and outputs whose names start with two underscores.
    var isInternal: Bool { (kind == .workspace || kind == .output) && name.hasPrefix("__") }

    /// The nearest ancestor of `kind`, the container itself included.
    func enclosing(_ kind: Kind) -> Con? {
        var con: Con? = self
        while let current = con {
            if current.kind == kind { return current }
            con = current.parent
        }
        return nil
    }

    /// The workspace this container is on, itself if it is one. Nil for outputs and the root.
    var workspace: Con? { enclosing(.workspace) }
    /// The output container this container is on, itself if it is one. Nil for the root.
    var outputCon: Con? { enclosing(.output) }
    /// The `.floatingCon` wrapper this container is inside, if it floats.
    var floatingWrapper: Con? { enclosing(.floatingCon) }
    /// Whether the container is inside a floating wrapper, at any depth.
    var isInsideFloating: Bool { floatingWrapper != nil }

    /// Whether `ancestor` is this container or above it.
    func isDescendant(of ancestor: Con) -> Bool {
        var con: Con? = self
        while let current = con {
            if current === ancestor { return true }
            con = current.parent
        }
        return false
    }

    /// Every container below this one, depth first, tiling children before floating ones.
    var descendants: [Con] {
        var result: [Con] = []
        func walk(_ con: Con) {
            for child in con.nodes {
                result.append(child)
                walk(child)
            }
            for child in con.floatingNodes {
                result.append(child)
                walk(child)
            }
        }
        walk(self)
        return result
    }

    /// Every window leaf at or below this container.
    var windowLeaves: [Con] {
        var result: [Con] = []
        func walk(_ con: Con) {
            if con.window != nil { result.append(con) }
            for child in con.nodes { walk(child) }
            for child in con.floatingNodes { walk(child) }
        }
        walk(self)
        return result
    }

    /// i3's orientation of a container: horizontal for splith and tabbed, vertical for splitv and stacked.
    var orientation: Orientation? {
        switch layout {
        case .splith, .tabbed: .horizontal
        case .splitv, .stacked: .vertical
        case .output: nil
        }
    }
}
