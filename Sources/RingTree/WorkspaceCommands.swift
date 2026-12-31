import CoreGraphics
import RingModel
import Foundation

// The workspace commands: switching workspace, moving containers to a workspace or an output, renaming a
// workspace and moving a workspace to an output. After i3's workspace.c (`workspace_next` and friends,
// `workspace_back_and_forth`) and commands.c (`cmd_workspace*`, `cmd_move_con_to_workspace*`,
// `cmd_rename_workspace`, `cmd_move_con_to_output`).

/// A workspace as a command names it.
public enum WorkspaceSelector: Equatable, Sendable {
    case name(String)
    /// `workspace number <n>`: the text given, whose leading number picks an existing workspace; when none has
    /// that number a workspace with exactly this text as its name is made.
    case number(String)
    case next, prev, nextOnOutput, prevOnOutput
    case current
    case backAndForth
}

public extension Tree {
    /// The workspace `workspace next|prev|next_on_output|prev_on_output` would go to, without going there.
    /// Also the existing workspace a name, a number, `current` or `back_and_forth` means. Nil for a name or
    /// number that does not exist, and for the turns when there is no other workspace to go to.
    func workspace(_ selector: WorkspaceSelector) -> Con? {
        switch selector {
        case .name(let name):
            if settings.workspaceScope == .output {
                return existingWorkspace(named: scopedWorkspaceName(text: name, on: focusedOutput ?? outputs.first))
            }
            return existingWorkspace(named: name)
        case .number(let text):
            let number = Self.workspaceNumber(ofName: text)
            guard number != -1 else { return nil }
            if settings.workspaceScope == .output {
                return existingScopedWorkspace(forNumberText: text, on: focusedOutput ?? outputs.first)
            }
            return existingWorkspace(number: number)
        case .current:
            return focusedWorkspace
        case .backAndForth:
            return previousWorkspaceName.flatMap { existingWorkspace(named: $0) }
        case .next, .prev, .nextOnOutput, .prevOnOutput:
            guard let target = turn(selector), target !== focusedWorkspace else { return nil }
            return target
        }
    }

    func swipeWorkspace(next: Bool, wrap: Bool = false) -> Con? {
        guard let current = focusedWorkspace, !current.isInternal, let output = current.parent else { return nil }
        let all = output.nodes.filter { $0.kind == .workspace && !$0.isInternal }
        guard let index = all.firstIndex(where: { $0 === current }) else { return nil }
        let isUser: (Con) -> Bool = { !Self.isAgentWorkspaceName($0.name) }
        if next {
            if let after = all[(index + 1)...].first(where: isUser) { return after }
            guard wrap, let first = all[..<index].first(where: isUser) else { return nil }
            return first
        } else {
            if let before = all[..<index].last(where: isUser) { return before }
            guard wrap, let last = all[(index + 1)...].last(where: isUser) else { return nil }
            return last
        }
    }
}

private extension Tree {
    /// Where a turn (`next`, `prev`, `next_on_output`, `prev_on_output`) leads from the focused workspace, as
    /// i3 computes it: the focused workspace itself when there is nowhere else to go. Nil without a focused
    /// workspace.
    func turn(_ selector: WorkspaceSelector) -> Con? {
        guard let current = focusedWorkspace, !current.isInternal else { return nil }
        switch selector {
        case .next: return nextWorkspace(from: current)
        case .prev: return previousWorkspace(from: current)
        case .nextOnOutput: return nextWorkspaceOnOutput(from: current)
        case .prevOnOutput: return previousWorkspaceOnOutput(from: current)
        default: return nil
        }
    }

