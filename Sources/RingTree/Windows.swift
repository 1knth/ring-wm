import CoreGraphics
import RingModel
import Foundation

// Windows entering and leaving the tree, after i3's manage.c and `tree_open_con`.
//
// A window leaves the tree in one of two ways. One that is gone (closed) is unmanaged: its container is
// closed, and a `PlacementHint` can remember the place for a window that takes it over. One that will be
// back (minimized, its app hidden) is parked: its container is taken out whole and put back whole, so that
// nothing about it has to be remembered on the side and nothing can be forgotten.

/// A place in the tree: where a window was, so that it or its successor can be put there.
public struct PlacementHint: Codable, Equatable, Sendable {
    public var workspace: String
    /// The container it was a child of. Nil when it floated.
    public var parent: ConID?
    public var index: Int
    public var percent: Double
    /// Its floating container's rect when it floated.
    public var floatingRect: CGRect?
    public var hadFocus: Bool
    /// Whether a scratchpad window was there, hidden or shown: the window that takes the place over is one too.
    public var scratchpadState: ScratchpadState

    public init(workspace: String, parent: ConID?, index: Int, percent: Double, floatingRect: CGRect?, hadFocus: Bool,
                scratchpadState: ScratchpadState = .none) {
        self.workspace = workspace
        self.parent = parent
        self.index = index
        self.percent = percent
        self.floatingRect = floatingRect
        self.hadFocus = hadFocus
        self.scratchpadState = scratchpadState
    }

    private enum CodingKeys: String, CodingKey {
        case workspace, parent, index, percent, floatingRect, hadFocus, scratchpadState
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        workspace = try values.decode(String.self, forKey: .workspace)
        parent = try values.decodeIfPresent(ConID.self, forKey: .parent)
        index = try values.decode(Int.self, forKey: .index)
        percent = try values.decode(Double.self, forKey: .percent)
        floatingRect = try values.decodeIfPresent(CGRect.self, forKey: .floatingRect)
        hadFocus = try values.decode(Bool.self, forKey: .hadFocus)
        // Hints saved by a ring that did not keep this have none.
        scratchpadState = try values.decodeIfPresent(ScratchpadState.self, forKey: .scratchpadState) ?? .none
    }
}

/// The container of a window that is out of the tree for a while, and the place it had. The container is the
/// one that was in the tree, with its id, marks, border, floating and scratchpad state. When it floated, the
/// floating container that holds its rect is kept with it, and is still its parent.
public struct Parked {
    public let con: Con
    /// A container knows its parent without keeping it alive; this does.
    public let floatingContainer: Con?
    public var place: PlacementHint

    public init(con: Con, place: PlacementHint) {
        self.con = con
        self.floatingContainer = con.parent.flatMap { $0.kind == .floatingCon ? $0 : nil }
        self.place = place
    }

    /// What was taken out of the tree: the floating container, or the window's own.
    public var top: Con { floatingContainer ?? con }
}

public extension Tree {
    /// The parent a new window's container gets when nothing says where it goes: the focused container's, or
    /// the tiling spot of the workspace when focus is on a floating window. i3's `tree_open_con`.
    private func openingParent() -> Con? {
        guard focused.kind != .root, focused.kind != .output else { return nil }
        // On an empty workspace the workspace has focus and the window goes straight into it.
        var parent = focused.kind == .workspace ? focused : focused.parent
        if let wrapper = parent, wrapper.kind == .floatingCon, let workspace = wrapper.parent {
            // Focus is on a floating window: the new one opens at the focused spot of the tiling.
            let tiling = workspace.descendTilingFocused()
            parent = tiling.kind == .workspace ? tiling : tiling.parent
        }
        return parent
    }

    /// Attaches a window's container where a new window belongs: in `parent` after its focused child, or
    /// with no parent given, beside the focused container. False when there is nowhere to put it.
    private func open(_ con: Con, in parent: Con?, atEnd: Bool = false) -> Bool {
        guard let parent = parent ?? openingParent() else { return false }
        attach(con, to: parent, ignoreFocus: atEnd)
        con.percent = 0
        if let actual = con.parent { fixPercent(actual) }
        return true
    }

    /// Attaches a window's container on a workspace, at its focused tiling spot.
    private func open(_ con: Con, on workspace: Con, atEnd: Bool = false) -> Bool {
        let spot = workspace.descendTilingFocused()
        return open(con, in: spot.kind == .workspace ? spot : spot.parent, atEnd: atEnd)
    }

    /// Opens a new, empty container where a new window belongs: in `parent` after its focused child, or with
    /// no parent given, beside the focused container. i3's `tree_open_con`.
    func openCon(in parent: Con? = nil, atEnd: Bool = false) -> Con? {
        guard parent != nil || openingParent() != nil else { return nil }
        let con = makeCon(.con, layout: .splith)
        con.borderStyle = settings.defaultBorderStyle
        return open(con, in: parent, atEnd: atEnd) ? con : nil
    }

