import CoreGraphics
import RingLang
import RingModel
import RingTree
import Foundation

// The commands that change the tree. Each one is a call into RingTree for every container it acts on; what the
// tree refuses comes back as the command's error.

extension Engine {
    func executeOnTree(_ command: Command, targets: [Con]?) -> CommandOutcome {
        do {
            try perform(command, targets: targets)
            return .ok
        } catch {
            return .failed(error.message)
        }
    }

    /// Runs `body` on every container the command acts on. With criteria that matched nothing there is
    /// nothing to do; without criteria and without a focused container the command fails, as in i3.
    private func each(_ targets: [Con]?, _ body: (Con) throws(TreeError) -> Void) throws(TreeError) {
        let cons = resolved(targets)
        if cons.isEmpty, targets == nil { throw TreeError("No container is focused") }
        for con in cons where con.parent != nil || con.kind == .root { try body(con) }
    }

    private func perform(_ command: Command, targets: [Con]?) throws(TreeError) {
        let tree = tree
        switch command {
        // MARK: Layout
        case .split(let mode):
            try each(targets) { con throws(TreeError) in
                switch mode {
                case .horizontal: tree.split(con, .horizontal)
                case .vertical: tree.split(con, .vertical)
                case .toggle: tree.splitToggle(con)
                }
            }
        case .layout(let name):
            let mode: LayoutMode
            switch name {
            case .default: mode = .default
            case .stacked: mode = .stacked
            case .tabbed: mode = .tabbed
            case .accordion: mode = .accordion
            case .splitv: mode = .splitv
            case .splith: mode = .splith
            }
            try each(targets) { con throws(TreeError) in tree.setLayout(con, mode) }
        case .layoutToggle(let toggle):
            let mapped: RingTree.LayoutToggle
            switch toggle {
            // i3's plain `layout toggle`: stacking, tabbed, back to the split it was.
            case .default: mapped = .cycle([.split, .stacked, .tabbed])
            case .all: mapped = .all
            case .split: mapped = .split
            case .cycle(let items):
                mapped = .cycle(items.map { item in
                    switch item {
                    case .split: return .split
                    case .stacked: return .stacked
                    case .tabbed: return .tabbed
                    case .accordion: return .accordion
                    case .splitv: return .splitv
                    case .splith: return .splith
                    }
                })
            }
            try each(targets) { con throws(TreeError) in tree.toggleLayout(con, mapped) }

        // MARK: Focus
        case .focus(let target):
            try focus(target, targets: targets)

        // MARK: Moving
        case .moveDirection(let direction, let amount):
            try each(targets) { con throws(TreeError) in
                var pixels = amount?.value ?? 10
                if let amount, amount.unit == .ppt, let frame = con.outputCon?.output?.frame {
                    let side = direction.orientation == .horizontal ? frame.width : frame.height
                    pixels = Int((side * CGFloat(amount.value) / 100).rounded())
                }
                try tree.move(con, direction, pixels: pixels)
            }
        case .moveToWorkspace(let target, let noAutoBackAndForth):
            let selector = selector(target)
            try each(targets) { con throws(TreeError) in try tree.move(con, to: selector, noAutoBackAndForth: noAutoBackAndForth) }
        case .moveToOutput(let outputs):
            let selectors = outputs.map(selector)
            try each(targets) { con throws(TreeError) in try tree.move(con, toOutputs: selectors) }
        case .moveWorkspaceToOutput(let outputs):
            let selectors = outputs.map(selector)
            try each(targets) { con throws(TreeError) in try tree.moveWorkspace(of: con, toOutputs: selectors) }
        case .moveToMark(let mark):
            try each(targets) { con throws(TreeError) in try tree.move(con, toMark: mark) }
        case .moveToScratchpad:
            try each(targets) { con throws(TreeError) in try tree.moveToScratchpad(con) }
        case .movePosition(let position):
            let move: FloatingMove
            switch position {
            case .center(let absolute): move = .center(absolute: absolute)
            case .mouse: move = .point(wm.server.cursor)
            case .coordinates(let x, let y, let absolute):
                move = .position(x: x.value, xIsPPT: x.unit == .ppt, y: y.value, yIsPPT: y.unit == .ppt, absolute: absolute)
            }
            try each(targets) { con throws(TreeError) in try tree.moveFloating(con, move) }
        case .join(let direction):
            try each(targets) { con throws(TreeError) in try tree.join(con, direction) }
        case .swap(let target):
            let other: Con?
            switch target {
            case .windowID(let id): other = tree.con(window: id)
            case .conID(let id): other = tree.con(id: id)
            case .mark(let mark): other = tree.con(mark: mark)
            }
            guard let other else { throw TreeError("Could not find container to swap with") }
            try each(targets) { con throws(TreeError) in try tree.swap(con, with: other) }

        // MARK: Workspaces
        case .workspace(let target, let noAutoBackAndForth):
            try tree.show(selector(target), noAutoBackAndForth: noAutoBackAndForth)
        case .renameWorkspace(let old, let new):
            try tree.renameWorkspace(from: old, to: new)
        case .scratchpadShow:
            if let targets {
                for con in targets { try tree.scratchpadShow(con) }
            } else {
                try tree.scratchpadShow(nil)
            }

        // MARK: Size and state
        case .resize(let mode, let direction, let amount):
            // Without an amount i3 takes 10 px or 10 ppt; with pixels only, pixels only.
            let px = amount?.px ?? 10
            let ppt = amount.map { $0.ppt ?? 0 } ?? 10
            let mapped: RingTree.ResizeDirection
            switch direction {
            case .width: mapped = .width
            case .height: mapped = .height
            case .left: mapped = .left
            case .right: mapped = .right
            case .up: mapped = .up
            case .down: mapped = .down
            }
            try each(targets) { con throws(TreeError) in try tree.resize(con, grow: mode == .grow, mapped, px: px, ppt: ppt) }
        case .resizeSet(let width, let height):
            try each(targets) { con throws(TreeError) in
                try tree.resizeSet(con, width: width.map { ($0.value, $0.unit == .ppt) }, height: height.map { ($0.value, $0.unit == .ppt) })
            }
        case .floating(let toggle):
            try each(targets) { con throws(TreeError) in
                let floats = con.isFloating || con.kind == .floatingCon
                switch toggle {
                case .enable: tree.floatingEnable(con, automatic: false)
                case .disable: tree.floatingDisable(con.kind == .floatingCon ? (con.nodes.first ?? con) : con)
                case .toggle:
                    if floats {
                        tree.floatingDisable(con.kind == .floatingCon ? (con.nodes.first ?? con) : con)
                    } else {
                        tree.floatingEnable(con, automatic: false)
                    }
                }
            }
        case .fullscreen(let toggle, let global):
            let mode: FullscreenMode = global ? .global : .output
            try each(targets) { con throws(TreeError) in
                switch toggle {
                case .enable: tree.enableFullscreen(con, mode: mode)
                case .disable: tree.disableFullscreen(con)
                case .toggle: tree.toggleFullscreen(con, mode: mode)
                }
            }
        case .sticky(let toggle):
            let mode: ToggleMode = toggle == .enable ? .enable : toggle == .disable ? .disable : .toggle
            try each(targets) { con throws(TreeError) in tree.setSticky(con, mode) }
        case .border(let change, let width):
            let mapped: RingTree.BorderChange
            switch change {
            case .normal: mapped = .normal
            case .pixel: mapped = .pixel
            case .none: mapped = .none
            case .toggle: mapped = .toggle
            }
            try each(targets) { con throws(TreeError) in tree.setBorder(con, mapped, width: width) }
        case .titleFormat(let format):
            try each(targets) { con throws(TreeError) in tree.setTitleFormat(con, format) }

        // MARK: Marks
        case .mark(let name, let mode, let toggle):
            let cons = resolved(targets)
            // A mark names one container.
            guard cons.count == 1, let con = cons.first else {
                throw TreeError(cons.isEmpty ? "No container to mark" : "A mark must not be put onto more than one window")
            }
            tree.mark(con, name, mode: mode == .add ? .add : .replace, toggle: toggle)
        case .unmark(let name):
            if let targets {
                for con in targets { tree.unmark(con, name) }
            } else {
                tree.unmark(nil, name)
            }

        // MARK: Gaps
        case .gaps(let type, let scope, let mode, let pixels):
            let edge: GapsEdge
            switch type {
            case .inner: edge = .inner
            case .outer: edge = .outer
            case .horizontal: edge = .horizontal
            case .vertical: edge = .vertical
            case .top: edge = .top
            case .right: edge = .right
            case .bottom: edge = .bottom
            case .left: edge = .left
            }
            let change: GapsChange
            switch mode {
            case .set: change = .set
            case .plus: change = .plus
            case .minus: change = .minus
            case .toggle: change = .toggle
            }
            tree.changeGaps(edge, all: scope == .all, change, pixels)

        default:
            throw TreeError("\(command) is not a tree command")
        }
    }

