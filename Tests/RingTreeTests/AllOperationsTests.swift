import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingTree

// Every operation of the package, thrown at trees at random. Whatever the order, the tree must stay sound.

/// Windows that are out of the tree for the while, to come back at some later step.
nonisolated(unsafe) private var parkedWindows: [Parked] = []

@discardableResult
private func randomStep(_ tree: Tree, _ step: Int, _ titles: inout Int, _ generator: inout SeededGenerator) throws -> Int {
    let windows = tree.allCons.filter { $0.window != nil && $0.workspace?.isInternal == false }
    let anywhere = tree.allCons.filter { $0.window != nil }
    let containers = tree.allCons.filter { ($0.kind == .con || $0.kind == .workspace) && $0.workspace?.isInternal == false }
    func window() -> Con? { windows.randomElement(using: &generator) }
    func direction() -> Direction { Direction.allCases.randomElement(using: &generator)! }
    func name() -> String { ["1", "2", "3", "4", "5: mail", "2:3", "web"].randomElement(using: &generator)! }
    func outputSelector() -> OutputSelector {
        [.direction(direction()), .next, .prev, .primary, .nonprimary, .current].randomElement(using: &generator)!
    }
    // Rects as a layout pass would leave them, roughly: the pixel maths needs something to work with.
    for con in tree.allCons where con.kind == .workspace || con.kind == .con {
        if con.rect.width < 10 { con.rect = CGRect(x: 0, y: 0, width: 800, height: 600) }
        if con.windowRect.width < 10 { con.windowRect = con.rect }
    }

    let operation = Int.random(in: 0..<44, using: &generator)
    defer { lastOperation = operation }
    switch operation {
    case 40, 41:
        // A window is minimized or its app hidden: out of the tree whole, from anywhere.
        if let con = anywhere.randomElement(using: &generator), let kept = tree.park(con) { parkedWindows.append(kept) }
    case 42, 43:
        // And comes back, whatever happened to its place meanwhile.
        if !parkedWindows.isEmpty {
            let kept = parkedWindows.remove(at: Int.random(in: 0..<parkedWindows.count, using: &generator))
            if let window = kept.con.window, let back = tree.unpark(kept, window: window, geometry: kept.con.geometry,
                                                                    focus: Bool.random(using: &generator)) {
                #expect(back === kept.con && back.parent != nil)
            } else {
                Issue.record("a parked window did not go back into the tree")
            }
        }
    case 0, 1, 2, 3:
        titles += 1
        open(tree, "w\(titles)", floating: Int.random(in: 0..<5, using: &generator) == 0, focus: Bool.random(using: &generator))
    case 4, 5:
        if let con = anywhere.randomElement(using: &generator) { tree.unmanage(con) }
    case 6:
        try? tree.show([.name(name()), .number("\(Int.random(in: 1...6, using: &generator))"), .next, .prev, .nextOnOutput,
                        .prevOnOutput, .backAndForth, .current].randomElement(using: &generator)!,
                       noAutoBackAndForth: Bool.random(using: &generator))
    case 7:
        if let con = window() { tree.focus(con) }
    case 8:
        tree.focusDirection(direction())
    case 9:
        tree.focusNext(forward: Bool.random(using: &generator))
        tree.focusSibling(forward: Bool.random(using: &generator))
    case 10:
        if Bool.random(using: &generator) { tree.focusParent() } else { tree.focusChild() }
    case 11:
        try? tree.focusMode([.floating, .tiling, .toggle].randomElement(using: &generator)!)
    case 12:
        if let output = tree.outputs.randomElement(using: &generator) { tree.focusOutput(output) }
    case 13:
        if let con = containers.randomElement(using: &generator) {
            tree.split(con, Bool.random(using: &generator) ? .horizontal : .vertical)
        }
    case 14:
        if let con = containers.randomElement(using: &generator) { tree.splitToggle(con) }
    case 15:
        if let con = containers.randomElement(using: &generator) {
            tree.setLayout(con, [.default, .splith, .splitv, .stacked, .tabbed].randomElement(using: &generator)!)
        }
    case 16:
        if let con = containers.randomElement(using: &generator) {
            tree.toggleLayout(con, [.split, .all, .cycle([.split, .tabbed, .stacked]), .cycle([.splith, .splitv])].randomElement(using: &generator)!)
        }
    case 17, 18, 19:
        if let con = Bool.random(using: &generator) ? window() : containers.filter({ $0.kind == .con }).randomElement(using: &generator) {
            try? tree.move(con, direction(), pixels: Int.random(in: 1...300, using: &generator))
        }
    case 20:
        if let con = window() {
            try? tree.move(con, to: [.name(name()), .number("\(Int.random(in: 1...6, using: &generator))"), .next, .prev, .current,
                                     .backAndForth].randomElement(using: &generator)!)
        }
    case 21:
        if let con = window() { try? tree.move(con, toOutputs: [outputSelector()]) }
    case 22:
        if let con = window() { try? tree.moveWorkspace(of: con, toOutputs: [outputSelector()]) }
    case 23:
        if let a = window(), let b = window() { try? tree.swap(a, with: b) }
    case 24:
        if let con = window() {
            tree.mark(con, ["m", "n", "o"].randomElement(using: &generator)!, mode: Bool.random(using: &generator) ? .add : .replace,
                      toggle: Bool.random(using: &generator))
        }
        if let con = window() { try? tree.move(con, toMark: ["m", "n", "o"].randomElement(using: &generator)!) }
    case 25:
        tree.unmark(Bool.random(using: &generator) ? window() : nil, Bool.random(using: &generator) ? "m" : nil)
    case 26:
        if let con = window() {
            if con.isFloating { tree.floatingDisable(con) } else { tree.floatingEnable(con, automatic: Bool.random(using: &generator)) }
        }
    case 27:
        if let con = window() {
            try? tree.moveFloating(con, [.center(absolute: Bool.random(using: &generator)), .point(CGPoint(x: 500, y: 300)),
                                         .position(x: Int.random(in: -50...1500, using: &generator), xIsPPT: false, y: 40, yIsPPT: true, absolute: false)]
                                       .randomElement(using: &generator)!)
        }
    case 28:
        if let con = window() { tree.toggleFullscreen(con, mode: Bool.random(using: &generator) ? .output : .global) }
    case 29:
        if let con = window() {
            try? tree.resize(con, grow: Bool.random(using: &generator),
                             [.width, .height, .left, .right, .up, .down].randomElement(using: &generator)!,
                             px: Int.random(in: 0...400, using: &generator), ppt: Int.random(in: 0...60, using: &generator))
        }
    case 30:
        if let con = window() {
            try? tree.resizeSet(con, width: Bool.random(using: &generator) ? (Int.random(in: 1...120, using: &generator), true) : nil,
                                height: Bool.random(using: &generator) ? (Int.random(in: 20...900, using: &generator), false) : nil)
        }
    case 31:
        if let con = window(), !con.isInsideFloating {
            var frame = con.windowRect
            frame.size.width += CGFloat(Int.random(in: -200...200, using: &generator))
            frame.origin.y += CGFloat(Int.random(in: -100...100, using: &generator))
            tree.resizeTiled(con, toFrame: frame)
        }
    case 32:
        if let con = window() { try? tree.moveToScratchpad(con) }
    case 33:
        try? tree.scratchpadShow(Bool.random(using: &generator) ? nil : anywhere.randomElement(using: &generator))
    case 34:
        if let con = window() { tree.setSticky(con, [.enable, .disable, .toggle].randomElement(using: &generator)!) }
    case 35 where Bool.random(using: &generator):
        let primary = tree.outputs.randomElement(using: &generator)!
        for output in tree.outputs {
            var info = output.output!
            info.isPrimary = output === primary
            tree.updateOutput(output, info)
        }
    case 35:
        if tree.outputs.count < 3 {
            let count = tree.outputs.count
            tree.addOutput(display("O\(step)", x: CGFloat(1000 * (count % 2)), y: CGFloat(600 * (count / 2))))
        } else if let output = tree.outputs.randomElement(using: &generator) {
            tree.removeOutput(output)
        }
    case 36:
        try? tree.renameWorkspace(from: Bool.random(using: &generator) ? nil : name(), to: name())
    case 37:
        if let a = containers.filter({ $0.kind == .con }).randomElement(using: &generator), let b = containers.randomElement(using: &generator) {
            tree.drop(a, onto: b, side: Bool.random(using: &generator) ? direction() : nil)
        }
    case 38:
        if let con = window() { tree.setUrgency(con, Bool.random(using: &generator)) }
    default:
        if let con = window() {
            tree.setBorder(con, [.normal, .pixel, .none, .toggle].randomElement(using: &generator)!)
            tree.changeGaps(.inner, all: Bool.random(using: &generator), .plus, 2)
        }
    }
    return operation
}

