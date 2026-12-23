import CoreGraphics
import RingLang
import RingModel
import RingPolicy
import RingRender
import RingTrace
import RingTree
import Foundation

// The commit: make the screen match the tree. One layout pass, then Spaces, frames, focus, borders and title
// bars, and the events the changes produced. Also what comes back from the screen: frames that changed without
// ring, and the mouse.

extension WindowManager {
    func commit() {
        commitScheduled = false
        // While Mission Control is up, windows are not where they seem to be; the commit runs when it closes.
        guard isRunning, !isMissionControlActive else { return }
        Trace.mark("queue")
        let result = render(tree)
        lastRender = result
        Trace.mark("render")
        noteKeyWindowHidden(result)
        place(result)
        Trace.mark("place")
        applyFocus(result)
        Trace.mark("focus")
        draw(result)
        Trace.mark("draw")
        // Last, because it is what WindowServer takes longest over and nothing on screen waits for it.
        claimCurrentSpaces()
        // i3 announces a change of focused window when it pushes the change to the screen; so here.
        let focusedCon = result.focusedWindow.flatMap { result.placement(of: $0)?.con }
        if focusedCon != announcedFocus {
            announcedFocus = focusedCon
            if let con = focusedCon.flatMap({ tree.con(id: $0) }) { tree.events.append(.window(.focus, container: con)) }
        }
        let events = tree.events
        tree.events.removeAll()
        if !events.isEmpty { onTreeEvents?(events) }
        Trace.mark("events")
        onCommit?()
        Trace.end()
    }

    // MARK: Spaces and frames

    private func place(_ result: RenderResult) {
        var screens: [String: CGRect] = [:]
        for output in result.outputs { screens[output.uuid] = output.frame }
        let focusedOutput = tree.focusedOutput?.id
        let front = result.outputs.first { $0.con == focusedOutput } ?? result.outputs.first
        // Windows that belong to no display (the scratchpad) are kept with the focused one's.
        let fallbackKey = front.flatMap { spaceKeys[$0.uuid] }

        // The workspaces on screen, the focused output's first.
        let ordered = (front.map { [$0] } ?? []) + result.outputs.filter { $0.con != front?.con }
        let visible = ordered.compactMap(\.workspace)
        if usesSpaces { assignSpaces(result) }
        let directions = usesSpaces ? stages.directions(visible: visible, displays: displaySpaces, currentOnHome: roundsCorners) : StageDirections()
        settleFocusedWindow(result, directions: directions)

        var targets: [WindowTarget] = []
        var spaces: [UInt32: UInt64] = [:]
        var wanted: [UInt32: UInt64] = [:]
        for placement in result.windows {
            guard let record = records[placement.window], record.stage == .managed,
                  placement.frame.width >= 1, placement.frame.height >= 1 else { continue }
            var space: UInt64?
            if usesSpaces, let key = placement.outputUUID.flatMap({ spaceKeys[$0] }) ?? fallbackKey {
                space = stages.space(workspace: placement.workspace, display: key,
                                     shownInWorkspace: placement.isShownInWorkspace,
                                     workspaceVisible: placement.workspace.map(visible.contains) ?? false)
                // The focused window is on the Dock's Space; see `settleFocusedWindow`.
                if placement.window == homed, placement.isVisible, let home = stages.home[key] { space = home }
                if record.facts.isChangingFullscreen {
                    let isOnStage = placement.isVisible && stages.owns(record.facts.spaceID)
                    space = isOnStage ? stages.home[key] : record.facts.spaceID
                }
            }
            targets.append(WindowTarget(id: placement.window, frame: placement.frame, visible: placement.isVisible,
                                        space: space, screen: placement.outputUUID.flatMap { screens[$0] } ?? front?.frame))
            spaces[placement.window] = record.facts.spaceID
            wanted[placement.window] = space
        }
        wantedSpaces = wanted
        directAgents()
        let plan = Placement.plan(targets: targets, spaces: spaces, screens: Array(screens.values))

        // Spaces first: a window that goes off screen leaves at once, and one that comes on screen already has
        // its frame, because hidden workspaces are laid out too. Windows before stages: the focused window of a
        // workspace that is being left is on the Dock's Space, and has to be gone from it before the next
        // workspace slides in under it.
        var moved = false
        for space in plan.moves.keys.sorted() {
            guard let windows = plan.moves[space], server.move(windows, toSpace: space) else { continue }
            Log.debug("Space \(space) gets windows \(windows)")
            for id in windows {
                records[id]?.facts.spaceID = space
                movedToVerify[id] = space
            }
            moved = true
        }
        if moved {
            verification?.cancel()
            verification = scheduler.after(0.05) { [weak self] in self?.verifyMovedWindows() }
        }
        if usesSpaces { directStages(directions) }
        updateSpaceShapes(result)
        Trace.mark("stages")
        for target in targets {
            guard let record = records[target.id], !record.isDragged, !record.facts.isChangingFullscreen,
                  modifierDrag?.window != target.id, let frame = plan.frames[target.id] else { continue }
            if ledger.want(target.id, frame) {
                Log.debug("window \(target.id) (\(record.appName)) to \(frame)")
                write(frame, to: record)
            }
        }
    }

