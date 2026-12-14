import CoreGraphics
import RingModel
import Foundation

/// Why a saved tree could not be read.
public enum SavedStateError: Error, Equatable, CustomStringConvertible {
    /// The data was written by a format this build does not know.
    case unsupportedVersion(Int)
    /// The data is not a saved tree, or describes a tree that cannot exist.
    case malformed(String)

    public var description: String {
        switch self {
        case let .unsupportedVersion(version):
            "saved state has version \(version), this build reads version \(TreeSnapshot.currentVersion)"
        case let .malformed(reason):
            "saved state is malformed: \(reason)"
        }
    }
}

/// The whole container tree as plain data, to carry the layout across a restart of the window manager.
///
/// It holds everything about the tree that cannot be worked out again: every container with its id and
/// fields, the order of children, focus orders, floating containers, the scratchpad, which container is
/// focused, and the workspace `back_and_forth` returns to. The rects are saved too: a floating container's
/// is its position, a scratchpad window's is where it comes back, and with the rest a restored tree
/// describes the screen before it is first rendered. Settings are not part of it, and neither are pending
/// events.
public struct TreeSnapshot: Codable, Equatable, Sendable {
    /// The format this build writes and reads. It changes whenever a snapshot written before could be
    /// misread after.
    public static let currentVersion = 1

    public struct Node: Codable, Equatable, Sendable {
        public var id: ConID
        public var kind: Con.Kind
        public var layout: Layout
        public var lastSplitLayout: Layout
        public var workspaceLayout: WorkspaceLayout
        public var percent: Double
        public var rect: CGRect
        public var windowRect: CGRect
        public var decoRect: CGRect
        public var geometry: CGRect
        public var name: String
        public var num: Int
        public var window: WindowInfo?
        public var output: OutputInfo?
        public var marks: [String]
        public var fullscreenMode: FullscreenMode
        public var floating: FloatingState
        public var sticky: Bool
        public var scratchpadState: ScratchpadState
        public var urgent: Bool
        public var urgentSince: Date?
        public var borderStyle: BorderStyle
        public var borderWidth: Int
        public var titleFormat: String?
        public var gapsOffset: Gaps
        /// Tiling children, in layout order.
        public var nodes: [Node]
        /// Floating children, back to front.
        public var floatingNodes: [Node]
        /// The ids of all children, most recently focused first.
        public var focusOrder: [ConID]
    }

    public var version: Int
    /// The id of the focused container.
    public var focused: ConID
    public var previousWorkspaceName: String?
    public var root: Node
}

public extension TreeSnapshot {
    /// Reads a snapshot written by `encoded()`.
    ///
    /// Throws `SavedStateError.unsupportedVersion` for data of another format version and
    /// `SavedStateError.malformed` for anything that is not a snapshot at all.
    init(data: Data) throws {
        struct Header: Decodable {
            var version: Int
        }
        let decoder = JSONDecoder()
        let header: Header
        do {
            header = try decoder.decode(Header.self, from: data)
        } catch {
            throw SavedStateError.malformed("no format version: \(TreeSnapshot.describe(error))")
        }
        guard header.version == TreeSnapshot.currentVersion else {
            throw SavedStateError.unsupportedVersion(header.version)
        }
        do {
            self = try decoder.decode(TreeSnapshot.self, from: data)
        } catch {
            throw SavedStateError.malformed(TreeSnapshot.describe(error))
        }
    }

    /// The snapshot as JSON. Throws `SavedStateError.malformed` if the tree holds a number JSON cannot
    /// express, such as a percent that is not finite.
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            return try encoder.encode(self)
        } catch {
            throw SavedStateError.malformed(TreeSnapshot.describe(error))
        }
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case let DecodingError.keyNotFound(key, context):
            "missing \(path(context.codingPath + [key]))"
        case let DecodingError.typeMismatch(_, context), let DecodingError.valueNotFound(_, context),
             let DecodingError.dataCorrupted(context):
            "\(context.debugDescription) at \(path(context.codingPath))"
        case let EncodingError.invalidValue(_, context):
            "\(context.debugDescription) at \(path(context.codingPath))"
        default:
            String(describing: error)
        }
    }

    private static func path(_ codingPath: [CodingKey]) -> String {
        codingPath.isEmpty ? "the top level" : codingPath.map(\.stringValue).joined(separator: ".")
    }
}

