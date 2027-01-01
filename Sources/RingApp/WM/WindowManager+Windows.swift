import CoreGraphics
import RingLang
import RingModel
import RingPolicy
import RingTree
import Foundation

// Windows coming and going. `sync` looks at every window WindowServer has and moves each one through the stages
// of `WindowRecord.Stage`. It is level-triggered: it compares what is there with what ring knew, so a missed,
// doubled or late event changes nothing.

extension WindowManager {
    func sync() {
        syncScheduled = false
        guard isRunning, !isPausedForPermission, !isEvacuatingAgentDisplay else { return }
        forgetEndedAgents()
        movedToVerify.removeAll()
        let decorations = usesStages ? overlays.windows.map(\.id) : []
        guard let seen = server.windows(known: Set(records.keys).union(decorations)) else {
            return read(.windows, answered: false)
        }
        read(.windows, answered: true)
        var needsCommit = lastRender == nil
        if !inFlightHides.isEmpty {
            let now = scheduler.now
            for (pid, deadlines) in inFlightHides {
                let remaining = deadlines.filter { $0 > now }
                inFlightHides[pid] = remaining.isEmpty ? nil : remaining
            }
        }
        if !unhidingPIDs.isEmpty {
            let now = scheduler.now
            unhidingPIDs = unhidingPIDs.filter { $0.value.deadline > now }
            for (pid, grace) in unhidingPIDs {
                let managed = records.values.filter { $0.pid == pid && $0.stage == .managed }
                guard !managed.isEmpty else { continue }
                if managed.contains(where: { seen[$0.id]?.isAppHidden == true }) {
                    let newlyHidden = managed.contains { !$0.facts.isAppHidden && seen[$0.id]?.isAppHidden == true }
                    if newlyHidden, consumeInFlightHide(for: pid), isVisibleInLastRender(pid), !ringHiddenPIDs.contains(pid) {
                        apps.setHidden(false, for: pid)
                    }
                    continue
                }
                let clearAt = max(grace.earliestClear, inFlightHides[pid]?.max() ?? 0)
                guard now >= clearAt else { continue }
                if managed.allSatisfy({ seen[$0.id].map { !$0.isAppHidden && $0.isVisible } ?? false }) {
                    unhidingPIDs[pid] = nil
                    needsCommit = true
                    if let render = lastRender {
                        if let focused = render.focusedWindow, records[focused]?.pid == pid,
                           observedFocus != .visible(focused) || pendingFocus?.window == focused {
                            mustApplyFocus = true
                        }
                        if server.frontPID() == pid,
                           render.focusedWindow.flatMap({ records[$0]?.pid }) != pid {
                            scheduleFocusCheck()
                        }
                        _ = noteVisiblePIDUnhidden(pid, in: render)
                    }
                }
            }
        }
        if !hideVerifyDeadlines.isEmpty {
            let now = scheduler.now
            for (pid, deadline) in hideVerifyDeadlines {
                guard ringHiddenPIDs.contains(pid) else {
                    hideVerifyDeadlines[pid] = nil
                    continue
                }
                let managed = records.values.filter { $0.pid == pid && $0.stage == .managed }
                if managed.isEmpty || managed.allSatisfy({ seen[$0.id].map { $0.isAppHidden || !$0.isVisible } ?? true }) {
                    hideVerifyDeadlines[pid] = nil
                    _ = consumeInFlightHide(for: pid)
                } else if now >= deadline {
                    hideVerifyDeadlines[pid] = nil
                    inFlightHides[pid] = nil
                    ringHiddenPIDs.remove(pid)
                    hideRefusedPIDs.insert(pid)
                    needsCommit = true
                }
            }
            scheduleHideVerification()
        }
        checkHold()
        if noteOverlaySpaces(decorations, in: seen) { needsCommit = true }
        leavingHints = [:]
        for record in records.values where record.stage == .managed {
            let stays = seen[record.id].map { presence(of: $0, record: record) == .present } ?? false
            if !stays, let con = tree.con(window: record.id) { leavingHints[record.id] = treeHint(for: con) }
        }
        for record in records.values where seen[record.id] == nil {
            vanished(record)
            needsCommit = true
        }
        var pendingDescribe: [WindowRecord] = []
        var pendingReacquaint: [WindowRecord] = []
        for id in seen.keys.sorted() {
            if let facts = seen[id] {
                if update(id, facts, describeQueue: &pendingDescribe, reacquaintQueue: &pendingReacquaint) {
                    needsCommit = true
                }
            }
        }
        describeBatch(pendingDescribe)
        reacquaintBatch(pendingReacquaint)
        if dropStrays() { needsCommit = true }
        let currentWatch = Set(records.keys)
        if currentWatch != watchedWindows {
            watchedWindows = currentWatch
            server.watch(currentWatch)
        }
        scheduleTabDeadline()
        finishStartupIfReady()
        if needsCommit {
            if isStartingUp {
                scheduleCommit()
            } else {
                commit()
            }
        } else if commitScheduled && !isStartingUp {
            commit()
        }
        hideStrayAgentWindows()
        scheduleAgentDisplayTeardownIfIdle()
    }

