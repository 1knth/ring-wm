import RingModel
import Foundation

// What must be true of the tree after every operation, and a compact way to write a tree down.

public extension Tree {
    /// Every invariant the tree breaks, empty when it is sound. The tests call this after each step.
    func validate() -> [String] {
        var problems: [String] = []
        var ids: Set<ConID> = []
        var windows: Set<WindowID> = []
        var marks: Set<String> = []
        var reachesFocused = focused === root

        func check(_ con: Con) {
            if !ids.insert(con.id).inserted { problems.append("\(con): id \(con.id) is used twice") }
            if con === focused { reachesFocused = true }
            if let window = con.window, !windows.insert(window.id).inserted {
                problems.append("\(con): window \(window.id) is in the tree twice")
            }
            for mark in con.marks where !marks.insert(mark).inserted {
                problems.append("\(con): mark \"\(mark)\" is used twice")
            }
            let children = con.nodes + con.floatingNodes
            for child in children where child.parent !== con {
                problems.append("\(child): parent is \(child.parent.map(String.init(describing:)) ?? "nil"), not \(con)")
            }
            if Set(con.focusOrder.map(ObjectIdentifier.init)) != Set(children.map(ObjectIdentifier.init))
                || con.focusOrder.count != children.count {
                problems.append("\(con): focus order \(con.focusOrder) does not list its children \(children) once each")
            }
            if !con.floatingNodes.isEmpty, con.kind != .workspace {
                problems.append("\(con): only a workspace has floating containers")
            }
            for wrapper in con.floatingNodes where wrapper.kind != .floatingCon {
                problems.append("\(wrapper): a workspace's floating list holds floating containers only")
            }
            for child in con.nodes where child.kind == .floatingCon {
                problems.append("\(child): a floating container among tiling children of \(con)")
            }
            switch con.kind {
            case .root:
                for child in con.nodes where child.kind != .output { problems.append("\(child): the root holds outputs only") }
            case .output:
                for child in con.nodes where child.kind != .workspace { problems.append("\(child): an output holds workspaces only") }
                if !con.isInternal {
                    if con.nodes.isEmpty { problems.append("\(con): no workspace") }
                    var lastNumber = -1
                    var sawNamed = false
                    for workspace in con.nodes {
                        if workspace.num == -1 {
                            sawNamed = true
                        } else {
                            if sawNamed { problems.append("\(workspace): numbered workspace after a named one") }
                            if workspace.num < lastNumber { problems.append("\(workspace): workspaces are not in number order") }
                            lastNumber = workspace.num
                        }
                    }
                    let visible = con.focusOrder.first
                    for workspace in con.nodes where workspace !== visible && workspace.nodes.isEmpty && workspace.floatingNodes.isEmpty {
                        problems.append("\(workspace): empty and not shown, but still there")
                    }
                }
            case .workspace:
                for child in con.nodes where child.kind != .con { problems.append("\(child): a workspace's tiling children are containers") }
                if con.window != nil { problems.append("\(con): a workspace has no window") }
            case .floatingCon:
                if con.nodes.count != 1 { problems.append("\(con): a floating container has \(con.nodes.count) children, not one") }
                if con.parent?.kind != .workspace { problems.append("\(con): a floating container belongs to a workspace") }
            case .con:
                if con.window != nil, !children.isEmpty { problems.append("\(con): a window with children") }
                if con.window == nil, con.nodes.isEmpty { problems.append("\(con): an empty split container") }
                for child in con.nodes where child.kind != .con { problems.append("\(child): not a container inside \(con)") }
            }
            if con.kind == .workspace || con.kind == .con || con.kind == .floatingCon, !con.nodes.isEmpty {
                let total = con.nodes.reduce(0) { $0 + $1.percent }
                if abs(total - 1) > 0.0001 { problems.append("\(con): its children's shares add up to \(total)") }
                for child in con.nodes where child.percent <= 0 { problems.append("\(child): share \(child.percent)") }
            }
            for child in children { check(child) }
        }
        check(root)

        if !reachesFocused { problems.append("the focused container \(focused) is not in the tree") }
        if outputs.isEmpty {
            if focused !== root { problems.append("no outputs, but focus is on \(focused)") }
        } else if focused === root || focused.kind == .output {
            problems.append("focus is on \(focused), not on a workspace or below")
        } else if focused.workspace?.isInternal == true {
            problems.append("focus is inside the scratchpad")
        } else {
            // The focused container heads the focus order all the way up.
            var current = focused
            while let parent = current.parent {
                if parent.focusOrder.first !== current { problems.append("\(current) is on the focus path but not first in \(parent)'s focus order") }
                current = parent
            }
        }
        return problems
    }

    /// The tree on one line, for tests and logs. Outputs as `NAME{...}`, the workspace shown marked `>`,
    /// containers as `H[...]` `V[...]` `T[...]` `S[...]`, windows by title, floating containers after `|`.
    /// `*` marks the focused container, `!` a fullscreen one, `^` an urgent one.
    func dump() -> String {
        func flags(_ con: Con) -> String {
            (con.fullscreenMode != .none ? "!" : "") + (con.urgent && con.kind != .workspace ? "^" : "") + (con === focused ? "*" : "")
        }
        func letter(_ layout: Layout) -> String {
            switch layout {
            case .splith: return "H"
            case .splitv: return "V"
            case .tabbed: return "T"
            case .stacked: return "S"
            case .accordion: return "A"
            case .output: return "O"
            }
        }
        func show(_ con: Con) -> String {
            if let window = con.window { return (window.title.isEmpty ? "#\(window.id)" : window.title) + flags(con) }
            return letter(con.layout) + "[" + con.nodes.map(show).joined(separator: " ") + "]" + flags(con)
        }
        func workspace(_ con: Con, visible: Bool) -> String {
            var inside = con.nodes.map(show).joined(separator: " ")
            if !con.floatingNodes.isEmpty {
                inside += (inside.isEmpty ? "" : " ") + "| " + con.floatingNodes.map { $0.nodes.map(show).joined(separator: " ") + flags($0) }.joined(separator: " ")
            }
            return (visible ? ">" : "") + con.name + ":" + letter(con.layout) + "[" + inside + "]" + flags(con)
        }
        var parts = outputs.map { output in
            output.name + "{" + output.nodes.map { workspace($0, visible: $0 === output.focusOrder.first) }.joined(separator: " ") + "}"
        }
        let scratch = scratchpadWorkspace
        if !scratch.floatingNodes.isEmpty || !scratch.nodes.isEmpty {
            parts.append("scratch{" + scratch.floatingNodes.map { $0.nodes.map(show).joined(separator: " ") }.joined(separator: " ") + "}")
        }
        return parts.joined(separator: " ")
    }
}