    func write(_ frame: CGRect, to record: WindowRecord) {
        let id = record.id
        apps.setFrame(id, pid: record.pid, to: frame, current: record.facts.frame) { [weak self] actual in
            guard let self else { return }
            if let actual {
                self.ledger.wrote(id, requested: frame, actual: actual)
                self.records[id]?.facts.frame = actual
                if actual != frame {
                    Log.debug("window \(id): asked for \(frame), its app made it \(actual)")
                    // Its border and title bar go around what it is, not what was asked.
                    self.scheduleCommit()
                } else if self.roundsCorners {
                    self.updateSpaceShapes()
                }
            } else {
                self.ledger.failed(id, requested: frame)
                Log.debug("window \(id): frame \(frame) could not be written")
            }
        }
    }

    // MARK: Borders and title bars

    private func verifyMovedWindows() {
        verification = nil
        guard isRunning, !movedToVerify.isEmpty else { return }
        let pending = movedToVerify
        movedToVerify.removeAll()
        for (id, expected) in pending {
            guard let record = records[id], record.stage == .managed else { continue }
            guard let actual = server.facts(id), actual.spaceID == expected else {
                scheduleSync()
                return
            }
        }
    }

    var roundsCorners: Bool {
        tree.settings.cornerRadius > 0 && usesStages && server.capabilities.spaceShape
    }

    func windowCornerRadius(_ window: UInt32) -> CGFloat {
        guard let record = records[window] else { return 0 }
        if let radius = record.cornerRadius { return radius }
        let radius = record.facts.cornerRadius ?? server.cornerRadius(window)
        record.cornerRadius = radius
        return radius
    }

    func clearSpaceShapes() {
        guard !appliedSpaceShapes.isEmpty else { return }
        for space in appliedSpaceShapes.keys.sorted() {
            server.setSpaceShape(space, shape: nil)
        }
        appliedSpaceShapes.removeAll()
    }