    @discardableResult
    private func dropStrays() -> Bool {
        var changed = false
        let kept = Set(vacated.values)
        for con in tree.allCons where !kept.contains(con.id) {
            guard let window = con.window, records[window.id]?.stage != .managed else { continue }
            changed = true
            if let record = records[window.id],
               case .suspended(let reason) = presence(of: record.facts, record: record) {
                record.stage = .suspended(reason)
                park(con, window: window.id)
            } else {
                treeUnmanage(con)
                pruneRingHiddenPID(window.pid)
            }
        }
        for id in parked.keys where records[id] == nil { parked[id] = nil }
        return changed
    }

    func presence(of facts: ServerFacts, id: UInt32? = nil, record: WindowRecord?) -> Presence {
        let base = WindowClassifier.presence(facts, ownPID: ownPID)
        let isManaged = record?.stage == .managed || (record == nil && id.flatMap { tree.con(window: $0) } != nil)
        let ringManagedHide = ringHiddenPIDs.contains(facts.pid) || isUnhiding(facts.pid, at: scheduler.now)
        guard isManaged, ringManagedHide else { return base }
        if base == .suspended(.appHidden)
            || (!usesSpaces && facts.exists && !facts.isMinimized && (base == .absent || base == .offSpace)) {
            if facts.spaceID != 0, facts.isOnFullscreenSpace { return .suspended(.nativeFullscreen) }
            return .present
        }
        return base
    }

    @discardableResult
    private func consumeInFlightHide(for pid: Int32) -> Bool {
        guard var pending = inFlightHides[pid], !pending.isEmpty else { return false }
        pending.removeFirst()
        inFlightHides[pid] = pending.isEmpty ? nil : pending
        return true
    }

    private func pruneRingHiddenPID(_ pid: Int32) {
        let hasManaged = records.values.contains { $0.pid == pid && $0.stage == .managed }
        guard !hasManaged else { return }
        hideVerifyDeadlines[pid] = nil
        inFlightHides[pid] = nil
        hideRefusedPIDs.remove(pid)
        guard ringHiddenPIDs.remove(pid) != nil else { return }
        unhidingPIDs[pid] = nil
        if processStart(pid) != nil { apps.setHidden(false, for: pid) }
    }

    // MARK: One window