    /// The workspace a place is on: the scratchpad, or the workspace with its name, made again if it was
    /// closed since.
    private func workspace(of place: PlacementHint) -> Con? {
        place.workspace == Tree.scratchpadWorkspaceName ? scratchpadWorkspace : workspace(named: place.workspace)
    }

    /// The container a tiled window was in, if it is still there to go back into.
    private func tilingParent(of place: PlacementHint) -> Con? {
        guard place.floatingRect == nil, let id = place.parent, let parent = self.con(id: id),
              parent.kind == .workspace || (parent.kind == .con && parent.window == nil),
              parent.workspace?.isInternal == false else { return nil }
        return parent
    }

    /// Puts a container into `parent` at a place and share it had there.
    private func insert(_ con: Con, into parent: Con, at place: PlacementHint) {
        con.parent = parent
        parent.nodes.insert(con, at: min(max(place.index, 0), parent.nodes.count))
        parent.focusOrder.append(con)
        let share = min(max(place.percent, 0.05), 0.95)
        if parent.nodes.count > 1 {
            for sibling in parent.nodes where sibling !== con { sibling.percent *= (1 - share) }
            con.percent = share
        } else {
            con.percent = 1
        }
        fixPercent(parent)
    }

    /// Whether a window's container that just entered the tree takes focus when `wanted`: if it is on the
    /// visible workspace of the focused output and nothing fullscreen covers it, as in i3. Behind something
    /// fullscreen it is next in line instead.
    private func focusesOnArrival(_ con: Con, wanted: Bool) -> Bool {
        let home = con.workspace
        if home.flatMap({ fullscreenCovering($0) }) == nil {
            if let home, isVisible(workspace: home), home.outputCon === focusedOutput || focused.kind == .root { return wanted }
        } else if let parent = con.parent, let first = parent.focusOrder.first, first !== con {
            // Behind the fullscreen container in the focus order, so it has focus once fullscreen ends.
            parent.focusOrder.removeAll { $0 === con }
            parent.focusOrder.insert(con, at: min(1, parent.focusOrder.count))
        }
        return false
    }

    /// Puts a new window into the tree. Without other instructions it opens beside the focused container;
    /// `workspace` sends it to a workspace (an `assign` rule), there after the last window with `atEnd`;
    /// `hint` puts it in a place another window had. A window that floats by its nature gets a floating
    /// container sized from `geometry`, the frame the window has. With `focus` it takes focus, if it is on the
    /// visible workspace of the focused output and nothing fullscreen covers it, as in i3. Nil when there is
    /// no output to put it on.
    func manage(_ window: WindowInfo, geometry: CGRect, floating: Bool, workspace: Con? = nil, hint: PlacementHint? = nil,
                atEnd: Bool = false, focus: Bool) -> Con? {
        guard !outputs.isEmpty else { return nil }
        // The container goes in empty and gets its window once it has its place, as in `openCon`: a
        // workspace wraps what is attached to it with a window by its `workspace_layout`.
        let con = makeCon(.con, layout: .splith)
        con.borderStyle = settings.defaultBorderStyle
        var placed = false
        var restoredFloating = false

        if let hint {
            // The workspace is looked up, and made again if it is gone, only where the window goes onto it:
            // one made and then not used would be left behind empty.
            if let rect = hint.floatingRect {
                // In the place of a floating window: floating, at its rect, and a scratchpad window if it was.
                if let home = self.workspace(of: hint) {
                    placed = open(con, on: home)
                    if !placed { dropIfUnused(home) }
                }
                if placed {
                    con.window = window
                    con.geometry = geometry
                    floatingEnable(con, automatic: floating)
                    if let wrapper = con.floatingWrapper {
                        wrapper.rect = rect
                        con.scratchpadState = hint.scratchpadState
                    }
                    restoredFloating = true
                }
            } else if let parent = tilingParent(of: hint) {
                insert(con, into: parent, at: hint)
                placed = true
            } else if let home = self.workspace(of: hint), !home.isInternal {
                placed = open(con, on: home)
                if !placed { dropIfUnused(home) }
            }
        } else if let workspace {
            // `atEnd` is for taking in windows that were already open, in the order they are on screen: each
            // one after the last, instead of after the focused one.
            placed = open(con, on: workspace, atEnd: atEnd)
        }
        if !placed {
            if focused.kind == .root || focused.kind == .output, let first = outputs.first.flatMap({ visibleWorkspace(of: $0) }) {
                placed = open(con, in: first)
            } else {
                placed = open(con, in: nil)
            }
        }
        guard placed else { return nil }
        con.window = window
        con.geometry = geometry
        con.name = window.title

        let setFocus = focusesOnArrival(con, wanted: focus)
        if floating, !restoredFloating {
            floatingEnable(con, automatic: true)
        }
        events.append(.window(.new, container: con))
        if setFocus {
            activate(con)
        }
        return con
    }

