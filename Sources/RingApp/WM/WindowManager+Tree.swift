import CoreGraphics
import RingModel
import RingTree
import Foundation

// The window manager's calls into the tree, in one place.

extension WindowManager {
    func treeAddOutput(_ info: OutputInfo) {
        tree.addOutput(info)
    }

    func treeRemoveOutput(_ con: Con) {
        tree.removeOutput(con)
    }

    func treeUpdateOutput(_ con: Con, _ info: OutputInfo) {
        tree.updateOutput(con, info)
    }

    /// Puts a window into the tree: where it was (`hint`), on a workspace or output a rule or the import names,
    /// or beside the focused container.
    func treeManage(_ info: WindowInfo, geometry: CGRect, floating: Bool, workspace: String?, output: String?,
                    hint: PlacementHint?, atEnd: Bool = false, focus: Bool) -> Con? {
        var target: Con?
        if hint == nil {
            let home = output.flatMap { tree.output(named: $0) }
            if let workspace {
                target = tree.workspace(named: workspace, on: home)
            } else if let home {
                target = tree.visibleWorkspace(of: home)
            }
        }
        return tree.manage(info, geometry: geometry, floating: floating, workspace: target, hint: hint, atEnd: atEnd, focus: focus)
    }

    func treeHint(for con: Con) -> PlacementHint {
        tree.placementHint(for: con)
    }

    func treeUnmanage(_ con: Con) {
        tree.unmanage(con)
    }

    /// Takes the container of a window that will be back out of the tree, whole.
    func treePark(_ con: Con, place: PlacementHint?) -> Parked? {
        tree.park(con, place: place)
    }

    func treeUnpark(_ kept: Parked, _ info: WindowInfo, geometry: CGRect, focus: Bool) -> Con? {
        tree.unpark(kept, window: info, geometry: geometry, focus: focus)
    }

    /// Focuses a container wherever it is, showing its workspace if need be.
    func treeActivate(_ con: Con) {
        tree.focus(con)
    }

    func treeShowWorkspace(_ name: String, on output: Con) {
        guard let workspace = tree.workspace(named: name, on: output) else { return }
        if workspace.parent === output {
            tree.show(workspace: workspace)
        } else {
            // An assignment put it elsewhere; this output keeps what it shows.
            tree.dropIfUnused(workspace)
        }
    }

    func treeSetUrgent(_ con: Con, _ urgent: Bool) {
        tree.setUrgency(con, urgent)
    }

    func treeFloatingMoved(_ wrapper: Con, to rect: CGRect) {
        tree.setFloatingRect(wrapper, rect)
    }

    func treeResizeTiled(_ con: Con, toWindowFrame frame: CGRect) {
        tree.resizeTiled(con, toFrame: frame)
    }

    func treeDrop(_ con: Con, onto target: Con, side: Direction?) {
        tree.drop(con, onto: target, side: side)
    }
}
