import CoreGraphics
import RingLang
import RingModel
import RingPolicy
import RingRender
import RingTrace
import RingTree
import Foundation

// Workspaces on Spaces. `Stages` decides which Space each workspace lives on; this makes the Spaces, slides
// them, tells each display which one is current, and cleans up after workspaces that are gone.

extension WindowManager {
    /// Whether windows are kept on Spaces of ring's choosing. Otherwise hidden ones are parked at a screen corner.
    var usesSpaces: Bool {
        config.hideMethod != .corner && server.capabilities.moveToSpace
            && (server.capabilities.createSpace || config.hideMethod == .space)
    }

    /// Whether every workspace gets a Space of its own.
    var usesStages: Bool {
        usesSpaces && config.hideMethod == .stage
            && server.capabilities.stages && server.capabilities.createSpace
    }

    var activeHideMethod: String {
        usesStages ? "stage" : usesSpaces ? "space" : "corner"
    }

    static let otherDesktopWindowsWarning = "Some windows are on another desktop, and ring cannot pull them here: "
        + "move them to this desktop in Mission Control"

    static let severalDesktopsNote = "A display has more than one desktop; ring cannot pull windows from other desktops"

    var hasWindowsOnOtherDesktops: Bool {
        guard !usesSpaces else { return false }
        var otherToShown: [UInt64: UInt64] = [:]
        for display in displaySpaces where display.hasSeveralDesktops && !display.showsFullscreen {
            for space in display.spaces where space.kind == .user && space.id != display.shown {
                otherToShown[space.id] = display.shown
            }
        }
        guard !otherToShown.isEmpty else { return false }
        for record in records.values where record.stage == .managed {
            guard let shown = otherToShown[record.facts.spaceID] else { continue }
            let spaces = server.spaces(of: record.id)
            if !spaces.isEmpty && !spaces.contains(shown) { return true }
        }
        return false
    }

    // MARK: What the displays report

    @discardableResult
    func refreshSpaces() -> Bool {
        guard let listed = server.displaySpaces(), !listed.isEmpty else {
            read(.spaces, answered: false)
            return false
        }
        read(.spaces, answered: true)
        let previous = displaySpaces
        displaySpaces = listed
        keyOutputs()
        stages.update(listed, exists: server.spaceExists)
        stageAway = stageAway.filter { stages.display[$0.key] != nil }
        shownStages = shownStages.filter { stages.display[$0] != nil }
        drawnLast = drawnLast.filter { stages.display[$0.value] != nil }

        var unexpectedChange = previous.isEmpty || previous.count != listed.count
        if !unexpectedChange {
            for (old, new) in zip(previous, listed) {
                if old.display != new.display || old.spaces != new.spaces {
                    unexpectedChange = true
                    break
                }
            }
        }

        var claimLanded = false
        for display in displaySpaces {
            let key = display.display
            let changed = lastShown[key].map { $0 != display.shown } ?? false
            lastShown[key] = display.shown
            if stages.workspace(onStage: display.shown) == nil { dockStages.remove(key) }
            if changed {
                if wantedCurrent[key] == display.shown || claimed[key]?.space == display.shown {
                    claimed.removeValue(forKey: key)
                    claimLanded = true
                } else {
                    unexpectedChange = true
                }
            }
            guard changed, isRunning, let workspace = stages.workspace(onStage: display.shown),
                  let con = tree.con(id: workspace), !tree.isVisible(workspace: con) else { continue }
            if let claim = claimed[key], claim.space == display.shown || scheduler.now - claim.at < Self.claimGrace {
                scheduleStageCheck()
                continue
            }
            Log.debug("display \(key) was taken to the Space of workspace \(con.name); showing it")
            dockStages.insert(key)
            keepsPointer = true
            tree.show(workspace: con)
            scheduleCommit()
        }

        if claimLanded, claimed.isEmpty {
            stageCheck?.cancel()
            stageCheck = nil
        }
        return unexpectedChange
    }

    func forgetStageState() {
        stageAway.removeAll()
        shownStages.removeAll()
        drawnLast.removeAll()
        drawnStacking.removeAll()
    }

    /// How long a request to change a display's current Space is given before it is taken for lost.
    static let claimGrace: TimeInterval = 0.25

    /// Looks at the Spaces again once the requests under way have had their time.
    func scheduleStageCheck() {
        stageCheck?.cancel()
        stageCheck = scheduler.after(Self.claimGrace + 0.05) { [weak self] in
            guard let self, self.isRunning else { return }
            self.stageCheck = nil
            self.refreshSpaces()
            self.scheduleCommit()
        }
    }