    private func update(_ id: UInt32, _ facts: ServerFacts, describeQueue: inout [WindowRecord],
                        reacquaintQueue: inout [WindowRecord]) -> Bool {
        let presence = presence(of: facts, id: id, record: records[id])
        guard let record = records[id] else {
            guard presence != .absent else { return false }
            let identity = appIdentity(facts.pid)
            if let onlyApps, !onlyApps.contains(identity.name), !onlyApps.contains(identity.bundleID) { return false }
            let record = WindowRecord(id: id, facts: facts, appName: identity.name, bundleID: identity.bundleID)
            records[id] = record
            apps.track(pid: facts.pid)
            if let con = tree.con(window: id), presence == .present {
                record.stage = .managed
                record.floats = con.isInsideFloating
                if !facts.isAppHidden { ringHiddenPIDs.remove(facts.pid) }
                ledger.adopt(id, facts.frame)
                reacquaintQueue.append(record)
                return true
            } else if presence == .present {
                record.stage = .describing
                record.generation += 1
                describeQueue.append(record)
            }
            return false
        }
        let previous = record.facts
        let previousStage = record.stage
        record.facts = facts
        switch (record.stage, presence) {
        case (.dormant, .present):
            record.stage = .describing
            record.generation += 1
            describeQueue.append(record)
        case (.dormant, .absent), (.describing, .absent), (.ignored, .absent):
            record.stage = .dormant
        case (.describing, .suspended), (.describing, .offSpace):
            record.stage = .dormant
        case (.held, .absent), (.held, .suspended), (.held, .offSpace):
            tabs.forget(id)
            record.stage = .dormant
        case (.managed, .suspended(let reason)):
            suspend(record, reason)
        case (.managed, .absent):
            depart(record, from: previous.frame, mayBeTab: false)
        case (.managed, .offSpace):
            depart(record, from: previous.frame, mayBeTab: true)
        case (.suspended(let reason), .present):
            comeBack(record, from: reason)
        case (.suspended, .suspended(let reason)):
            record.stage = .suspended(reason)
        case (.suspended(.minimized), .absent) where facts.exists && facts.spaceID != 0:
            break
        case (.suspended, .absent), (.suspended, .offSpace):
            parked[id] = nil
            suspendHints[id] = nil
            record.stage = .dormant
        default:
            break
        }
        if record.stage != previousStage { return true }
        if record.stage == .managed {
            var relaxedMinSize = false
            if !record.isDragged, !facts.isChangingFullscreen, modifierDrag?.window != id,
               facts.isVisible, !facts.isMinimized, !facts.isAppHidden, !cornerParked.contains(id) {
                relaxedMinSize = relaxMinSize(for: id, observed: facts.frame.size)
            }
            if ringHiddenPIDs.contains(facts.pid), previous.isAppHidden, !facts.isAppHidden, facts.isVisible {
                ringHiddenPIDs.remove(facts.pid)
                if server.frontPID() == facts.pid {
                    scheduleFocusCheck()
                } else {
                    return true
                }
            }
            if !usesSpaces, lastRender?.placement(of: id)?.isVisible == true,
               facts.isAppHidden != previous.isAppHidden || facts.isVisible != previous.isVisible {
                return true
            }
            if relaxedMinSize { return true }
            if !record.isDragged, !facts.isChangingFullscreen, modifierDrag?.window != id,
               ledger.reconcile(id, at: facts.frame) { return true }
            if facts.isChangingFullscreen != previous.isChangingFullscreen { return true }
            if facts.spaceID != previous.spaceID || (glides[id] == nil && facts.frame != previous.frame) { return true }
            if let wanted = wantedSpaces[id], facts.spaceID != wanted { return true }
        }
        return false
    }

    /// WindowServer no longer has the window.
    private func vanished(_ record: WindowRecord) {
        switch record.stage {
        case .managed: depart(record, from: record.facts.frame, mayBeTab: false)
        case .suspended, .held, .dormant, .describing, .ignored: break
        }
        parked[record.id] = nil
        suspendHints[record.id] = nil
        tabs.forget(record.id)
        ledger.forget(record.id)
        cancelGlide(record.id)
        releasedGlideStarts[record.id] = nil
        windowMinSizes[record.id] = nil
        clearTrailingReassert(record.id)
        dragged.remove(record.id)
        borrowedWindows[record.id] = nil
        hiddenAgentFrames[record.id] = nil
        parkedAgentStrays.remove(record.id)
        unmovableAgentStrays.remove(record.id)
        inFlightAgentStrayMoves[record.id] = nil
        apps.forget(record.id, pid: record.pid)
        records[record.id] = nil
        pruneRingHiddenPID(record.pid)
        if !records.values.contains(where: { $0.pid == record.pid }), processStart(record.pid) == nil {
            apps.untrack(pid: record.pid)
        }
    }