    /// The workspace after `current` among every output's: numbered ones by number, then named ones in tree
    /// order, wrapping round. i3's `workspace_next`, loop for loop.
    func nextWorkspace(from current: Con) -> Con? {
        var next: Con?, first: Con?, firstOpposite: Con?
        if current.num == -1 {
            // A named workspace: the named one after it.
            if let siblings = current.parent?.nodes, let index = siblings.firstIndex(where: { $0 === current }),
               index + 1 < siblings.count {
                return siblings[index + 1]
            }
            var foundCurrent = false
            for output in outputs {
                for child in output.nodes where child.kind == .workspace {
                    if first == nil { first = child }
                    if firstOpposite == nil || (child.num != -1 && child.num < firstOpposite!.num) { firstOpposite = child }
                    if child === current {
                        foundCurrent = true
                    } else if child.num == -1, foundCurrent {
                        return child
                    }
                }
            }
        } else {
            // A numbered workspace: the next number up.
            for output in outputs {
                for child in output.nodes where child.kind == .workspace {
                    if first == nil || (child.num != -1 && child.num < first!.num) { first = child }
                    if firstOpposite == nil, child.num == -1 { firstOpposite = child }
                    if child.num == -1 { break }
                    if current.num < child.num, next == nil || child.num < next!.num { next = child }
                }
            }
        }
        return next ?? firstOpposite ?? first
    }

    /// The workspace before `current` among every output's, the same order backwards. i3's `workspace_prev`.
    func previousWorkspace(from current: Con) -> Con? {
        var previous: Con?, firstOpposite: Con?, last: Con?
        if current.num == -1 {
            // A named workspace: the named one before it.
            if let siblings = current.parent?.nodes, let index = siblings.firstIndex(where: { $0 === current }),
               index > 0, siblings[index - 1].num == -1 {
                return siblings[index - 1]
            }
            var foundCurrent = false
            for output in outputs.reversed() {
                for child in output.nodes.reversed() where child.kind == .workspace {
                    if last == nil { last = child }
                    if firstOpposite == nil || (child.num != -1 && child.num > firstOpposite!.num) { firstOpposite = child }
                    if child === current {
                        foundCurrent = true
                    } else if child.num == -1, foundCurrent {
                        return child
                    }
                }
            }
        } else {
            // A numbered workspace: the next number down.
            for output in outputs.reversed() {
                for child in output.nodes.reversed() where child.kind == .workspace {
                    if last == nil || (child.num != -1 && last!.num < child.num) { last = child }
                    if firstOpposite == nil, child.num == -1 { firstOpposite = child }
                    if child.num == -1 { continue }
                    if current.num > child.num, previous == nil || child.num > previous!.num { previous = child }
                }
            }
        }
        return previous ?? firstOpposite ?? last
    }

    /// The workspace after `current` on its own output, numbered ones first, wrapping round. i3's
    /// `workspace_next_on_output`.
    func nextWorkspaceOnOutput(from current: Con) -> Con? {
        guard let output = current.parent else { return nil }
        let children = output.nodes.filter { $0.kind == .workspace }
        var next: Con?
        if current.num == -1 {
            if let index = children.firstIndex(where: { $0 === current }), index + 1 < children.count {
                next = children[index + 1]
            }
        } else {
            for child in children {
                if child.num == -1 { break }
                if current.num < child.num, next == nil || child.num < next!.num { next = child }
            }
        }
        if next == nil {
            // The first named workspace after it.
            var foundCurrent = false
            for child in children {
                if child === current {
                    foundCurrent = true
                } else if child.num == -1, current.num != -1 || foundCurrent {
                    return child
                }
            }
        }
        if next == nil {
            // Round to the start: the lowest number, else the first.
            for child in children where next == nil || (child.num != -1 && child.num < next!.num) {
                next = child
            }
        }
        return next
    }

    /// The workspace before `current` on its own output. i3's `workspace_prev_on_output`.
    func previousWorkspaceOnOutput(from current: Con) -> Con? {
        guard let output = current.parent else { return nil }
        let children = output.nodes.filter { $0.kind == .workspace }
        var previous: Con?
        if current.num == -1 {
            if let index = children.firstIndex(where: { $0 === current }), index > 0, children[index - 1].num == -1 {
                previous = children[index - 1]
            }
        } else {
            for child in children.reversed() where child.num != -1 {
                if current.num > child.num, previous == nil || child.num > previous!.num { previous = child }
            }
        }
        if previous == nil {
            // The last named workspace before it.
            var foundCurrent = false
            for child in children.reversed() {
                if child === current {
                    foundCurrent = true
                } else if child.num == -1, current.num != -1 || foundCurrent {
                    return child
                }
            }
        }
        if previous == nil {
            // Round to the end: the highest number, else the last.
            for child in children.reversed() where previous == nil || child.num > previous!.num {
                previous = child
            }
        }
        return previous
    }
}