    // MARK: A commit's Spaces

    /// Gives every workspace that has windows or is on screen its Space and makes the ones that are missing.
    func assignSpaces(_ result: RenderResult) {
        var needs: [StageNeed] = []
        var seen: Set<ConID> = []
        func need(_ workspace: ConID, on uuid: String) {
            guard !seen.contains(workspace), let key = spaceKeys[uuid] else { return }
            seen.insert(workspace)
            needs.append(StageNeed(workspace: workspace, display: key))
        }
        for output in result.outputs {
            if let workspace = output.workspace { need(workspace, on: output.uuid) }
        }
        for placement in result.windows {
            guard let workspace = placement.workspace, let uuid = placement.outputUUID,
                  records[placement.window]?.stage == .managed else { continue }
            need(workspace, on: uuid)
        }

        let requests = stages.assign(needs, displays: Set(spaceKeys.values), staged: usesStages)
        for key in requests.backstages { makeBackstage(on: key) }
        for need in requests.stages { makeStage(for: need) }
        for key in requests.anchors { makeAnchor(on: key) }
    }

    /// Puts every stage where it belongs: the visible workspaces' in place, the others slid away.
    func directStages(_ directions: StageDirections) {
        // The one coming on first: for the moment between the two requests both are on screen, never neither.
        for space in directions.on.sorted() where stageAway[space] != false {
            draw(space)
            server.setStage(space, away: false)
            stageAway[space] = false
        }
        for space in directions.away.sorted() where stageAway[space] != true { prepare(stage: space) }
        raiseAnchors()
        wantedCurrent = directions.current
        if !stages.idle.isEmpty || !stages.displaysWithoutSpare.isEmpty { scheduleTidying() }
    }

    /// A stage starts out slid away and drawn, so that bringing it on is one request.
    private func prepare(stage space: UInt64) {
        server.setStage(space, away: true)
        stageAway[space] = true
        draw(space)
    }

    /// Has a stage drawn, once.
    private func draw(_ space: UInt64) {
        guard shownStages.insert(space).inserted else { return }
        server.show([space])
        if let key = stages.display[space] { drawnLast[key] = space }
    }

    /// Has each display's anchor be the Space it drew last again, after another one was drawn. Asking for a
    /// Space that is drawn already changes nothing, so the anchor is taken down and drawn anew; with nothing
    /// on it that costs next to nothing. It is taken down even when ring believes it is not drawn: after
    /// `forgetStageState` that belief may be wrong.
    private func raiseAnchors() {
        for (key, anchor) in stages.anchor.sorted(by: { $0.key < $1.key }) where drawnLast[key] != anchor {
            if stageAway[anchor] != false {
                server.setStage(anchor, away: false)
                stageAway[anchor] = false
            }
            server.hide([anchor])
            server.show([anchor])
            shownStages.insert(anchor)
            drawnLast[key] = anchor
        }
    }

    /// Whether to try making a Space of this kind now: not for a while after it failed.
    private func mayMake(_ what: String) -> Bool {
        refusedAt[what].map { scheduler.now - $0 > 30 } ?? true
    }

    private func makeStage(for need: StageNeed) {
        let what = "stage on \(need.display)"
        guard mayMake(what) else { return }
        if let space = server.createSpace(forDisplay: need.display) {
            stages.adopt(created: space, on: need.display, asStageOf: need.workspace)
            Log.debug("made Space \(space) for workspace \(need.workspace) on display \(need.display)")
        } else {
            refusedAt[what] = scheduler.now
            Log.info("display \(need.display): no more Spaces can be made; some workspaces share the hidden one")
        }
    }

    private func makeBackstage(on key: String) {
        let what = "backstage on \(key)"
        guard mayMake(what) else { return }
        if server.capabilities.createSpace, let space = server.createSpace(forDisplay: key) {
            stages.adopt(createdBackstage: space, on: key)
            Log.info("made Space \(space) to hold hidden windows of display \(key)")
        } else if config.hideMethod == .space, let display = displaySpaces.first(where: { $0.display == key }),
                  stages.borrowBackstage(for: display) {
            Log.info("display \(key): using an existing Space for hidden windows")
        } else {
            refusedAt[what] = scheduler.now
            Log.info("display \(key): no Space for hidden windows, parking them at the screen corner")
        }
    }

