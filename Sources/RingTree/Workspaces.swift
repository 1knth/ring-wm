import CoreGraphics
import RingModel
import Foundation

// Workspaces, after i3's workspace.c: they come into being when asked for by name and go away when they are
// empty and no longer shown.

public extension Tree {
    /// The number a workspace name starts with, -1 when it does not start with one. i3's `ws_name_to_number`.
    static func workspaceNumber(ofName name: String) -> Int {
        let digits = name.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, let number = Int(digits), number >= 0, number < Int(Int32.max) else { return -1 }
        return number
    }

    internal static func monitorPrefixParts(_ name: String) -> (index: Int, remainder: Substring)? {
        let digits = name.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, let index = Int(digits), index >= 2 else { return nil }
        let afterDigits = name[digits.endIndex...]
        guard afterDigits.first == ":" else { return nil }
        let remainder = afterDigits.dropFirst()
        guard let first = remainder.first, first.isASCII && first.isNumber else { return nil }
        return (index, remainder)
    }

    static func hasMonitorPrefix(_ name: String) -> Bool {
        monitorPrefixParts(name) != nil
    }

    static func monitorPrefixIndex(_ name: String) -> Int? {
        monitorPrefixParts(name)?.index
    }

    func scopedWorkspaceName(number: Int, on output: Con) -> String {
        guard let index = monitorIndex(of: output), index > 1 else { return "\(number)" }
        return "\(index):\(number)"
    }

    internal func scopedWorkspaceName(text: String, on output: Con?) -> String {
        guard let output, let index = monitorIndex(of: output), index > 1,
              !Self.hasMonitorPrefix(text), Self.workspaceNumber(ofName: text) != -1 else {
            return text
        }
        return "\(index):\(text)"
    }

    internal func effectiveWorkspaceNumber(ofName name: String) -> Int {
        if settings.workspaceScope == .output, let parts = Self.monitorPrefixParts(name) {
            return Self.workspaceNumber(ofName: String(parts.remainder))
        }
        return Self.workspaceNumber(ofName: name)
    }

    internal func ownerOutput(forPrefixedName name: String) -> Con? {
        guard let index = Self.monitorPrefixIndex(name) else { return nil }
        let ordered = orderedOutputs
        return index <= ordered.count ? ordered[index - 1] : nil
    }

    /// i3 keeps names starting with two underscores for itself (`strncasecmp(name, "__", 2)`).
    internal static func isInternalWorkspaceName(_ name: String) -> Bool { name.hasPrefix("__") }

    static func isAgentWorkspaceName(_ name: String) -> Bool {
        name == "agent" || name.hasPrefix("agent-")
    }

    func existingWorkspace(named name: String) -> Con? {
        workspaces.first { $0.name == name }
    }

    /// The first workspace with a number, as `workspace number N` finds it.
    func existingWorkspace(number: Int) -> Con? {
        workspaces.first { $0.num == number }
    }

    /// The output a workspace is assigned to by `workspace <name> output ...`: an assignment by its exact name
    /// first, else the first one that names its number. Only outputs that are connected count.
    func assignedOutput(forWorkspace name: String, number: Int) -> Con? {
        var byNumber: Con?
        for assignment in settings.workspaceAssignments {
            let connected = assignment.outputs.lazy.compactMap { self.output(named: $0) }.first
            if assignment.workspace == name {
                if let connected { return connected }
            } else if byNumber == nil, number != -1, !assignment.workspace.isEmpty,
                      assignment.workspace.allSatisfy({ $0.isASCII && $0.isNumber }),
                      Self.workspaceNumber(ofName: assignment.workspace) == number {
                byNumber = connected
            }
        }
        return byNumber
    }

    internal func assignedOutput(forScopedName name: String) -> Con? {
        assignedOutput(forWorkspace: name, number: Self.hasMonitorPrefix(name) ? -1 : Self.workspaceNumber(ofName: name))
    }

    @discardableResult
    func workspace(named name: String, on output: Con? = nil) -> Con? {
        if let existing = existingWorkspace(named: name) { return existing }
        if settings.workspaceScope == .output, let parts = Self.monitorPrefixParts(name),
           ownerOutput(forPrefixedName: name) == nil, assignedOutput(forScopedName: name) == nil {
            return workspace(named: String(parts.remainder))
        }
        guard !Self.isInternalWorkspaceName(name) else { return nil }
        let number = effectiveWorkspaceNumber(ofName: name)
        let prefixed = settings.workspaceScope == .output && Self.hasMonitorPrefix(name)
        let assignmentNumber = prefixed ? -1 : number
        var scopedOutput: Con?
        if settings.workspaceScope == .output, output == nil {
            if prefixed {
                scopedOutput = ownerOutput(forPrefixedName: name)
            } else if number != -1 {
                scopedOutput = orderedOutputs.first
            }
        }
        guard let home = assignedOutput(forWorkspace: name, number: assignmentNumber) ?? output ?? scopedOutput ?? focusedOutput ?? outputs.first,
              !home.isInternal else { return nil }
        let workspace = makeCon(.workspace, layout: .splith)
        workspace.name = name
        workspace.num = number
        workspace.workspaceLayout = settings.workspaceLayout
        attach(workspace, to: home, ignoreFocus: false)
        applyDefaultOrientation(workspace)
        events.append(.workspace(.`init`, current: workspace, old: nil))
        return workspace
    }