    /// Where a window is in the tree.
    func placementHint(for con: Con) -> PlacementHint {
        let hadFocus = focused === con
        let workspace = con.workspace?.name ?? ""
        if let wrapper = con.floatingWrapper {
            return PlacementHint(workspace: workspace, parent: nil, index: 0, percent: 0, floatingRect: wrapper.rect, hadFocus: hadFocus,
                                 scratchpadState: con.scratchpadState)
        }
        let index = con.parent?.nodes.firstIndex { $0 === con } ?? 0
        return PlacementHint(workspace: workspace, parent: con.parent?.id, index: index, percent: con.percent,
                             floatingRect: nil, hadFocus: hadFocus)
    }

    /// Takes a window that is gone out of the tree. Focus moves to the next container in the focus order of
    /// its parent, so it stays on the same workspace; a container left empty is closed, and so is a workspace
    /// that is empty and not shown.
    func unmanage(_ con: Con) {
        guard con.parent != nil else { return }
        close(con)
    }

    // MARK: Out for a while

    /// Takes the container of a window that will be back out of the tree, whole: a floating one with its
    /// floating container. To everything else it is the window closing: the same event, focus moves on the
    /// same way, and what it leaves empty is closed. `place` is where it counts as having been, when that
    /// was noted before something else changed the tree. Fullscreen and urgency do not outlast the absence.
    /// Nil when `con` is not a window's container in the tree.
    func park(_ con: Con, place: PlacementHint? = nil) -> Parked? {
        guard con.window != nil, let holder = con.parent else { return nil }
        let place = place ?? placementHint(for: con)
        let top = holder.kind == .floatingCon ? holder : con
        guard let parent = top.parent else { return nil }
        if con.urgent {
            con.urgent = false
            con.urgentSince = nil
            updateParentsUrgency(con)
        }
        con.fullscreenMode = .none
        events.append(.window(.close, container: con))
        let hadFocus = focused === con || focused === top
        let next = hadFocus ? nextFocused(con) : nil
        // From here on only `kept` holds the floating container.
        let kept = Parked(con: con, place: place)

        detach(top)
        if top.kind != .floatingCon { fixPercent(parent) }
        if let next, next !== con, next !== top {
            activate(next)
        } else if hadFocus {
            activate(parent)
        }
        top.parent = nil
        onRemoveChild(parent)
        return kept
    }

    /// Puts a parked container back: a floating one on its workspace with the rect it had, a tiled one into
    /// the container it was in at its old place and share, else on its workspace, else beside the focused
    /// container. `window` is the window as it is now. With `focus` it takes focus under the conditions of
    /// `manage`. Nil when there is no output to put it on, or the container is in a tree already.
    func unpark(_ parked: Parked, window: WindowInfo, geometry: CGRect, focus: Bool) -> Con? {
        let con = parked.con, place = parked.place, top = parked.top
        guard !outputs.isEmpty, top.parent == nil, top === con || con.parent === top else { return nil }
        // A mark is on one container: one that was given away meanwhile stays where it went.
        let taken = Set(allCons.flatMap(\.marks))
        con.marks.removeAll(where: taken.contains)
        // It goes in the way a new window's container does: empty, and filled once it has its place.
        con.window = nil
        defer {
            con.window = window
            con.geometry = geometry
            con.name = window.title
        }

        // The workspace is looked up, and made again if it is gone, only where the container goes onto it.
        if top.kind == .floatingCon {
            guard let workspace = workspace(of: place) ?? outputs.first.flatMap({ visibleWorkspace(of: $0) }) else { return nil }
            attach(top, to: workspace)
            keepOnDisplay(top)
        } else if let parent = tilingParent(of: place) {
            insert(con, into: parent, at: place)
        } else {
            var placed = false
            if let home = workspace(of: place), !home.isInternal {
                placed = open(con, on: home)
                if !placed { dropIfUnused(home) }
            }
            if !placed, focused.kind == .root || focused.kind == .output, let first = outputs.first.flatMap({ visibleWorkspace(of: $0) }) {
                placed = open(con, in: first)
            } else if !placed {
                placed = open(con, in: nil)
            }
            guard placed else { return nil }
        }
        con.window = window

        let setFocus = focusesOnArrival(con, wanted: focus)
        events.append(.window(.new, container: con))
        if setFocus {
            activate(con)
        }
        return con
    }
}
