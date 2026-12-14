import RingLang
import RingModel
import Foundation

// Criteria meet the tree: what a container looks like to `[class="..." workspace=...]`, and which of the
// config's rules apply to a window.

enum Candidates {
    static func candidate(_ con: Con) -> MatchCandidate {
        let workspace = con.workspace?.name
        let urgentSince = con.urgent ? (con.urgentSince?.timeIntervalSinceReferenceDate ?? 0) : nil
        guard let window = con.window else {
            return MatchCandidate(conID: con.id, marks: con.marks, workspace: workspace, floating: con.floating,
                                  urgentSince: urgentSince)
        }
        return MatchCandidate(conID: con.id, window: window, marks: con.marks, workspace: workspace,
                              floating: con.floating, urgentSince: urgentSince)
    }

    /// Every container a command with criteria may act on, as i3's list of all containers: windows and the
    /// split containers around them, outputs and workspaces left out.
    static func all(_ tree: Tree) -> [MatchCandidate] {
        tree.allCons.filter { $0.kind == .con || $0.kind == .floatingCon }.map(candidate)
    }

    static func focused(_ tree: Tree) -> MatchCandidate? {
        tree.focused.kind == .root ? nil : candidate(tree.focused)
    }
}

extension Config {
    /// Where an `assign` rule sends a new window: the first rule that matches, as in i3.
    func assignment(for candidate: MatchCandidate, focused: MatchCandidate?) -> Assignment.Target? {
        assignments.first { $0.criteria.matches(candidate, focused: focused) }?.target
    }

    /// The `for_window` commands to run on a new window, in config order.
    func forWindowCommands(for candidate: MatchCandidate, focused: MatchCandidate?) -> [CommandList] {
        forWindow.filter { $0.criteria.matches(candidate, focused: focused) }.map(\.commands)
    }

    /// Whether a `no_focus` rule keeps a new window from taking focus.
    func deniesFocus(to candidate: MatchCandidate, focused: MatchCandidate?) -> Bool {
        noFocus.contains { $0.matches(candidate, focused: focused) }
    }
}