// MARK: Switching workspace

public extension Tree {
    /// `workspace ...`: shows the workspace, creating it when it is named and does not exist. With
    /// `workspace_auto_back_and_forth` on and the target already focused, goes to the previous one instead,
    /// unless `noAutoBackAndForth`. Nothing happens for a turn with nowhere to go, for `back_and_forth` with
    /// no previous workspace (as in i3) and for `current`. i3's `cmd_workspace`, `cmd_workspace_name`,
    /// `cmd_workspace_number` and `cmd_workspace_back_and_forth`.
    func show(_ selector: WorkspaceSelector, noAutoBackAndForth: Bool = false) throws(TreeError) {
        if case .name(let name) = selector, Self.isInternalWorkspaceName(name) {
            throw TreeError("You cannot switch to the i3-internal workspaces (\"\(name)\").")
        }
        // i3 refuses without a message (success false); the caller needs a reason to report.
        if fullscreenCon(in: root, mode: .global) != nil {
            throw TreeError("Cannot switch workspace while in global fullscreen")
        }
        switch selector {
        case .name(let name):
            if settings.workspaceScope == .output {
                let resolved = resolveScopedTarget(name: name, on: focusedOutput ?? outputs.first)
                if !noAutoBackAndForth, maybeBackAndForth(to: resolved.name) { return }
                if let workspace = workspace(named: resolved.name, on: resolved.output) { show(workspace: workspace) }
                return
            }
            if !noAutoBackAndForth, maybeBackAndForth(to: name) { return }
            if let workspace = workspace(named: name) { show(workspace: workspace) }
        case .number(let text):
            let number = try Self.parseWorkspaceNumber(text)
            if settings.workspaceScope == .output {
                let targetOutput = focusedOutput ?? outputs.first
                if let existing = existingScopedWorkspace(forNumberText: text, on: targetOutput) {
                    if !noAutoBackAndForth, maybeBackAndForth(to: existing.name) { return }
                    show(workspace: existing)
                    return
                }
                let resolved = resolveScopedTarget(name: text, on: targetOutput)
                if let workspace = workspace(named: resolved.name, on: resolved.output) { show(workspace: workspace) }
                return
            }
            guard let existing = existingWorkspace(number: number) else {
                if let workspace = workspace(named: text) { show(workspace: workspace) }
                return
            }
            if !noAutoBackAndForth, maybeBackAndForth(to: existing.name) { return }
            show(workspace: existing)
        case .next, .prev, .nextOnOutput, .prevOnOutput:
            if let workspace = turn(selector) { show(workspace: workspace) }
        case .backAndForth:
            workspaceBackAndForth()
        case .current:
            return
        }
    }
}

private extension Tree {
    /// The number `workspace number` and `move to workspace number` take from their text, or i3's error.
    static func parseWorkspaceNumber(_ text: String) throws(TreeError) -> Int {
        let number = workspaceNumber(ofName: text)
        guard number != -1 else { throw TreeError("Could not parse initial part of \"\(text)\" as a number.") }
        return number
    }

    /// When the workspace named is the focused one: goes back and forth if `workspace_auto_back_and_forth` is
    /// on, and either way there is nothing more to do (true). i3's `maybe_back_and_forth`.
    func maybeBackAndForth(to name: String) -> Bool {
        guard let current = focusedWorkspace, current.name == name else { return false }
        if settings.workspaceAutoBackAndForth { workspaceBackAndForth() }
        return true
    }

    /// Shows the workspace focus was on before, making it again if it went away. i3's
    /// `workspace_back_and_forth`.
    func workspaceBackAndForth() {
        if let workspace = backAndForthWorkspace() { show(workspace: workspace) }
    }