    private func makeAnchor(on key: String) {
        let what = "anchor on \(key)"
        guard mayMake(what) else { return }
        if let space = server.createSpace(forDisplay: key) {
            stages.adopt(createdAnchor: space, on: key)
            Log.debug("made Space \(space) for windows on every Space to be drawn with on display \(key)")
        } else {
            refusedAt[what] = scheduler.now
            Log.info("display \(key): no Space to anchor windows on every Space; they may be drawn off screen")
        }
    }

    /// After focus has been asked for: each display is told which Space is its current one. This is what
    /// WindowServer takes longest over, and nothing on screen waits for it.
    func claimCurrentSpaces() {
        guard server.capabilities.stages else { return }
        for key in wantedCurrent.keys.sorted() {
            guard let space = wantedCurrent[key], let display = displaySpaces.first(where: { $0.display == key }),
                  display.shown != space else { continue }
            if let claim = claimed[key], claim.space == space, scheduler.now - claim.at < Self.claimGrace {
                // Asked a moment ago; WindowServer has not said so yet.
                scheduleStageCheck()
                continue
            }
            if let window = lastRender?.focusedWindow, let pid = records[window]?.pid,
               lastRender?.placement(of: window)?.outputUUID.flatMap({ spaceKeys[$0] }) == key {
                server.setFrontApp(pid, ofSpace: space)
            }
            server.setCurrentSpace(space, forDisplay: key)
            dockStages.remove(key)
            claimed[key] = (space, scheduler.now)
            scheduleStageCheck()
        }
    }

    // MARK: Cleaning up

    private func scheduleTidying() {
        guard tidying == nil else { return }
        tidying = scheduler.after(1) { [weak self] in
            guard let self else { return }
            self.tidying = nil
            if self.isRunning, !self.isPausedForPermission { self.tidySpaces() }
        }
    }

    /// Removes the Spaces no workspace uses any more and keeps one empty stage ready on every display that has
    /// stages. Done a moment after the commit that left them, when the windows that were on them have gone.
    private func tidySpaces() {
        let occupied = Set(records.values.map(\.facts.spaceID))
        let current = Set(displaySpaces.map(\.shown))
        var waiting = false
        for space in stages.idle {
            if occupied.contains(space) || current.contains(space) {
                waiting = true
            } else if server.destroySpace(space) {
                stages.forget(space: space)
                stageAway[space] = nil
                shownStages.remove(space)
                Log.debug("removed Space \(space)")
            }
        }
        if usesStages {
            for key in stages.displaysWithoutSpare where mayMake("stage on \(key)") {
                guard let space = server.createSpace(forDisplay: key) else {
                    refusedAt["stage on \(key)"] = scheduler.now
                    continue
                }
                stages.adopt(createdSpare: space, on: key)
                prepare(stage: space)
            }
            raiseAnchors()
        }
        if waiting { scheduleTidying() }
    }

    // MARK: Leaving

    /// How often the desktop is looked at while it is being put back.
    static let releaseInterval: TimeInterval = 0.05

    /// Lets go of the desktop for good and puts it back the way macOS keeps it: every window on the Space the
    /// Dock has its display on, at the frame its layout gives it, every display on the Dock's Space, and the
    /// Spaces ring made removed.
    ///
    /// Nothing here is taken on trust. Each of those is asked for and then read back from WindowServer, and
    /// what has not happened is asked for again, as a commit does. `done` is called when all of it shows and
    /// every app has answered its frame write, so that the process can end without cutting anything off.
    /// After `limit` what is left is asked for once more, whatever state it is in, and `done` is called
    /// anyway: an app that hangs does not keep ring from leaving.
    func release(limit: TimeInterval = 1.5, restoreFrames: Bool? = nil, done: @escaping () -> Void) {
        guard isRunning else { return done() }
        let shouldRestoreFrames = restoreFrames ?? !isPausedForPermission
        let straysToRestore: [(id: UInt32, pid: Int32, frame: CGRect)] = shouldRestoreFrames
            ? parkedAgentStrays.sorted().compactMap { id in
                guard records[id]?.stage != .managed,
                      let frame = hiddenAgentFrames[id],
                      let pid = server.facts(id)?.pid else { return nil }
                return (id, pid, frame)
            }
            : []
        stop()
        let dockKnowsStages = usesSpaces && !stages.created.isEmpty && server.dockPID().flatMap(processStart) != stages.dockStartedAt
        var state = Release(done: done, dockKnowsStages: dockKnowsStages, deadline: scheduler.now + limit)
        if shouldRestoreFrames {
            for id in records.keys.sorted() {
                guard let record = records[id], record.stage == .managed, tree.con(window: id) != nil,
                      let frame = lastRender?.placement(of: id)?.frame, ledger.requested(id) != frame else { continue }
                state.writes += 1
                apps.setFrame(id, pid: record.pid, to: frame) { [weak self] _ in self?.releasing?.writes -= 1 }
            }
            for stray in straysToRestore {
                state.writes += 1
                apps.setFrame(stray.id, pid: stray.pid, to: stray.frame) { [weak self] _ in self?.releasing?.writes -= 1 }
            }
        }
        releasing = state
        releaseStep()
    }