    private func focus(_ target: FocusTarget, targets: [Con]?) throws(TreeError) {
        let tree = tree
        switch target {
        case .direction(let direction):
            try each(targets) { con throws(TreeError) in tree.focusDirection(direction, from: con) }
        case .next:
            try each(targets) { con throws(TreeError) in tree.focusNext(forward: true, from: con) }
        case .prev:
            try each(targets) { con throws(TreeError) in tree.focusNext(forward: false, from: con) }
        case .nextSibling:
            try each(targets) { con throws(TreeError) in tree.focusSibling(forward: true, from: con) }
        case .prevSibling:
            try each(targets) { con throws(TreeError) in tree.focusSibling(forward: false, from: con) }
        case .parent:
            if !tree.focusParent() { throw TreeError("Failed to focus parent") }
        case .child:
            if !tree.focusChild() { throw TreeError("Failed to focus child") }
        case .floating:
            try tree.focusMode(.floating)
        case .tiling:
            try tree.focusMode(.tiling)
        case .modeToggle:
            try tree.focusMode(.toggle)
        case .output(let outputs):
            guard let current = tree.focusedOutput ?? tree.outputs.first,
                  let output = tree.output(outputs.map(selector), from: current) else {
                throw TreeError("No output matched")
            }
            tree.focusOutput(output)
        case .matched:
            // `[criteria] focus`. Without criteria i3 has nothing to go by.
            guard let targets else {
                throw TreeError("You have to specify which window/container should be focused")
            }
            for con in targets {
                if con.workspace?.isInternal == true {
                    // A scratchpad window is shown rather than focused where it hides. One is enough.
                    try tree.scratchpadShow(con)
                    break
                }
                tree.focus(con)
            }
        }
    }

    // MARK: Translating names

    private func selector(_ target: WorkspaceTarget) -> WorkspaceSelector {
        switch target {
        case .name(let name): return .name(name)
        case .number(let text): return .number(text)
        case .next: return .next
        case .prev: return .prev
        case .nextOnOutput: return .nextOnOutput
        case .prevOnOutput: return .prevOnOutput
        case .current: return .current
        case .backAndForth: return .backAndForth
        }
    }

    private func selector(_ target: OutputTarget) -> OutputSelector {
        switch target {
        case .direction(let direction): return .direction(direction)
        case .current: return .current
        case .next: return .next
        case .prev: return .prev
        case .primary: return .primary
        case .nonprimary: return .nonprimary
        case .name(let name): return .name(name)
        }
    }
}