    /// The workspace `back_and_forth` means, made if it no longer exists. Nil when focus has not been on
    /// another workspace yet. i3's `workspace_back_and_forth_get`.
    func backAndForthWorkspace() -> Con? {
        guard let name = previousWorkspaceName else { return nil }
        return workspace(named: name)
    }

    func resolveScopedTarget(name: String, on output: Con?) -> (name: String, output: Con?) {
        if Self.hasMonitorPrefix(name) {
            return (name, nil)
        }
        return (scopedWorkspaceName(text: name, on: output), output)
    }

    func existingScopedWorkspace(forNumberText text: String, on output: Con?) -> Con? {
        if let parts = Self.monitorPrefixParts(text) {
            if let exact = existingWorkspace(named: text) { return exact }
            let number = Self.workspaceNumber(ofName: String(parts.remainder))
            return workspaces.first { Self.monitorPrefixIndex($0.name) == parts.index && $0.num == number }
        }
        let number = Self.workspaceNumber(ofName: text)
        guard number != -1 else { return nil }
        guard let output else { return existingWorkspace(number: number) }
        let index = monitorIndex(of: output) ?? 1
        if index > 1 {
            return workspaces.first { Self.monitorPrefixIndex($0.name) == index && $0.num == number }
        }
        let home = assignedOutput(forWorkspace: text, number: number) ?? output
        return home.nodes.first { $0.kind == .workspace && !Self.hasMonitorPrefix($0.name) && $0.num == number }
    }
}

// MARK: Moving a container to a workspace

public extension Tree {
    /// `move [container] to workspace ...`: moves `con` there, next to what is focused there, keeping focus on
    /// the current workspace. A named or numbered workspace that does not exist is made; with
    /// `workspace_auto_back_and_forth` on and the target focused, the previous workspace is the target instead,
    /// unless `noAutoBackAndForth`. A turn with nowhere else to go, and `current`, mean the focused workspace,
    /// which brings a container from elsewhere here. A workspace made for the move that ends up unused is
    /// dropped. The caller calls this for the focused container or for each container the criteria match.
    /// i3's `cmd_move_con_to_workspace`, `cmd_move_con_to_workspace_name`, `cmd_move_con_to_workspace_number`
    /// and `cmd_move_con_to_workspace_back_and_forth`.
    func move(_ con: Con, to selector: WorkspaceSelector, noAutoBackAndForth: Bool = false) throws(TreeError) {
        let conOutput = con.workspace?.outputCon
        let targetOutput = (conOutput?.isInternal == false ? conOutput : nil) ?? focusedOutput ?? outputs.first
        var candidates: [Con] = []
        switch selector {
        case .name(let name):
            if Self.isInternalWorkspaceName(name) {
                throw TreeError("You cannot move containers to i3-internal workspaces (\"\(name)\").")
            }
            if settings.workspaceScope == .output {
                let resolved = resolveScopedTarget(name: name, on: targetOutput)
                if let workspace = workspace(named: resolved.name, on: resolved.output) { candidates.append(workspace) }
            } else if let workspace = workspace(named: name) {
                candidates.append(workspace)
            }
        case .number(let text):
            let number = try Self.parseWorkspaceNumber(text)
            if settings.workspaceScope == .output {
                if let existing = existingScopedWorkspace(forNumberText: text, on: targetOutput) {
                    candidates.append(existing)
                } else {
                    let resolved = resolveScopedTarget(name: text, on: targetOutput)
                    if let workspace = workspace(named: resolved.name, on: resolved.output) { candidates.append(workspace) }
                }
            } else if let workspace = existingWorkspace(number: number) ?? workspace(named: text) {
                candidates.append(workspace)
            }
        case .next, .prev, .nextOnOutput, .prevOnOutput:
            if let workspace = turn(selector) { candidates.append(workspace) }
        case .current:
            if let workspace = focusedWorkspace, !workspace.isInternal { candidates.append(workspace) }
        case .backAndForth:
            guard let workspace = backAndForthWorkspace() else {
                throw TreeError("No workspace was previously active.")
            }
            candidates.append(workspace)
        }
        guard var target = candidates.last else { return }

        // i3's `maybe_auto_back_and_forth_workspace`, for names and numbers only.
        if !noAutoBackAndForth, settings.workspaceAutoBackAndForth, target === focusedWorkspace {
            switch selector {
            case .name, .number:
                if let previous = backAndForthWorkspace() {
                    target = previous
                    candidates.append(previous)
                }
            default:
                break
            }
        }

        move(con, toWorkspace: target, fixCoordinates: true, dontWarp: false, ignoreFocus: false)
        for workspace in candidates { dropIfUnused(workspace) }
    }