    // MARK: Asking the app

    private func groupedByPID(_ batch: [WindowRecord]) -> [(pid: Int32, records: [WindowRecord], checkFullscreen: Bool)] {
        var byPID: [Int32: [WindowRecord]] = [:]
        var pidOrder: [Int32] = []
        for record in batch {
            if byPID[record.pid] == nil { pidOrder.append(record.pid) }
            byPID[record.pid, default: []].append(record)
        }
        return pidOrder.compactMap { pid in
            guard let group = byPID[pid] else { return nil }
            let checkFullscreen = group.contains { !WindowClassifier.titleBarOptional.contains($0.bundleID) }
            return (pid, group, checkFullscreen)
        }
    }

    private func describeBatch(_ batch: [WindowRecord]) {
        guard !batch.isEmpty else { return }
        for (pid, group, checkFullscreen) in groupedByPID(batch) {
            let entries = group.map { (id: $0.id, generation: $0.generation) }
            apps.describe(entries.map(\.id), pid: pid, checkFullscreenButton: checkFullscreen) { [weak self] descriptions in
                guard let self, self.isRunning else { return }
                for entry in entries {
                    self.handleDescribed(entry.id, generation: entry.generation, description: descriptions[entry.id])
                }
                if !self.isStartingUp { self.commitIfNeeded() }
            }
        }
    }

    private func describe(_ record: WindowRecord) {
        guard isRunning, !isPausedForPermission else { return }
        record.stage = .describing
        record.generation += 1
        let generation = record.generation
        let id = record.id
        let checkFullscreen = !WindowClassifier.titleBarOptional.contains(record.bundleID)
        apps.describe([id], pid: record.pid, checkFullscreenButton: checkFullscreen) { [weak self] descriptions in
            guard let self, self.isRunning else { return }
            self.handleDescribed(id, generation: generation, description: descriptions[id])
            if !self.isStartingUp { self.commitIfNeeded() }
        }
    }

    private func handleDescribed(_ id: UInt32, generation: Int, description: WindowDescription?) {
        guard isRunning, !isPausedForPermission, let record = records[id], record.stage == .describing,
              record.generation == generation else { return }
        guard let description else {
            record.describeAttempts = bringOnScreenIfStranded(record) ? 0 : record.describeAttempts + 1
            if record.describeAttempts == WindowRecord.patience {
                Log.warn("\(record.appName) does not describe its window \(id) yet; asking again from time to time")
                if agents[record.pid] != nil { scheduleSync() }
            }
            let delay = min(0.1 * Double(1 << min(record.describeAttempts, 10)), 30)
            scheduler.after(delay) { [weak self] in
                guard let self, let record = self.records[id], record.stage == .describing,
                      record.generation == generation else { return }
                self.describe(record)
            }
            return
        }
        record.describeAttempts = 0
        record.description = description
        admit(record)
    }

    private func bringOnScreenIfStranded(_ record: WindowRecord) -> Bool {
        let space = record.facts.spaceID
        guard usesSpaces, stages.owns(space), agents[record.pid] == nil, let key = stages.display[space],
              let shown = displaySpaces.first(where: { $0.display == key })?.shown, shown != space,
              server.move([record.id], toSpace: shown) else { return false }
        Log.info("\(record.appName) opened window \(record.id) on Space \(space), which ring keeps out of sight; moved it to Space \(shown)")
        return true
    }

    private func reacquaintBatch(_ batch: [WindowRecord]) {
        guard !batch.isEmpty else { return }
        for (pid, group, checkFullscreen) in groupedByPID(batch) {
            let ids = group.map(\.id)
            apps.describe(ids, pid: pid, checkFullscreenButton: checkFullscreen) { [weak self] descriptions in
                guard let self, self.isRunning else { return }
                for id in ids {
                    self.handleReacquainted(id, description: descriptions[id], attempt: 0)
                }
            }
        }
    }