    func updateSpaceShapes(_ renderResult: RenderResult? = nil) {
        let result = renderResult ?? lastRender
        guard roundsCorners, !isMissionControlActive, let result else {
            clearSpaceShapes()
            return
        }
        let targetRadius = CGFloat(tree.settings.cornerRadius)
        let unclippedSpaces = Set(stages.home.values).union(displaySpaces.map(\.shown))
        var borderWidths: [UInt32: RingRender.EdgeWidths] = [:]
        for border in result.borders { borderWidths[border.window] = border.widths }
        for border in result.stagedBorders where borderWidths[border.window] == nil {
            borderWidths[border.window] = border.widths
        }

        var clipsBySpace: [UInt64: [SpaceClip]] = [:]
        var windowsBySpace: [UInt64: [SpaceWindowRect]] = [:]
        var seenWindows: Set<UInt32> = []

        for placement in result.windows {
            guard placement.isShownInWorkspace, let record = records[placement.window],
                  record.stage == .managed else { continue }
            let space = wantedSpaces[placement.window] ?? record.facts.spaceID
            guard space != 0, !unclippedSpaces.contains(space) else { continue }
            let actual = ledger.settled(placement.window) ?? record.facts.frame
            let frame = actual.width >= 1 && actual.height >= 1 ? actual : placement.frame
            guard frame.width >= 1 && frame.height >= 1 else { continue }
            seenWindows.insert(placement.window)
            windowsBySpace[space, default: []].append(SpaceWindowRect(window: placement.window, frame: frame))

            guard !placement.isFullscreen, !record.isDragged, modifierDrag?.window != placement.window else { continue }
            guard targetRadius > windowCornerRadius(placement.window) else { continue }
            let widths = borderWidths[placement.window] ?? RingRender.EdgeWidths(top: 0, right: 0, bottom: 0, left: 0)
            let hasTop = widths.top > 0
            let hasRight = widths.right > 0
            let hasBottom = widths.bottom > 0
            let hasLeft = widths.left > 0
            let topLeft: CGFloat = hasTop == hasLeft ? targetRadius : 0
            let topRight: CGFloat = hasTop == hasRight ? targetRadius : 0
            let bottomRight: CGFloat = hasBottom == hasRight ? targetRadius : 0
            let bottomLeft: CGFloat = hasBottom == hasLeft ? targetRadius : 0
            guard topLeft > 0 || topRight > 0 || bottomRight > 0 || bottomLeft > 0 else { continue }

            clipsBySpace[space, default: []].append(SpaceClip(
                window: placement.window, frame: frame,
                topLeft: topLeft, topRight: topRight, bottomRight: bottomRight, bottomLeft: bottomLeft,
                borderTop: CGFloat(widths.top), borderRight: CGFloat(widths.right),
                borderBottom: CGFloat(widths.bottom), borderLeft: CGFloat(widths.left)
            ))
        }

        for record in records.values where !seenWindows.contains(record.id) && record.stage != .managed {
            guard record.facts.isVisible, record.facts.spaceID != 0,
                  record.facts.frame.width >= 1 && record.facts.frame.height >= 1 else { continue }
            windowsBySpace[record.facts.spaceID, default: []].append(
                SpaceWindowRect(window: record.id, frame: record.facts.frame)
            )
        }

        var wanted: [UInt64: SpaceShapeSpec] = [:]
        for (space, clips) in clipsBySpace where !clips.isEmpty {
            let sortedClips = clips.sorted { $0.window < $1.window }
            let sortedWindows = (windowsBySpace[space] ?? []).sorted { $0.window < $1.window }
            wanted[space] = SpaceShapeSpec(clips: sortedClips, windows: sortedWindows)
        }

        for space in appliedSpaceShapes.keys.sorted() where wanted[space] == nil {
            server.setSpaceShape(space, shape: nil)
            appliedSpaceShapes.removeValue(forKey: space)
        }
        for space in wanted.keys.sorted() {
            guard let spec = wanted[space], appliedSpaceShapes[space] != spec else { continue }
            server.setSpaceShape(space, shape: spec)
            appliedSpaceShapes[space] = spec
        }
    }

    private func draw(_ result: RenderResult) {
        let clipCorners = roundsCorners
        let drawsStagedBorders = usesStages && !clipCorners
        let hasAnyDecorations = !result.borders.isEmpty || !result.titleBars.isEmpty
            || (drawsStagedBorders && !result.stagedBorders.isEmpty)
            || (usesStages && !result.stagedTitleBars.isEmpty)
        overlays.pinsToSpaces = usesStages
        var borders: [BorderDrawing] = []
        var titleBars: [TitleBarDrawing] = []
        if hasAnyDecorations {
            let radius: (UInt32) -> CGFloat = { [weak self] window in
                self?.windowCornerRadius(window) ?? 0
            }
            borders = Drawings.borders(result, theme: theme, radius: radius)
            titleBars = Drawings.titleBars(result, theme: theme)
            if (drawsStagedBorders && !result.stagedBorders.isEmpty) || (usesStages && !result.stagedTitleBars.isEmpty) {
                var staged: [UInt32: Bool] = [:]
                staged.reserveCapacity(result.windows.count)
                for placement in result.windows {
                    staged[placement.window] = placement.workspace.map { stages.stage[$0] != nil } ?? false
                }
                if drawsStagedBorders, !result.stagedBorders.isEmpty {
                    borders += Drawings.stagedBorders(result, theme: theme, radius: radius).filter { staged[$0.window] == true }
                }
                if usesStages, !result.stagedTitleBars.isEmpty {
                    titleBars += Drawings.stagedTitleBars(result, theme: theme).filter { bar in bar.above.map { staged[$0] == true } ?? false }
                }
            }
            let rounded = clipCorners ? CGFloat(tree.settings.cornerRadius) : 0
            for index in borders.indices {
                borders[index].roundedRadius = modifierDrag?.window == borders[index].window ? 0 : rounded
                if let actual = ledger.settled(borders[index].window) { borders[index].frame = actual }
            }
            borders.removeAll { border in
                guard let record = records[border.window] else { return false }
                return record.isDragged || record.facts.isChangingFullscreen
            }
            for index in titleBars.indices where titleBars[index].isOnScreen {
                guard let window = titleBars[index].window, let placement = result.placement(of: window), placement.isVisible,
                      let actual = actualFrame(of: window) else { continue }
                titleBars[index] = titleBars[index].fitted(to: actual, from: placement.frame)
            }
        }
        var restack = false
        for stacking in result.workspaceStacking where drawnStacking[stacking.workspace] != stacking.windows {
            drawnStacking[stacking.workspace] = stacking.windows
            restack = true
        }
        if drawnStacking.count > result.workspaceStacking.count + 32 {
            drawnStacking = drawnStacking.filter { tree.con(id: $0.key) != nil }
        }
        overlays.show(borders: borders, titleBars: titleBars, font: theme.font, fontSize: theme.fontSize, restack: restack)
        if usesStages { placeOverlays() }
    }