/// Captures one container and everything in it.
public func snapshot(of con: Con) -> TreeSnapshot.Node {
    TreeSnapshot.Node(
        id: con.id, kind: con.kind, layout: con.layout, lastSplitLayout: con.lastSplitLayout,
        workspaceLayout: con.workspaceLayout, percent: con.percent, rect: con.rect,
        windowRect: con.windowRect, decoRect: con.decoRect, geometry: con.geometry, name: con.name,
        num: con.num, window: con.window, output: con.output, marks: con.marks,
        fullscreenMode: con.fullscreenMode, floating: con.floating, sticky: con.sticky,
        scratchpadState: con.scratchpadState, urgent: con.urgent, urgentSince: con.urgentSince,
        borderStyle: con.borderStyle, borderWidth: con.borderWidth, titleFormat: con.titleFormat,
        gapsOffset: con.gapsOffset, nodes: con.nodes.map { snapshot(of: $0) },
        floatingNodes: con.floatingNodes.map { snapshot(of: $0) }, focusOrder: con.focusOrder.map(\.id)
    )
}

/// Captures the tree as it is now.
public func snapshot(of tree: Tree) -> TreeSnapshot {
    TreeSnapshot(version: TreeSnapshot.currentVersion, focused: tree.focused.id,
                 previousWorkspaceName: tree.previousWorkspaceName, root: snapshot(of: tree.root))
}

/// Gives a container everything a node captured of it, children included. `cons` collects them by id.
private func fill(_ con: Con, from node: TreeSnapshot.Node, into cons: inout [ConID: Con]) {
    cons[node.id] = con
    con.kind = node.kind
    con.layout = node.layout
    con.lastSplitLayout = node.lastSplitLayout
    con.workspaceLayout = node.workspaceLayout
    con.percent = node.percent
    con.rect = node.rect
    con.windowRect = node.windowRect
    con.decoRect = node.decoRect
    con.geometry = node.geometry
    con.name = node.name
    con.num = node.num
    con.window = node.window
    con.output = node.output
    con.marks = node.marks
    con.fullscreenMode = node.fullscreenMode
    con.floating = node.floating
    con.sticky = node.sticky
    con.scratchpadState = node.scratchpadState
    con.urgent = node.urgent
    con.urgentSince = node.urgentSince
    con.borderStyle = node.borderStyle
    con.borderWidth = node.borderWidth
    con.titleFormat = node.titleFormat
    con.gapsOffset = node.gapsOffset

    func child(_ node: TreeSnapshot.Node) -> Con {
        let child = Con(id: node.id, kind: node.kind, layout: node.layout)
        child.parent = con
        fill(child, from: node, into: &cons)
        return child
    }
    con.nodes = node.nodes.map(child)
    con.floatingNodes = node.floatingNodes.map(child)
    // Validation made sure the focus order names exactly the children.
    con.focusOrder = node.focusOrder.compactMap { cons[$0] }
}

/// Rebuilds a window's container that was captured on its own, outside any tree: the container of a window
/// that is minimized or hidden, alone or inside the floating container that holds its rect. Returns the
/// window's container, the container at the top (the same, or the floating one, which the caller has to hold
/// on to: a container does not keep its parent alive) and the highest id used, for the tree it goes back
/// into to keep free.
///
/// Throws `SavedStateError.malformed` for anything else.
public func restoreWindowContainer(_ node: TreeSnapshot.Node) throws -> (con: Con, top: Con, highestID: ConID) {
    let leaf: TreeSnapshot.Node
    if node.kind == .floatingCon, node.nodes.count == 1, node.floatingNodes.isEmpty, node.focusOrder == [node.nodes[0].id] {
        leaf = node.nodes[0]
    } else {
        leaf = node
    }
    guard leaf.kind == .con, leaf.window != nil, leaf.nodes.isEmpty, leaf.floatingNodes.isEmpty, leaf.focusOrder.isEmpty,
          leaf.id > 0, node.id > 0, leaf.percent.isFinite else {
        throw SavedStateError.malformed("container \(node.id) is not a window's container")
    }
    var cons: [ConID: Con] = [:]
    let top = Con(id: node.id, kind: node.kind, layout: node.layout)
    fill(top, from: node, into: &cons)
    guard let con = cons[leaf.id] else { throw SavedStateError.malformed("container \(leaf.id) is missing") }
    return (con, top, max(node.id, leaf.id))
}