    private func reacquaint(_ record: WindowRecord, attempt: Int = 0) {
        guard isRunning, !isPausedForPermission else { return }
        let id = record.id
        let checkFullscreen = !WindowClassifier.titleBarOptional.contains(record.bundleID)
        apps.describe([id], pid: record.pid, checkFullscreenButton: checkFullscreen) { [weak self] descriptions in
            self?.handleReacquainted(id, description: descriptions[id], attempt: attempt)
        }
    }

    private func handleReacquainted(_ id: UInt32, description: WindowDescription?, attempt: Int) {
        guard isRunning, !isPausedForPermission, let record = records[id], record.stage == .managed else { return }
        guard let description else {
            guard attempt < 8 else { return }
            scheduler.after(min(0.5 * Double(1 << attempt), 30)) { [weak self] in
                guard let self, let record = self.records[id], record.stage == .managed, record.description == nil else { return }
                self.reacquaint(record, attempt: attempt + 1)
            }
            return
        }
        record.description = description
        let info = record.info
        guard let con = tree.con(window: id), con.window != info else { return }
        let retitled = con.window?.title != info.title
        con.window = info
        con.name = info.title
        if retitled { tree.events.append(.window(.title, container: con)) }
        scheduleCommit()
    }

    private func admit(_ record: WindowRecord) {
        guard let description = record.description else { return }
        switch WindowClassifier.disposition(server: record.facts, ax: description.facts, bundleID: record.bundleID) {
        case .ignore:
            record.stage = .ignored
            if agents[record.pid] != nil { scheduleSync() }
            // Some apps give a window its role a moment after showing it: ask once more.
            if record.generation < 2 {
                let id = record.id
                scheduler.after(0.5) { [weak self] in
                    guard let self, let record = self.records[id], record.stage == .ignored,
                          WindowClassifier.presence(record.facts, ownPID: self.ownPID) == .present else { return }
                    self.describe(record)
                }
            }
            finishStartupIfReady()
            return
        case .float:
            record.floats = true
        case .tile:
            record.floats = false
        }
        if parked[record.id] != nil || suspendHints[record.id] != nil {
            // It was minimized or hidden when ring last stopped and has come back.
            comeBack(record)
            finishStartupIfReady()
            scheduleCommit()
        } else if isStartingUp {
            record.stage = .held
            startupArrivals.append(record.id)
            finishStartupIfReady()
        } else {
            arrive(record)
            scheduleCommit()
        }
    }

    // MARK: Into the tree

    /// The windows in the tree with the frames they have on screen, for telling a tab from a new window.
    private var tiles: [TabTracker.Tile] {
        records.values.filter { $0.stage == .managed }
            .map { TabTracker.Tile(id: $0.id, pid: $0.pid, frame: $0.facts.frame) }
            .sorted { $0.id < $1.id }
    }

    private func arrive(_ record: WindowRecord) {
        let id = record.id
        switch tabs.arrived(id, pid: record.pid, frame: record.facts.frame, tiles: tiles, now: scheduler.now) {
        case .manage:
            manage(record, hint: nil)
        case .replace(let departed):
            if let kept = vacated.removeValue(forKey: departed), let con = tree.con(id: kept) {
                // The tab that replaces one that was just unselected: same container, another window.
                occupy(con, with: record)
            } else {
                manage(record, hint: departedHints.removeValue(forKey: departed), returning: true)
            }
        case .hold:
            record.stage = .held
            scheduleTabDeadline()
            // Only a window with a tab bar can be a tab. Most windows that open at another's frame have none
            // and need not wait.
            apps.isTabbed(id, pid: record.pid) { [weak self] tabbed in
                guard let self, self.isRunning, !self.isPausedForPermission, !tabbed, let record = self.records[id], record.stage == .held,
                      self.tabs.release(id) else { return }
                self.manage(record, hint: nil)
                self.scheduleCommit()
            }
        }
    }