    /// Where a window is when that may not be where the layout has it: where the user has dragged it so far,
    /// or what its app made of the frame it was asked to take.
    private func actualFrame(of window: UInt32) -> CGRect? {
        if modifierDrag?.window == window { return ledger.requested(window) }
        if let record = records[window], record.isDragged { return record.facts.frame }
        return ledger.settled(window)
    }

    /// Takes a window's border and its own title bar along to where the window is while it is dragged or
    /// resized, without waiting for a commit.
    private func decorationsFollow(_ window: UInt32, to frame: CGRect) {
        overlays.follow(window, to: frame)
        guard let result = lastRender, let placement = result.placement(of: window), placement.isVisible,
              let bar = Drawings.titleBars(result, theme: theme).first(where: { $0.window == window }) else { return }
        overlays.follow(bar.fitted(to: frame, from: placement.frame))
    }

    /// How long after a border or title bar window came on screen, or was asked to change Space, its Space is
    /// read. AppKit puts a window on the display's current Space a moment after it is ordered in (2 to 11 ms
    /// later, measured on macOS 15.7.7), wherever it was sent in between; before that, where it is says nothing.
    static let overlaySettle: TimeInterval = 0.05
    /// How many looks in a row follow borders that are not in place before the heartbeat takes over.
    static let overlayCheckLimit = 6

    func wantedSpace(of overlay: OverlayWindow) -> UInt64? {
        guard let space = wantedSpaces[overlay.target] else { return nil }
        if overlay.isBorder, roundsCorners, stageAway[space] == false,
           let display = stages.display[space], let anchor = stages.anchor[display] {
            return anchor
        }
        return space
    }

    /// Where every border and title bar is, is read from WindowServer with every sync, like the windows
    /// themselves, and one that is somewhere else is moved: a request that did not arrive, a window AppKit put
    /// back on the current Space, and one that came down with a Space that was removed are all put right by
    /// the next look. A border left on the Dock's Space would show on every workspace that has no window to
    /// cover it.
    private func placeOverlays() {
        let windows = overlays.windows
        let up = Set(windows.map(\.id))
        overlayPlaces = overlayPlaces.filter { up.contains($0.key) }
        let now = scheduler.now
        for fresh in overlays.takeFreshWindows() { overlayPlaces[fresh] = OverlayPlace(space: nil, readAfter: now + Self.overlaySettle) }
        var moves: [UInt64: [UInt32]] = [:]
        var look: TimeInterval?
        for window in windows {
            guard let wanted = wantedSpace(of: window) else { continue }
            var place = overlayPlaces[window.id] ?? OverlayPlace(space: nil, readAfter: now)
            if let space = place.space, space != wanted {
                moves[wanted, default: []].append(window.id)
                place = OverlayPlace(space: wanted, readAfter: now + Self.overlaySettle)
            }
            overlayPlaces[window.id] = place
            // Not read since it came up or was moved: look when it has had its time.
            if let readAfter = place.readAfter { look = min(look ?? .infinity, max(readAfter - now, 0)) }
        }
        for space in moves.keys.sorted() { _ = server.move(moves[space]?.sorted() ?? [], toSpace: space) }
        overlayCheck?.cancel()
        overlayCheck = nil
        guard let look else {
            overlayChecks = 0
            return
        }
        // A border that cannot be put where it belongs is not asked about twenty times a second for good.
        guard overlayChecks < Self.overlayCheckLimit else { return }
        overlayCheck = scheduler.after(look) { [weak self] in
            guard let self else { return }
            self.overlayCheck = nil
            self.overlayChecks += 1
            self.scheduleSync()
        }
    }

