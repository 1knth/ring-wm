import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingTree

// Helpers for building trees through the real operations and checking them.

func display(_ name: String, x: CGFloat = 0, y: CGFloat = 0, width: CGFloat = 1000, height: CGFloat = 600,
             primary: Bool = false) -> OutputInfo {
    let frame = CGRect(x: x, y: y, width: width, height: height)
    return OutputInfo(name: name, uuid: name, frame: frame, visibleFrame: frame, isPrimary: primary, scale: 2)
}

/// A tree with one output "A" showing workspace "1".
func oneOutput(_ settings: TreeSettings = TreeSettings()) -> Tree {
    let tree = Tree(settings: settings)
    tree.addOutput(display("A", primary: true))
    return tree
}

/// A tree with outputs "A" (left, primary) and "B" (right), showing workspaces 1 and 2.
func twoOutputs(_ settings: TreeSettings = TreeSettings()) -> Tree {
    let tree = oneOutput(settings)
    tree.addOutput(display("B", x: 1000))
    return tree
}

private var nextWindowID: WindowID = 100

/// Opens a window titled `title` the way a new window arrives: beside the focused container, taking focus.
@discardableResult
func open(_ tree: Tree, _ title: String, floating: Bool = false, focus: Bool = true,
          frame: CGRect = CGRect(x: 100, y: 100, width: 400, height: 300), on workspace: Con? = nil) -> Con {
    nextWindowID += 1
    let info = WindowInfo(id: nextWindowID, pid: 1, appName: title.uppercased(), bundleID: "com.example.\(title)", title: title)
    return tree.manage(info, geometry: frame, floating: floating, workspace: workspace, focus: focus)!
}

/// The container showing a window with this title.
func con(_ tree: Tree, _ title: String) -> Con {
    tree.allCons.first { $0.window?.title == title }!
}

/// Fails the test if the tree breaks an invariant.
func expectSound(_ tree: Tree, sourceLocation: SourceLocation = #_sourceLocation) {
    let problems = tree.validate()
    #expect(problems.isEmpty, "\(problems.joined(separator: "; ")) in \(tree.dump())", sourceLocation: sourceLocation)
}

/// The names of the workspace events since the last call, as "change:name".
func workspaceEvents(_ tree: Tree) -> [String] {
    defer { tree.events.removeAll() }
    return tree.events.compactMap { event in
        if case .workspace(let change, let current, _) = event { return "\(change.rawValue):\(current?.name ?? "-")" }
        return nil
    }
}

func windowEvents(_ tree: Tree) -> [String] {
    defer { tree.events.removeAll() }
    return tree.events.compactMap { event in
        if case .window(let change, let container) = event { return "\(change.rawValue):\(container.window?.title ?? container.description)" }
        return nil
    }
}

/// A small seeded generator, so that a failing random run can be repeated.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}