    // MARK: Renaming

    /// `rename workspace [<old>] to <new>`: with `old` nil the focused workspace. It takes its sorted place on
    /// its output again and moves to the output an assignment for the new name gives it. Focus stays where it
    /// was. i3's `cmd_rename_workspace`.
    func renameWorkspace(from old: String?, to new: String) throws(TreeError) {
        if Self.isInternalWorkspaceName(new) {
            throw TreeError("Cannot rename workspace to \"\(new)\": names starting with __ are i3-internal.")
        }
        let found = old.map { existingWorkspace(named: $0) } ?? focusedWorkspace
        guard let workspace = found, !workspace.isInternal else {
            throw TreeError("Old workspace \"\(old ?? "")\" not found")
        }
        let oldName = workspace.name
        if let taken = existingWorkspace(named: new), taken !== workspace {
            throw TreeError("New workspace \"\(new)\" already exists")
        }
        setName(of: workspace, to: new)

        let previouslyFocused = focused
        let assignmentNumber = (settings.workspaceScope == .output && Self.hasMonitorPrefix(workspace.name)) ? -1 : workspace.num
        if let assigned = assignedOutput(forWorkspace: workspace.name, number: assignmentNumber), assigned !== workspace.parent {
            moveWorkspace(workspace, toOutput: assigned)
        }
        if focused !== previouslyFocused, previouslyFocused.parent != nil, previouslyFocused.kind != .root {
            focus(previouslyFocused.kind == .workspace ? previouslyFocused.descendFocused() : previouslyFocused)
        }
        if previousWorkspaceName == oldName { previousWorkspaceName = new }
    }

    internal func setName(of workspace: Con, to name: String) {
        workspace.name = name
        workspace.num = effectiveWorkspaceNumber(ofName: name)

        // Back to its sorted place among the output's workspaces. What the output shows does not change: the
        // focus order is left alone.
        if let output = workspace.parent {
            output.nodes.removeAll { $0 === workspace }
            if workspace.num == -1 {
                output.nodes.append(workspace)
            } else if let index = output.nodes.firstIndex(where: { $0.num == -1 || $0.num > workspace.num }) {
                output.nodes.insert(workspace, at: index)
            } else {
                output.nodes.append(workspace)
            }
        }
        events.append(.workspace(.rename, current: workspace, old: nil))
    }

    // MARK: Outputs

    /// `move [container] to output ...`: to the workspace that output shows, next to what is focused there.
    /// i3's `cmd_move_con_to_output` and `con_move_to_output`.
    func move(_ con: Con, toOutputs selectors: [OutputSelector]) throws(TreeError) {
        guard let workspace = con.workspace, !workspace.isInternal, let current = workspace.outputCon else { return }
        guard let target = output(selectors, from: current) else { throw TreeError("No output matched") }
        guard let visible = visibleWorkspace(of: target) else { return }
        move(con, toWorkspace: visible, fixCoordinates: true, dontWarp: false, ignoreFocus: false)
    }

    /// `move workspace to output ...`: the workspace `con` is on goes to the output.
    func moveWorkspace(of con: Con, toOutputs selectors: [OutputSelector]) throws(TreeError) {
        guard let workspace = con.workspace, !workspace.isInternal, let current = workspace.outputCon else { return }
        guard let target = output(selectors, from: current) else { throw TreeError("No output matched") }
        moveWorkspace(workspace, toOutput: target)
    }
}