    func noteOverlaySpaces(_ decorations: [UInt32], in seen: [UInt32: ServerFacts]) -> Bool {
        guard !decorations.isEmpty else { return false }
        let now = scheduler.now
        var changed = false
        for id in decorations {
            if let readAfter = overlayPlaces[id]?.readAfter, now < readAfter { continue }
            let next = OverlayPlace(space: seen[id]?.spaceID, readAfter: seen[id] == nil ? now + Self.overlaySettle : nil)
            if overlayPlaces[id] != next {
                overlayPlaces[id] = next
                changed = true
            }
        }
        if !changed {
            for window in overlays.windows {
                if let wanted = wantedSpace(of: window), let space = overlayPlaces[window.id]?.space, space != wanted {
                    return true
                }
            }
        }
        return changed
    }

    // MARK: Frames that changed without ring

    func frameChanged(_ id: UInt32) {
        guard isRunning, let record = records[id], let facts = server.facts(id) else { return }
        let frame = facts.frame
        record.facts.frame = frame
        guard record.stage == .managed, !facts.isChangingFullscreen, !isMissionControlActive,
              modifierDrag?.window != id else { return }
        defer {
            if roundsCorners { updateSpaceShapes() }
        }
        guard ledger.sighted(id, at: frame) == .foreign else { return }
        checkHold()
        if held?.contains(id) == true {
            // The user is dragging or resizing it. Leave it alone until the button is released.
            record.isDragged = true
            dragged.insert(id)
            decorationsFollow(id, to: frame)
        } else {
            movedByItself(record, to: frame)
        }
    }

    // MARK: The held button
    //
    // Nothing says who moved a window. What can be known is what the user is able to move: while the left
    // button is down, the window the pointer was on as it went down, and nothing while it is up. A frame that
    // changes on any other window is its app's doing, wherever the button is.

    /// How far outside a window's frame a press still takes hold of its edge.
    static let grabMargin: CGFloat = 8

    /// The windows on screen that a press at a point can take hold of: by the title bar, or by an edge.
    func grabbable(at point: CGPoint) -> Set<UInt32> {
        var found: Set<UInt32> = []
        for placement in lastRender?.windows ?? [] where placement.isVisible {
            guard let record = records[placement.window], record.stage == .managed else { continue }
            let reach = record.facts.frame.insetBy(dx: -Self.grabMargin, dy: -Self.grabMargin)
            if reach.contains(point) { found.insert(placement.window) }
        }
        return found
    }

    /// Brings `held` in line with the button. Whether the button is down is WindowServer's to say, and it is
    /// asked every time: the event tap's reports of a press and a release are hints like any other, and one
    /// that never came changes nothing. A press that was not reported is taken to be where the pointer is
    /// when the button is first found down; a release that was not reported ends the hold all the same, only
    /// without a place where the window was dropped.
    func checkHold(pressedAt press: CGPoint? = nil, releasedAt release: CGPoint? = nil) {
        guard server.isLeftMouseDown else {
            let wasHeld = held != nil
            held = nil
            overlays.holdAbove(nil)
            if wasHeld || !dragged.isEmpty { finishDrags(at: release) }
            return
        }
        if let press {
            // A new press. What an earlier one was dragging was let go without a word.
            if !dragged.isEmpty { finishDrags(at: nil) }
            held = grabbable(at: press)
            overlays.holdAbove(managedWindow(at: press)?.window)
        } else if held == nil {
            held = grabbable(at: server.cursor)
        }
    }

    /// An app moved or resized its own window. A floating window may: its new frame goes into the tree. A tiled
    /// one is put back, unless the app keeps insisting.
    private func movedByItself(_ record: WindowRecord, to frame: CGRect) {
        guard let con = tree.con(window: record.id) else { return }
        if con.isInsideFloating {
            floatingWindow(con, record, movedTo: frame)
        } else if ledger.reassert(record.id, foreign: frame, now: scheduler.now), let wanted = ledger.requested(record.id) {
            Log.debug("window \(record.id) was moved to \(frame) without ring; putting it back at \(wanted)")
            write(wanted, to: record)
        } else {
            Log.debug("window \(record.id) keeps being moved to \(frame) by something else; leaving it there")
        }
    }