    /// A held window takes over a container.
    private func occupy(_ con: Con, with record: WindowRecord) {
        con.window = record.info
        con.name = record.info.title
        record.stage = .managed
        hiddenAgentFrames[record.id] = nil
        parkedAgentStrays.remove(record.id)
        unmovableAgentStrays.remove(record.id)
        ledger.invalidate(record.id)
        tree.events.append(.window(.title, container: con))
    }

    /// Puts a window into the tree. `returning` is for a window that was in it before and goes back to its
    /// place: the config's rules for new windows do not run again.
    private func manage(_ record: WindowRecord, hint: PlacementHint?, returning: Bool = false) {
        let info = record.info
        let focused = Candidates.focused(tree)
        let candidate = MatchCandidate(conID: 0, window: info, floating: record.floats ? .autoOn : .autoOff)
        var workspace: String?
        var output: String?
        let agentApp = agents[record.pid]
        let isAgents = agentApp != nil
        if hint == nil, let agentApp {
            workspace = agentApp.workspace
        } else if hint == nil {
            switch config.assignment(for: candidate, focused: focused) {
            case .workspace(let name), .workspaceNumber(let name):
                workspace = name
            case .output(let name):
                output = name
            case nil where isStartingUp:
                // An import: the window goes to its Space's workspace, on the display the Space belongs to.
                workspace = importWorkspaces[record.facts.spaceID]
                output = outputName(forSpace: record.facts.spaceID)
            case nil where tree.outputs.count > 1 && !record.facts.frame.isEmpty:
                let center = CGPoint(x: record.facts.frame.midX, y: record.facts.frame.midY)
                let cursor = server.cursor
                if let targetOutput = tree.outputs.first(where: {
                    $0.output?.frame.contains(center) == true && $0.output?.frame.contains(cursor) == true
                }), targetOutput !== tree.focusedOutput {
                    output = targetOutput.name
                }
            case nil:
                break
            }
        }
        // A new window takes focus when macOS gave its app the keyboard, as it does for an app the user just
        // opened or is working in. A window an app opens in the background does not pull focus to itself.
        // `no_focus` keeps a window from taking focus as it opens, except the first one on a workspace, as in i3.
        // An agent's window never takes it.
        let denied = isAgents || !returning && config.deniesFocus(to: candidate, focused: focused)
            && tree.focusedWorkspace.map { !$0.nodes.isEmpty || !$0.floatingNodes.isEmpty } == true
        let takesFocus = !isStartingUp && hint?.hadFocus != false && server.frontPID() == record.pid && !denied
        let screens = tree.outputs.compactMap(\.output).map { ScreenArea(frame: $0.frame, visibleFrame: $0.visibleFrame) }
        let sourceFrame = hiddenAgentFrames.removeValue(forKey: record.id) ?? record.facts.frame
        parkedAgentStrays.remove(record.id)
        unmovableAgentStrays.remove(record.id)
        let geometry = Placement.rescueFloatingFrame(sourceFrame, on: screens)
        guard let con = treeManage(info, geometry: geometry, floating: record.floats, workspace: workspace,
                                   output: output, hint: hint, atEnd: isStartingUp, focus: takesFocus) else {
            Log.warn("window \(record.id) of \(record.appName) could not be placed in the tree")
            record.stage = .ignored
            return
        }
        record.stage = .managed
        record.deniedFocusAt = denied ? scheduler.now : nil
        ledger.invalidate(record.id)
        if !isStartingUp, server.isLeftMouseDown, !record.floats,
           record.facts.frame.insetBy(dx: -Self.grabMargin, dy: -Self.grabMargin).contains(server.cursor) {
            record.isDragged = true
            dragged.insert(record.id)
            held = (held ?? []).union([record.id])
        }
        if !returning {
            let matched = Candidates.candidate(con)
            for commands in config.forWindowCommands(for: matched, focused: focused) { run?(commands, con) }
        }
    }

    // MARK: Out of the tree