/// The operation the last step chose, for the failure message.
nonisolated(unsafe) private var lastOperation = -1

/// How many seeds to run. `RING_SOAK=200 swift test --filter everyOperation` for a long soak.
private let seeds = 1...(ProcessInfo.processInfo.environment["RING_SOAK"].flatMap { Int($0) } ?? 16)

@Test(.serialized, arguments: seeds)
func everyOperationKeepsTheTreeSound(seed: Int) {
    var generator = SeededGenerator(seed: UInt64(seed) &* 7919)
    var settings = TreeSettings()
    settings.workspaceAutoBackAndForth = seed % 2 == 0
    settings.focusWrapping = [.yes, .no, .force, .workspace][seed % 4]
    settings.workspaceLayout = [.default, .tabbed, .stacked, .accordion][seed % 4]
    settings.workspaceScope = seed % 3 == 0 ? .global : .output
    if seed % 5 == 0 { settings.workspaceAssignments = [TreeSettings.WorkspaceAssignment(workspace: "2", outputs: ["O"])] }
    let tree = oneOutput(settings)
    parkedWindows = []
    var titles = 0
    var trace: [String] = []
    for step in 0..<1200 {
        do {
            try randomStep(tree, step, &titles, &generator)
        } catch {
            Issue.record("seed \(seed) step \(step): threw \(error)")
            return
        }
        trace.append(tree.dump())
        let names = tree.workspaces.map(\.name)
        let problems = tree.validate() + (Set(names).count == names.count ? [] : ["two workspaces share a name: \(names)"])
        if !problems.isEmpty {
            Issue.record("seed \(seed) step \(step) operation \(lastOperation): \(problems.joined(separator: "; "))\nafter:  \(trace.last!.prefix(600))\nbefore: \(trace.dropLast().last?.prefix(600) ?? "")")
            return
        }
    }
}
