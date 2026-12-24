import CoreGraphics
import RingModel
import Foundation
@testable import RingRender

/// Builds trees by hand, the way the tree operations would leave them: parents, child lists and focus
/// orders are all set. RingRender does not depend on the package with the operations, so the tests do
/// the same few things themselves.
///
/// A child is appended to its parent's focus order when it is attached, so the first child attached is the
/// most recently focused one until `focus(_:)` says otherwise. For an output that makes its first workspace
/// the visible one.
final class Fixture {
    let tree: Tree
    private var lastWindow: WindowID = 100

    init(settings: TreeSettings) {
        tree = Tree(settings: settings)
    }

    @discardableResult
    func output(_ name: String = "Main", frame: CGRect = rect(0, 0, 1000, 600), visibleFrame: CGRect? = nil,
                primary: Bool = true) -> Con {
        let con = tree.makeCon(.output, layout: .output)
        con.name = name
        con.output = OutputInfo(name: name, uuid: "uuid-\(name)", frame: frame, visibleFrame: visibleFrame ?? frame,
                                isPrimary: primary)
        attach(con, to: tree.root)
        return con
    }

    @discardableResult
    func workspace(_ name: String = "1", on output: Con, layout: Layout = .splith) -> Con {
        let con = tree.makeCon(.workspace, layout: layout)
        con.name = name
        con.num = Int(name.prefix(while: \.isNumber)) ?? -1
        attach(con, to: output)
        return con
    }

    /// A window leaf. `percent` 0 leaves the share to the layout pass, which then gives an equal one.
    @discardableResult
    func window(_ app: String, in parent: Con, title: String? = nil, percent: Double = 0,
                border: BorderStyle = .pixel) -> Con {
        let con = tree.makeCon(.con)
        lastWindow += 1
        let info = WindowInfo(id: lastWindow, pid: Int32(lastWindow) + 1000, appName: app,
                              bundleID: "com.example.\(app.lowercased())", title: title ?? "\(app) window")
        con.window = info
        con.name = info.title
        con.borderStyle = border
        con.percent = percent
        attach(con, to: parent)
        return con
    }

    /// A split, tabbed or stacked container.
    @discardableResult
    func container(_ layout: Layout, in parent: Con, percent: Double = 0) -> Con {
        let con = tree.makeCon(.con, layout: layout)
        con.percent = percent
        attach(con, to: parent)
        return con
    }

    /// An empty floating wrapper with the given frame, at the front of the workspace's floating containers.
    @discardableResult
    func floatingWrapper(_ frame: CGRect, on workspace: Con) -> Con {
        let wrapper = tree.makeCon(.floatingCon)
        wrapper.rect = frame
        attach(wrapper, to: workspace)
        return wrapper
    }

    /// A floating window: a wrapper with the given frame and the window inside it. Returns the window.
    @discardableResult
    func floatingWindow(_ app: String, frame: CGRect, on workspace: Con, border: BorderStyle = .pixel) -> Con {
        let leaf = window(app, in: floatingWrapper(frame, on: workspace), border: border)
        leaf.floating = .userOn
        return leaf
    }

    func attach(_ child: Con, to parent: Con) {
        child.parent = parent
        if child.kind == .floatingCon {
            parent.floatingNodes.append(child)
        } else {
            parent.nodes.append(child)
        }
        parent.focusOrder.append(child)
    }

    /// Focuses a container as the tree operations do: it becomes the head of its parent's focus order, and
    /// so on up to the root.
    func focus(_ con: Con) {
        raise(con)
        tree.focused = con
    }

    /// Moves a container to the head of every focus order above it without changing what is focused.
    func raise(_ con: Con) {
        var child = con
        while let parent = child.parent {
            parent.focusOrder.removeAll { $0 === child }
            parent.focusOrder.insert(child, at: 0)
            child = parent
        }
    }

    /// One 1000 by 600 output named "Main" showing workspace "1".
    func singleWorkspace(layout: Layout = .splith) -> Con {
        workspace("1", on: output(), layout: layout)
    }
}

func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: width, height: height)
}

extension Con {
    /// The window id of a leaf the test knows holds a window.
    var windowID: WindowID { window!.id }
}

extension RenderResult {
    func placement(of con: Con) -> WindowPlacement? {
        windows.first { $0.con == con.id }
    }

    func border(of con: Con) -> WindowBorder? {
        borders.first { $0.con == con.id }
    }

    func isVisible(_ con: Con) -> Bool {
        placement(of: con)?.isVisible ?? false
    }
}

/// A small deterministic generator, so tests that try many shapes try the same ones on every run.
struct Lottery {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
    }

    /// A whole number from `range`.
    mutating func pick(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }

    /// `count` positive shares that sum to 1.
    mutating func shares(_ count: Int) -> [Double] {
        let weights = (0..<count).map { _ in Double(pick(1...1000)) }
        let sum = weights.reduce(0, +)
        return weights.map { $0 / sum }
    }
}

extension Fixture {
    /// A fixture whose tree has these settings.
    convenience init(_ configure: (inout TreeSettings) -> Void = { _ in }) {
        var settings = TreeSettings()
        settings.tabBars = true
        configure(&settings)
        self.init(settings: settings)
    }

    /// Renders the tree.
    @discardableResult
    func render() -> RenderResult {
        RingRender.render(tree)
    }
}

/// The error a closure throws, nil if it returns.
func thrownError(_ body: () throws -> Void) -> Error? {
    do {
        try body()
        return nil
    } catch {
        return error
    }
}

/// Whether the error is `SavedStateError.malformed`, whatever the reason.
func isMalformed(_ error: Error?) -> Bool {
    if case .malformed? = error as? SavedStateError { return true }
    return false
}

/// Every node of a `GET_TREE` dump, depth first, the node itself first.
func allNodes(_ node: [String: Any]) -> [[String: Any]] {
    let children = (node["nodes"] as? [[String: Any]] ?? []) + (node["floating_nodes"] as? [[String: Any]] ?? [])
    return [node] + children.flatMap(allNodes)
}

/// The dump of the container with this id.
func dumpedNode(_ id: ConID, in dump: [String: Any]) -> [String: Any]? {
    allNodes(dump).first { $0["id"] as? Int == id }
}

/// An i3 IPC rect as a `CGRect`.
func ipcRect(_ value: Any?) -> CGRect? {
    guard let map = value as? [String: Int], map.count == 4,
          let x = map["x"], let y = map["y"], let width = map["width"], let height = map["height"]
    else { return nil }
    return CGRect(x: x, y: y, width: width, height: height)
}

/// Whether the value is JSON null.
func isNull(_ value: Any?) -> Bool {
    value is NSNull
}