    /// A window in the tree is no longer there to manage: closed, ordered out, or now an unselected tab. If a
    /// window is waiting to take its place as the next tab, it does. Otherwise a closed window leaves the tree
    /// at once and its place is remembered briefly for a successor; an unselected tab's container is kept for
    /// that long, because the tab that replaced it is almost certainly on its way.
    private func depart(_ record: WindowRecord, from frame: CGRect, mayBeTab: Bool) {
        let id = record.id
        record.stage = .dormant
        record.isDragged = false
        dragged.remove(id)
        ledger.forget(id)
        cancelGlide(id)
        releasedGlideStarts[id] = nil
        windowMinSizes[id] = nil
        clearTrailingReassert(id)
        pruneRingHiddenPID(record.pid)
        guard let con = tree.con(window: id) else { return }
        if keyWhenHidden == id { keyWhenHidden = nil }
        let tile = TabTracker.Tile(id: id, pid: record.pid, frame: frame)
        if let successor = tabs.departed(tile, now: scheduler.now), let newcomer = records[successor], newcomer.stage == .held {
            occupy(con, with: newcomer)
            return
        }
        if mayBeTab {
            vacated[id] = con.id
        } else {
            departedHints[id] = leavingHints[id] ?? treeHint(for: con)
            leaveTree(con, window: id)
        }
        scheduleTabDeadline()
    }

    /// A window in the tree was minimized or its app hidden. It will be back, so its container is not
    /// closed but kept as it is until then.
    private func suspend(_ record: WindowRecord, _ reason: SuspendReason) {
        record.stage = .suspended(reason)
        record.isDragged = false
        dragged.remove(record.id)
        cancelGlide(record.id)
        releasedGlideStarts[record.id] = nil
        clearTrailingReassert(record.id)
        guard let con = tree.con(window: record.id) else { return }
        park(con, window: record.id)
    }

    private func park(_ con: Con, window: UInt32) {
        noteLeaving(con, window: window)
        if let kept = treePark(con, place: leavingHints[window]) {
            parked[window] = kept
        } else {
            treeUnmanage(con)
        }
    }

    private func comeBack(_ record: WindowRecord, from reason: SuspendReason? = nil) {
        let place = suspendHints.removeValue(forKey: record.id)
        guard let kept = parked.removeValue(forKey: record.id) else {
            manage(record, hint: place, returning: true)
            return
        }
        let takesFocus = !isStartingUp && agents[record.pid] == nil
            && (reason == .minimized || (kept.place.hadFocus && server.frontPID() == record.pid))
        let geometry = record.facts.isChangingFullscreen ? kept.con.geometry : record.facts.frame
        let adoptFloatingFrame = reason == .minimized && kept.floatingContainer != nil
            && record.facts.frame.width >= 1 && record.facts.frame.height >= 1
        if adoptFloatingFrame, let wrapper = kept.floatingContainer {
            wrapper.rect = FloatingWrapperInsets(con: kept.con, wrapper: wrapper).wrapperRect(for: record.facts.frame)
        }
        guard treeUnpark(kept, record.info, geometry: geometry, focus: takesFocus) != nil else {
            manage(record, hint: kept.place, returning: true)
            return
        }
        record.stage = .managed
        record.deniedFocusAt = nil
        if adoptFloatingFrame {
            ledger.adopt(record.id, record.facts.frame)
        } else {
            ledger.invalidate(record.id)
        }
        if reason == .minimized, takesFocus, tree.focused === kept.con {
            if adoptFloatingFrame {
                if server.frontPID() == record.pid {
                    handledFocus = .some(record.id)
                    pendingFocus = (record.id, scheduler.now)
                } else {
                    unraisedFocus = record.id
                }
            }
            scheduleFocusCheck()
        }
    }

    private func noteLeaving(_ con: Con, window: UInt32) {
        if lastRender?.focusedWindow == window || tree.focused === con {
            focusedWindowWentAway = true
            focusedWindowWentAwayAt = scheduler.now
        }
        if keyWhenHidden == window { keyWhenHidden = nil }
    }

    private func leaveTree(_ con: Con, window: UInt32) {
        noteLeaving(con, window: window)
        treeUnmanage(con)
    }