/// Rebuilds the tree a snapshot was taken of: the same containers with the same ids in the same places,
/// the same focus, and ids reserved so that new containers get fresh ones.
///
/// Throws `SavedStateError.unsupportedVersion` for a snapshot of another format version and
/// `SavedStateError.malformed` when the snapshot does not describe a tree the model allows; nothing is
/// built from a snapshot that fails either check.
public func restore(_ snapshot: TreeSnapshot, settings: TreeSettings = TreeSettings()) throws -> Tree {
    guard snapshot.version == TreeSnapshot.currentVersion else {
        throw SavedStateError.unsupportedVersion(snapshot.version)
    }
    let highestID = try validate(snapshot)

    let tree = Tree(settings: settings)
    let root = tree.root
    // A new tree comes with its own internal output and scratchpad. The saved ones replace them.
    root.nodes.removeAll()
    root.floatingNodes.removeAll()
    root.focusOrder.removeAll()

    var cons: [ConID: Con] = [:]
    fill(root, from: snapshot.root, into: &cons)

    guard let focused = cons[snapshot.focused] else {
        throw SavedStateError.malformed("the focused container \(snapshot.focused) is not in the tree")
    }
    tree.focused = focused
    tree.previousWorkspaceName = snapshot.previousWorkspaceName
    tree.reserveIDs(through: highestID)
    return tree
}

/// Checks that a snapshot describes a tree the model allows, so that restoring it cannot produce a tree
/// the rest of ring would trip over. Returns the highest container id in it.
private func validate(_ snapshot: TreeSnapshot) throws -> ConID {
    func fail(_ reason: String) -> SavedStateError { .malformed(reason) }

    let root = snapshot.root
    guard root.kind == .root else { throw fail("the top container is \(root.kind.rawValue), not the root") }
    guard root.id == 0 else { throw fail("the root has id \(root.id), not 0") }

    var ids = Set<ConID>()
    var windows = Set<WindowID>()

    /// The kind every tiling child of a container must have.
    func childKind(of kind: Con.Kind) -> Con.Kind {
        switch kind {
        case .root: .output
        case .output: .workspace
        case .workspace, .con, .floatingCon: .con
        }
    }

    func check(_ node: TreeSnapshot.Node) throws {
        let label = "container \(node.id)"
        guard node.id >= 0 else { throw fail("\(label) has a negative id") }
        guard ids.insert(node.id).inserted else { throw fail("the id \(node.id) is used twice") }
        guard node.percent.isFinite else { throw fail("\(label) has a percent that is not a number") }

        if let window = node.window {
            guard node.kind == .con else { throw fail("\(label) holds a window but is a \(node.kind.rawValue)") }
            guard node.nodes.isEmpty, node.floatingNodes.isEmpty else {
                throw fail("\(label) holds a window and has children")
            }
            guard windows.insert(window.id).inserted else { throw fail("window \(window.id) is in the tree twice") }
        }
        if node.kind == .output, !node.name.hasPrefix("__"), node.output == nil {
            throw fail("output \(node.id) has no display information")
        }

        let expected = childKind(of: node.kind)
        for child in node.nodes where child.kind != expected {
            throw fail("\(label) is a \(node.kind.rawValue) with a \(child.kind.rawValue) as a child")
        }
        if node.kind != .workspace, !node.floatingNodes.isEmpty {
            throw fail("\(label) has floating children but is not a workspace")
        }
        for child in node.floatingNodes where child.kind != .floatingCon {
            throw fail("\(label) has a \(child.kind.rawValue) among its floating containers")
        }

        let children = (node.nodes + node.floatingNodes).map(\.id)
        guard node.focusOrder.count == children.count, Set(node.focusOrder) == Set(children) else {
            throw fail("the focus order of \(label) does not list exactly its children")
        }

        for child in node.nodes + node.floatingNodes {
            try check(child)
        }
    }
    try check(root)

    // `Tree.scratchpadWorkspace` relies on these two being there.
    let internalOutputs = root.nodes.filter { $0.name == Tree.scratchpadOutputName }
    guard internalOutputs.count == 1 else {
        throw fail("expected one \(Tree.scratchpadOutputName) output, found \(internalOutputs.count)")
    }
    guard internalOutputs[0].nodes.first?.name == Tree.scratchpadWorkspaceName else {
        throw fail("the \(Tree.scratchpadOutputName) output does not start with the scratchpad workspace")
    }
    guard ids.contains(snapshot.focused) else {
        throw fail("the focused container \(snapshot.focused) is not in the tree")
    }
    return ids.max() ?? 0
}