    /// A new workspace splits along the longer side of its output unless `default_orientation` says how.
    internal func applyDefaultOrientation(_ workspace: Con) {
        switch settings.defaultOrientation {
        case .horizontal: workspace.layout = .splith
        case .vertical: workspace.layout = .splitv
        case .auto:
            let frame = workspace.parent?.output?.frame ?? .zero
            workspace.layout = frame.height > frame.width ? .splitv : .splith
        }
    }

    /// A workspace that was made for something that then did not happen (a move that was refused) goes away
    /// again if it is empty and not shown.
    func dropIfUnused(_ workspace: Con) {
        guard workspace.kind == .workspace, workspace.parent != nil else { return }
        onRemoveChild(workspace)
    }

    /// Whether a workspace holds nothing.
    func isEmpty(workspace: Con) -> Bool {
        workspace.nodes.isEmpty && workspace.floatingNodes.isEmpty
    }

    /// Shows a workspace on its output and gives it focus. The workspace it replaces on that output goes away
    /// if it is empty, the workspace focus came from is remembered for `back_and_forth`, and sticky floating
    /// windows come along. i3's `workspace_show`.
    func show(workspace: Con) {
        guard workspace.kind == .workspace, !workspace.isInternal, let output = workspace.parent else { return }
        let current = focusedWorkspace
        let old = visibleWorkspace(of: output)
        if workspace === current { return }

        let oldFocus = old.map { $0.descendFocused() }
        if let current, !current.isInternal {
            previousWorkspaceName = current.name
        }
        let next = workspace.descendFocused()
        activate(next)
        events.append(.workspace(.focus, current: workspace, old: current))

        var stickyFocus = oldFocus
        if let old, old !== workspace, isEmpty(workspace: old), !isVisible(workspace: old) {
            events.append(.workspace(.empty, current: old, old: nil))
            close(old)
            if oldFocus === old { stickyFocus = nil }
        }
        pushStickyWindows(oldFocus: stickyFocus)
    }

    /// Moves every sticky floating container to the workspace its output shows. If the container that had
    /// focus on the workspace just left was sticky, it keeps the focus. i3's `output_push_sticky_windows`.
    func pushStickyWindows(oldFocus: Con?) {
        for output in outputs {
            guard let visible = visibleWorkspace(of: output) else { continue }
            for workspace in output.nodes where workspace !== visible {
                for wrapper in workspace.floatingNodes where wrapper.isSticky {
                    let keepsFocus = oldFocus != nil && wrapper === oldFocus?.floatingWrapper
                    move(wrapper, toWorkspace: visible, fixCoordinates: true, dontWarp: true, ignoreFocus: !keepsFocus)
                    if keepsFocus, let focusedWorkspace {
                        activate(wrapper.descendFocused())
                        // Pushing sticky windows does not change which workspace is focused.
                        activate(focusedWorkspace.descendFocused())
                    }
                }
            }
        }
    }

    internal func unusedScopedWorkspaceName(on output: Con) -> String {
        var number = 1
        while true {
            let candidate = scopedWorkspaceName(number: number, on: output)
            let assigned = assignedOutput(forScopedName: candidate)
            if existingWorkspace(named: candidate) == nil, assigned == nil || assigned === output {
                return candidate
            }
            number += 1
        }
    }

    /// Gives an output a workspace when it has none: the first name the config's bindings use that is free and
    /// not assigned elsewhere, else the lowest free number. i3's `create_workspace_on_output`.
    @discardableResult
    func createWorkspace(on output: Con) -> Con {
        var name: String?
        if settings.workspaceScope == .output {
            name = unusedScopedWorkspaceName(on: output)
        } else {
            for candidate in settings.bindingWorkspaceNames {
                guard existingWorkspace(named: candidate) == nil else { continue }
                let number = Self.workspaceNumber(ofName: candidate)
                if let assigned = assignedOutput(forWorkspace: candidate, number: number), assigned !== output { continue }
                if number != -1, existingWorkspace(number: number) != nil { continue }
                name = candidate
                break
            }
            if name == nil {
                var number = 1
                while true {
                    let candidate = String(number)
                    let assigned = assignedOutput(forWorkspace: candidate, number: number)
                    if existingWorkspace(number: number) == nil, assigned == nil || assigned === output {
                        name = candidate
                        break
                    }
                    number += 1
                }
            }
        }
        let workspace = makeCon(.workspace, layout: .splith)
        workspace.name = name ?? "1"
        workspace.num = effectiveWorkspaceNumber(ofName: workspace.name)
        workspace.workspaceLayout = settings.workspaceLayout
        attach(workspace, to: output, ignoreFocus: false)
        applyDefaultOrientation(workspace)
        events.append(.workspace(.`init`, current: workspace, old: nil))
        return workspace
    }
}