    func resumeAfterPermission() {
        raisedAbove = nil
        var reacquaint: [WindowRecord] = []
        for record in records.values {
            if record.stage == .describing {
                record.stage = .dormant
                record.describeAttempts = 0
            } else if record.stage == .managed, record.description == nil {
                reacquaint.append(record)
            }
        }
        reacquaintBatch(reacquaint)
        scheduleTabDeadline()
        look()
        scheduleFocusCheck()
    }

    // MARK: Tabs

    func scheduleTabDeadline() {
        tabDeadline?.cancel()
        tabDeadline = nil
        guard let deadline = tabs.nextDeadline else { return }
        tabDeadline = scheduler.after(max(deadline - scheduler.now, 0) + 0.001) { [weak self] in self?.settleTabs() }
    }

    private func settleTabs() {
        guard isRunning, !isPausedForPermission else { return }
        let now = scheduler.now
        for id in tabs.settle(now: now) {
            guard let record = records[id], record.stage == .held else { continue }
            manage(record, hint: nil)
        }
        for id in tabs.expiredDepartures(now: now) {
            departedHints[id] = nil
            // No tab took the container that was kept for one: its window was simply taken off screen.
            if let kept = vacated.removeValue(forKey: id), let con = tree.con(id: kept) {
                leaveTree(con, window: id)
            }
        }
        scheduleTabDeadline()
        scheduleCommit()
    }

    // MARK: Startup

    /// At startup the windows enter the tree together, once every app has said what its windows are.
    func finishStartupIfReady() {
        guard isStartingUp, !records.values.contains(where: { $0.stage == .describing }) else { return }
        finishStartup()
    }

    func finishStartup() {
        guard isStartingUp else { return }
        startupDeadline?.cancel()
        startupDeadline = nil
        // In the order they are on screen: Space by Space, left to right, top to bottom.
        let arrivals = startupArrivals.compactMap { records[$0] }.filter { $0.stage == .held }
        startupArrivals = []
        refreshSpaces()
        let spaces = displaySpaces.flatMap(\.spaces)
        let order = Dictionary(spaces.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        for record in arrivals.sorted(by: { a, b in
            let x = (order[a.facts.spaceID] ?? Int.max, a.facts.frame.minX, a.facts.frame.minY, a.id)
            let y = (order[b.facts.spaceID] ?? Int.max, b.facts.frame.minX, b.facts.frame.minY, b.id)
            return x < y
        }) {
            manage(record, hint: nil)
        }
        showImportedWorkspaces()
        isStartingUp = false
        importWorkspaces = [:]
        // Focus is on a window, not on the workspace around it; which window is macOS's to say, in a moment.
        if let workspace = tree.focusedWorkspace, tree.focused === workspace, !workspace.focusOrder.isEmpty {
            treeActivate(workspace.descendFocused())
        }
        adoptsNextFocus = true
        scheduleFocusCheck()
        scheduleCommit()
    }

    /// The output whose display has a Space.
    private func outputName(forSpace space: UInt64) -> String? {
        guard let key = displaySpaces.first(where: { $0.spaces.contains { $0.id == space } })?.display else { return nil }
        return tree.outputs.first { $0.output.map { spaceKeys[$0.uuid] == key } ?? false }?.name
    }

    /// After an import, each display shows the workspace made from the Space it shows, so that ring starting
    /// changes nothing about what is on screen. The display with the front app's windows comes last and keeps
    /// focus.
    private func showImportedWorkspaces() {
        guard !importWorkspaces.isEmpty else { return }
        let front = server.frontPID()
        let frontSpaces = Set(records.values.filter { $0.pid == front && $0.stage == .managed }.map(\.facts.spaceID))
        let all = displaySpaces
        let shown = all.filter { !frontSpaces.contains($0.shown) } + all.filter { frontSpaces.contains($0.shown) }
        for display in shown {
            guard let name = importWorkspaces[display.shown],
                  let output = tree.outputs.first(where: { $0.output.map { spaceKeys[$0.uuid] == display.display } ?? false }) else { continue }
            treeShowWorkspace(name, on: output)
        }
    }
}