    private func floatingWindow(_ con: Con, _ record: WindowRecord, movedTo frame: CGRect, adopt: Bool = true) {
        guard let wrapper = con.floatingWrapper else { return }
        let old = con.windowRect
        let leftInset = old.isEmpty ? 0 : old.minX - wrapper.rect.minX
        let topInset = old.isEmpty ? 0 : old.minY - wrapper.rect.minY
        let extraWidth = old.isEmpty ? 0 : wrapper.rect.width - old.width
        let extraHeight = old.isEmpty ? 0 : wrapper.rect.height - old.height
        let rect = CGRect(
            x: frame.minX - leftInset,
            y: frame.minY - topInset,
            width: frame.width + extraWidth,
            height: frame.height + extraHeight
        )
        treeFloatingMoved(wrapper, to: rect)
        con.windowRect = CGRect(
            x: wrapper.rect.minX + leftInset,
            y: wrapper.rect.minY + topInset,
            width: max(0, wrapper.rect.width - extraWidth),
            height: max(0, wrapper.rect.height - extraHeight)
        )
        if adopt { ledger.adopt(record.id, frame) }
        scheduleCommit()
    }

    /// The left button was released: every window that was dragged meanwhile is dealt with. `point` is where
    /// it was released, when that is known.
    private func finishDrags(at point: CGPoint?) {
        let windows = dragged.sorted()
        dragged = []
        for id in windows {
            guard let record = records[id], record.isDragged else { continue }
            record.isDragged = false
            guard record.stage == .managed, let con = tree.con(window: id) else { continue }
            released(con, record, at: point)
        }
    }

    /// The user let go of a window: a floating one stays where it was put, a tiled one that was resized changes
    /// its share of the split, and one that was moved goes where it was dropped, or back to its place when
    /// it was dropped on nothing or nobody saw where.
    private func released(_ con: Con, _ record: WindowRecord, at point: CGPoint?) {
        let frame = server.facts(record.id)?.frame ?? record.facts.frame
        record.facts.frame = frame
        if con.isInsideFloating {
            floatingWindow(con, record, movedTo: frame)
            return
        }
        let reference = ledger.settled(record.id) ?? ledger.requested(record.id) ?? frame
        if abs(frame.width - reference.width) > 2 || abs(frame.height - reference.height) > 2 {
            treeResizeTiled(con, toWindowFrame: frame)
        } else if config.tilingDrag.contains(.titlebar), let point {
            drop(con, at: point)
        }
        // Whatever came of it, the layout's frame is written again.
        ledger.invalidate(record.id)
        scheduleCommit()
    }

    /// Moves a tiled container to where it was dropped: beside the window under the pointer, on the side the
    /// pointer is nearest, or onto the workspace under the pointer when there is no window there.
    private func drop(_ con: Con, at point: CGPoint) {
        guard let result = lastRender else { return }
        if let placement = result.window(at: point), let target = tree.con(id: placement.con), target !== con,
           !target.isDescendant(of: con) {
            let frame = placement.frame
            let x = (point.x - frame.minX) / max(frame.width, 1), y = (point.y - frame.minY) / max(frame.height, 1)
            let side: Direction?
            if x < 0.3 { side = .left } else if x > 0.7 { side = .right } else if y < 0.3 { side = .up } else if y > 0.7 { side = .down } else { side = nil }
            treeDrop(con, onto: target, side: side)
        } else if result.window(at: point) == nil, let id = result.workspace(at: point), let workspace = tree.con(id: id),
                  workspace !== con.workspace {
            treeDrop(con, onto: workspace, side: nil)
        }
    }

    // MARK: Dragging with the floating modifier

    func claimsDrag(_ kind: DragKind, at point: CGPoint) -> Bool {
        guard let placement = managedWindow(at: point) else { return false }
        // A floating window moves and resizes; a tiled one can be picked up and dropped elsewhere.
        return placement.isFloating || (kind == .move && config.tilingDrag.contains(.modifier))
    }