    private func releaseStep() {
        guard var state = releasing else { return }
        let timeIsUp = scheduler.now >= state.deadline
        var waiting: [String] = []
        if state.writes > 0 { waiting.append("\(state.writes) frame writes") }
        if usesSpaces { waiting += releaseSpaces(&state, timeIsUp: timeIsUp) }
        releasing = state
        if !waiting.isEmpty, !timeIsUp {
            scheduler.after(Self.releaseInterval) { [weak self] in self?.releaseStep() }
            return
        }
        releasing = nil
        if !waiting.isEmpty { Log.warn("leaving before the desktop was all put back: \(waiting.joined(separator: ", "))") }
        if state.dockKnowsStages {
            Log.info("restarting the Dock, which started while ring's Spaces were there")
            server.restartDock()
        }
        state.done()
    }

    /// One round of putting the Spaces back: reads where everything is, asks for what is not as it should be
    /// yet, and says what it still waits for.
    private func releaseSpaces(_ state: inout Release, timeIsUp: Bool) -> [String] {
        var waiting: [String] = []
        if let listed = server.displaySpaces(), !listed.isEmpty {
            displaySpaces = listed
            keyOutputs()
            stages.update(listed, exists: server.spaceExists)
        } else {
            waiting.append("the displays' Spaces")
        }
        let seen = server.windows(known: Set(records.keys))
        if seen == nil { waiting.append("the windows") }

        // Every window to the Dock's Space of its display: the ones in the tree, and whatever else is on a
        // Space of ring's (a minimized window, a panel), which would go wherever macOS sends it otherwise.
        var moves: [UInt64: [UInt32]] = [:]
        var occupied: Set<UInt64> = []
        for id in records.keys.sorted() {
            guard let record = records[id] else { continue }
            if let seen {
                // One that closed meanwhile is nobody's to move.
                guard let facts = seen[id] else { continue }
                record.facts = facts
            }
            let space = record.facts.spaceID
            var key = stages.display[space]
            if record.stage == .managed, let con = tree.con(window: id) {
                let uuid = con.outputCon?.output?.uuid ?? tree.outputs.first?.output?.uuid
                key = uuid.flatMap { spaceKeys[$0] } ?? key
            } else if !stages.owns(space) {
                continue
            }
            guard let key, let home = stages.home[key], space != home else { continue }
            occupied.insert(space)
            moves[home, default: []].append(id)
        }
        for space in moves.keys.sorted() { _ = server.move(moves[space] ?? [], toSpace: space) }
        if !moves.isEmpty { waiting.append("\(moves.values.joined().count) windows on their way") }

        // A display that has one of ring's Spaces as its current one goes back to the Dock's.
        for display in displaySpaces where stages.owns(display.shown) {
            guard let home = stages.home[display.display] else { continue }
            waiting.append("display \(display.display)")
            if state.claimed[display.display].map({ scheduler.now - $0 >= Self.claimGrace }) ?? true {
                server.setCurrentSpace(home, forDisplay: display.display)
                state.claimed[display.display] = scheduler.now
            }
        }

        // The Spaces ring made go once nothing is on them and no display shows them, and count as gone once
        // WindowServer no longer has them.
        let current = Set(displaySpaces.map(\.shown))
        for space in stages.removable {
            guard timeIsUp || (!occupied.contains(space) && !current.contains(space)) else { continue }
            if server.destroySpace(space) {
                stages.forget(space: space)
                state.removing.insert(space)
            }
        }
        state.removing = state.removing.filter(server.spaceExists)
        let left = stages.removable.count + state.removing.count
        if left > 0 { waiting.append("\(left) Spaces to remove") }
        return waiting
    }
}

/// The way out, while it is under way.
struct Release {
    var done: () -> Void
    var dockKnowsStages: Bool
    /// When to stop waiting, on the scheduler's clock.
    var deadline: TimeInterval
    /// Frame writes the apps have not answered yet.
    var writes = 0
    /// When each display was last told to go back to the Dock's Space.
    var claimed: [String: TimeInterval] = [:]
    /// Spaces that were removed and that WindowServer still has.
    var removing: Set<UInt64> = []
}