    func modifierDragBegan(_ kind: DragKind, at point: CGPoint) {
        guard let placement = managedWindow(at: point), let record = records[placement.window] else { return }
        let original = server.facts(placement.window)?.frame ?? record.facts.frame
        record.facts.frame = original
        modifierDrag = ModifierDrag(window: placement.window, kind: kind, start: point, original: original)
        if roundsCorners { updateSpaceShapes() }
        if let con = tree.con(id: placement.con) {
            treeActivate(con)
            scheduleCommit()
        }
    }

    func modifierDragMoved(to point: CGPoint) {
        guard let drag = modifierDrag, let record = records[drag.window], record.stage == .managed else { return }
        var frame = drag.original
        let dx = point.x - drag.start.x, dy = point.y - drag.start.y
        switch drag.kind {
        case .move:
            frame.origin.x += dx
            frame.origin.y += dy
        case .resize:
            frame.size.width = max(frame.width + dx, CGFloat(config.floatingMinimumSize.width))
            frame.size.height = max(frame.height + dy, CGFloat(config.floatingMinimumSize.height))
        }
        if ledger.want(drag.window, frame) { write(frame, to: record) }
        decorationsFollow(drag.window, to: frame)
    }

    func modifierDragEnded(at point: CGPoint) {
        modifierDragMoved(to: point)
        guard let drag = modifierDrag else { return }
        modifierDrag = nil
        guard let record = records[drag.window], record.stage == .managed, let con = tree.con(window: drag.window) else { return }
        if con.isInsideFloating {
            let requested = ledger.requested(drag.window)
            floatingWindow(con, record, movedTo: requested ?? record.facts.frame, adopt: requested == nil)
        } else {
            drop(con, at: point)
            ledger.invalidate(drag.window)
            scheduleCommit()
        }
    }

    // MARK: The pointer

    /// The managed window at a point, if it is the topmost window there.
    private func managedWindow(at point: CGPoint) -> WindowPlacement? {
        guard let placement = lastRender?.window(at: point) else { return nil }
        // Another app's panel or menu may be in front of it, where the layout knows nothing.
        if let top = server.window(at: point), top != placement.window { return nil }
        return placement
    }

    func area(at point: CGPoint) -> PointerArea? {
        guard let result = lastRender, !isMissionControlActive else { return nil }
        switch result.target(at: point) {
        case .tab:
            return .titlebar
        case .window(_, let window):
            if let top = server.window(at: point), top != window { return nil }
            return result.placement(of: window)?.frame.contains(point) == true ? .content : .border
        case nil:
            // Something that is not ring's may be there: the menu bar, the Dock, a panel.
            return server.window(at: point) == nil ? .root : nil
        }
    }

    /// Focus follows the mouse: the window under the pointer gets focus, without being raised.
    func pointerMoved(to point: CGPoint) {
        guard config.focusFollowsMouse, !server.isLeftMouseDown, modifierDrag == nil,
              let placement = managedWindow(at: point), placement.window != lastRender?.focusedWindow,
              let con = tree.con(id: placement.con) else { return }
        keepsPointer = true
        treeActivate(con)
        scheduleCommit()
    }

    // MARK: Title bars

    func handle(_ event: TitleBarEvent) {
        switch event {
        case .clicked(let tab, let button):
            guard button == 1, let con = tree.con(id: tab) else { return }
            treeActivate(con.focusedLeaf)
            scheduleCommit()
        case .scrolled(let bar, let button):
            // As in i3: the wheel over a title row goes to the previous or next child, without wrapping.
            guard let con = tree.con(id: bar), let current = con.focusOrder.first(where: { con.nodes.contains($0) }),
                  let index = con.nodes.firstIndex(where: { $0 === current }) else { return }
            let next = button == 4 || button == 6 ? index - 1 : index + 1
            guard con.nodes.indices.contains(next) else { return }
            treeActivate(con.nodes[next].focusedLeaf)
            scheduleCommit()
        case .dropped(let tab, let point):
            guard config.tilingDrag.contains(.titlebar), let con = tree.con(id: tab), !con.isInsideFloating else { return }
            drop(con, at: point)
            scheduleCommit()
        }
    }
}

/// A drag begun with the floating modifier held.
struct ModifierDrag {
    var window: UInt32
    var kind: DragKind
    var start: CGPoint
    var original: CGRect
}

extension Con {
    /// The container focus ends up on inside this one: its most recently focused child, and so on down.
    var focusedLeaf: Con {
        var con = self
        while let next = con.focusOrder.first { con = next }
        return con
    }
}
