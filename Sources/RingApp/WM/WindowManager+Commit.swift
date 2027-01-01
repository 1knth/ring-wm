import CoreGraphics
import RingLang
import RingModel
import RingPolicy
import RingRender
import RingTrace
import RingTree
import Foundation

extension WindowManager {
    func commit() {
        commitScheduled = false
        // While Mission Control is up, windows are not where they seem to be; the commit runs when it closes.
        guard isRunning, !isPausedForPermission, !isMissionControlActive, !isEvacuatingAgentDisplay else { return }
        Trace.mark("queue")
        let result = render(tree)
        lastRender = result
        Trace.mark("render")
        noteKeyWindowHidden(result)
        let activeAgentDisplay = server.agentDisplay
        let skipParkingPIDs: Set<Int32>
        if usesSpaces {
            deferredHidePIDs.removeAll()
            clearHideVerification()
            if !ringHiddenPIDs.isEmpty { unhideRingHiddenPIDs() }
            skipParkingPIDs = []
        } else {
            if !hideRefusedPIDs.isEmpty {
                var managedPIDs: Set<Int32> = []
                var visiblePIDs: Set<Int32> = []
                for placement in result.windows {
                    guard let record = records[placement.window], record.stage == .managed else { continue }
                    managedPIDs.insert(record.pid)
                    if placement.isVisible { visiblePIDs.insert(record.pid) }
                }
                hideRefusedPIDs = hideRefusedPIDs.filter { managedPIDs.contains($0) && !visiblePIDs.contains($0) }
            }
            let (toHide, deferred) = ringHiddenCandidates(in: result, activeAgentDisplay: activeAgentDisplay)
            let now = scheduler.now
            let focusedPID = result.focusedWindow.flatMap { records[$0]?.pid }
            let toUnhide = ringHiddenPIDs.subtracting(toHide).subtracting(deferred).sorted { lhs, rhs in
                if lhs == focusedPID { return false }
                if rhs == focusedPID { return true }
                return lhs < rhs
            }
            for pid in toUnhide {
                ringHiddenPIDs.remove(pid)
                beginUnhide(pid, at: now)
            }
            skipParkingPIDs = ringHiddenPIDs.union(toHide).union(deferred)
        }
        place(result, skipParkingPIDs: skipParkingPIDs, activeAgentDisplay: activeAgentDisplay)
        Trace.mark("place")
        applyFocus(result)
        Trace.mark("focus")
        if !usesSpaces {
            hideHiddenApps(in: result, activeAgentDisplay: activeAgentDisplay)
            restoreVisibleAgentStrays()
            hideStrayAgentWindows()
        }
        draw(result, activeAgentDisplay: activeAgentDisplay)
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
        scheduleAgentDisplayTeardownIfIdle()
        Trace.end()
    }

    // MARK: Spaces and frames

    private func place(_ result: RenderResult, skipParkingPIDs: Set<Int32>, activeAgentDisplay: AgentDisplayInfo?) {
        var screens: [String: ScreenArea] = [:]
        for output in result.outputs {
            screens[output.uuid] = ScreenArea(frame: output.frame, visibleFrame: output.visibleFrame)
        }
        let focusedOutput = tree.focusedOutput?.id
        let front = result.outputs.first { $0.con == focusedOutput } ?? result.outputs.first
        // Windows that belong to no display (the scratchpad) are kept with the focused one's.
        let fallbackKey = front.flatMap { spaceKeys[$0.uuid] }

        // The workspaces on screen, the focused output's first.
        let ordered = (front.map { [$0] } ?? []) + result.outputs.filter { $0.con != front?.con }
        let visible = ordered.compactMap(\.workspace)
        if usesSpaces {
            assignSpaces(result)
        }
        let directions = usesSpaces ? stages.directions(visible: visible, displays: displaySpaces) : StageDirections()

        var targets: [WindowTarget] = []
        var spaces: [UInt32: UInt64] = [:]
        var wanted: [UInt32: UInt64] = [:]
        let hostedIndices: [UInt32: Int]
        let hostedCascade: AgentDisplayCascade?
        if let ad = activeAgentDisplay {
            let hostedPlacements = result.windows.filter { placement in
                guard let record = records[placement.window], record.stage == .managed,
                      placement.frame.width >= 1, placement.frame.height >= 1 else { return false }
                return isHostedOnAgentDisplay(placement, record: record, on: ad)
            }
            let cascade = agentDisplayCascade(on: ad, count: hostedPlacements.count)
            hostedCascade = cascade
            let sortedIDs = hostedPlacements.sorted { lhs, rhs in
                let lhsSize = cascade.clampedSize(for: lhs)
                let rhsSize = cascade.clampedSize(for: rhs)
                let lhsArea = lhsSize.width * lhsSize.height
                let rhsArea = rhsSize.width * rhsSize.height
                if lhsArea != rhsArea { return lhsArea < rhsArea }
                return lhs.window < rhs.window
            }.map(\.window)
            hostedIndices = Dictionary(uniqueKeysWithValues: sortedIDs.enumerated().map { ($1, $0) })
        } else {
            hostedIndices = [:]
            hostedCascade = nil
        }
        for placement in result.windows {
            guard let record = records[placement.window], record.stage == .managed,
                  placement.frame.width >= 1, placement.frame.height >= 1 else { continue }
            let cascadeIndex = hostedIndices[placement.window]
            let hosted = cascadeIndex != nil
            if !usesSpaces, !placement.isVisible, !hosted, skipParkingPIDs.contains(record.pid),
               !isOnAgentDisplay(placement.window, server.facts(placement.window) ?? record.facts, on: activeAgentDisplay) {
                continue
            }
            var space: UInt64?
            var targetFrame = placement.frame
            var targetVisible = placement.isVisible
            var targetScreen = placement.outputUUID.flatMap { screens[$0] }
                ?? front.map { ScreenArea(frame: $0.frame, visibleFrame: $0.visibleFrame) }
            if let cascadeIndex, let ad = activeAgentDisplay, let hostedCascade {
                targetFrame = hostedCascade.frame(for: placement, index: cascadeIndex, count: hostedIndices.count)
                targetScreen = ScreenArea(frame: ad.frame, visibleFrame: hostedCascade.usable)
                if usesSpaces, ad.spaceID != 0 {
                    space = ad.spaceID
                } else {
                    targetVisible = true
                }
            } else if usesSpaces, let key = placement.outputUUID.flatMap({ spaceKeys[$0] }) ?? fallbackKey {
                space = stages.space(workspace: placement.workspace, display: key,
                                     shownInWorkspace: placement.isShownInWorkspace,
                                     workspaceVisible: placement.workspace.map(visible.contains) ?? false)
                if record.facts.isChangingFullscreen {
                    let isOnStage = placement.isVisible && stages.owns(record.facts.spaceID) && !dockStages.contains(key)
                    space = isOnStage ? stages.home[key] : record.facts.spaceID
                }
            }
            let currentFrame = actualFrame(of: placement.window) ?? record.facts.frame
            let actualSize = currentFrame.width >= 1 && currentFrame.height >= 1 ? currentFrame.size : nil
            let minSize = (!placement.isFloating && !placement.isFullscreen && !hosted) ? windowMinSizes[placement.window] : nil
            targets.append(WindowTarget(id: placement.window, frame: targetFrame, visible: targetVisible,
                                        space: space, screen: targetScreen, actualSize: actualSize, minSize: minSize))
            spaces[placement.window] = record.facts.spaceID
            wanted[placement.window] = space
        }
        wantedSpaces = wanted
        directAgents()
        let orderedScreens = result.outputs.map { ScreenArea(frame: $0.frame, visibleFrame: $0.visibleFrame) }
        let avoiding = activeAgentDisplay.map { [$0.frame] } ?? []
        let plan = Placement.plan(targets: targets, spaces: spaces, screens: orderedScreens, avoiding: avoiding)
        let previouslyParked = cornerParked
        cornerParked = plan.parked

        // Spaces first: a window that goes off screen leaves at once, and one that comes on screen already has
        // its frame, because hidden workspaces are laid out too.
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
        Trace.mark("stages")
        func displayFrame(containing rect: CGRect) -> CGRect? {
            let center = CGPoint(x: rect.midX, y: rect.midY)
            return orderedScreens.first { $0.frame.contains(center) }?.frame
        }
        var onScreenTargets: Set<UInt32> = []
        var startedGlide = false
        for target in targets {
            guard let record = records[target.id], !record.isDragged, !record.facts.isChangingFullscreen,
                  modifierDrag?.window != target.id, let frame = plan.frames[target.id] else { continue }
            let start = glides[target.id]?.frame ?? ledger.settled(target.id) ?? releasedGlideStarts.removeValue(forKey: target.id)
            let wasOnAgent = activeAgentDisplay.map { isOnAgentDisplay(target.id, server.facts(target.id) ?? record.facts, on: $0) } ?? false
            let sameScreen = start.flatMap { displayFrame(containing: $0) }.map { $0 == displayFrame(containing: frame) } ?? false
            let staysOnScreen = target.visible && hostedIndices[target.id] == nil && !wasOnAgent
                && !plan.parked.contains(target.id) && !previouslyParked.contains(target.id)
                && !ringHiddenPIDs.contains(record.pid) && !isUnhiding(record.pid, at: scheduler.now)
                && (target.space == nil || target.space == spaces[target.id])
            if staysOnScreen { onScreenTargets.insert(target.id) }
            if ledger.want(target.id, frame) {
                clearTrailingReassert(target.id)
                Log.debug("window \(target.id) (\(record.appName)) to \(frame)")
                if let start, staysOnScreen, sameScreen, canGlide(from: start, to: frame) {
                    enqueueGlide(target.id, from: start, to: frame)
                    startedGlide = true
                } else {
                    cancelGlide(target.id)
                    write(frame, to: record)
                }
            } else if !staysOnScreen, glides[target.id] != nil {
                cancelGlide(target.id)
                write(frame, to: record)
            }
        }
        for id in Array(glides.keys) where !onScreenTargets.contains(id) {
            let target = glides[id]?.target
            cancelGlide(id)
            if let record = records[id], skipParkingPIDs.contains(record.pid) || ringHiddenPIDs.contains(record.pid) {
                ledger.invalidate(id)
            } else if let target {
                ledger.failed(id, requested: target)
            }
        }
        releasedGlideStarts.removeAll()
        if startedGlide { startGlideLoopIfNeeded() }
    }

    private func hideHiddenApps(in result: RenderResult, activeAgentDisplay: AgentDisplayInfo?) {
        let (toHide, deferred) = ringHiddenCandidates(in: result, activeAgentDisplay: activeAgentDisplay)
        deferredHidePIDs = deferred
        let now = scheduler.now
        var failed = false
        var addedVerification = false
        for pid in toHide.subtracting(ringHiddenPIDs).sorted() {
            unhidingPIDs[pid] = nil
            if apps.setHidden(true, for: pid) {
                ringHiddenPIDs.insert(pid)
                let deadline = now + Self.hideVerifyDelay
                hideVerifyDeadlines[pid] = deadline
                inFlightHides[pid, default: []].append(deadline)
                addedVerification = true
            } else {
                hideRefusedPIDs.insert(pid)
                failed = true
            }
        }
        if addedVerification { scheduleHideVerification() }
        if failed {
            place(result, skipParkingPIDs: ringHiddenPIDs.union(deferred), activeAgentDisplay: activeAgentDisplay)
        }
    }

    func scheduleHideVerification() {
        hideVerifyTimer?.cancel()
        hideVerifyTimer = nil
        guard isRunning, !isPausedForPermission, let earliest = hideVerifyDeadlines.values.min() else { return }
        let delay = max(earliest - scheduler.now, 0) + 0.01
        hideVerifyTimer = scheduler.after(delay) { [weak self] in
            guard let self else { return }
            self.hideVerifyTimer = nil
            guard self.isRunning, !self.isPausedForPermission, !self.hideVerifyDeadlines.isEmpty else { return }
            self.scheduleSync()
        }
    }

    private func ringHiddenCandidates(in result: RenderResult,
                                      activeAgentDisplay: AgentDisplayInfo?) -> (hide: Set<Int32>, deferred: Set<Int32>) {
        guard !isStartingUp else { return ([], []) }
        var placementsByPID: [Int32: [WindowPlacement]] = [:]
        for placement in result.windows {
            guard let record = records[placement.window], record.stage == .managed,
                  placement.frame.width >= 1, placement.frame.height >= 1 else { continue }
            placementsByPID[record.pid, default: []].append(placement)
        }
        var recordsByPID: [Int32: [WindowRecord]] = [:]
        for record in records.values {
            recordsByPID[record.pid, default: []].append(record)
        }
        let focusedPID = result.focusedWindow.flatMap { records[$0]?.pid }
        let dragPID = modifierDrag.flatMap { records[$0.window]?.pid }
        let desktopPID = server.desktopPID()
        let frontPID = server.frontPID()
        let now = scheduler.now
        let focusInFlight = pendingFocus.map { now - $0.at < FocusPolicy.grace } ?? false
        let borrowedPIDs = Set(borrowedWindows.values.map(\.pid))
        var hide: Set<Int32> = []
        var deferred: Set<Int32> = []
        for (pid, placements) in placementsByPID {
            guard pid > 0, pid != ownPID, pid != desktopPID, agents[pid] == nil,
                  !borrowedPIDs.contains(pid), !hideRefusedPIDs.contains(pid),
                  pid != focusedPID, pid != dragPID,
                  placements.allSatisfy({ !$0.isVisible }) else { continue }
            let placedIDs = Set(placements.map(\.window))
            let eligible = (recordsByPID[pid] ?? []).allSatisfy { record in
                if record.isDragged || record.facts.isChangingFullscreen
                    || dragged.contains(record.id) || held?.contains(record.id) == true {
                    return false
                }
                switch record.stage {
                case .managed:
                    if isOnAgentDisplay(record.id, server.facts(record.id) ?? record.facts, on: activeAgentDisplay) {
                        return false
                    }
                    return placedIDs.contains(record.id)
                case .describing, .held, .suspended(.nativeFullscreen): return false
                case .dormant, .ignored, .suspended: return true
                }
            }
            guard eligible, !hasVisibleUnmanagedWindow(pid: pid) else { continue }
            if (focusCheckScheduled || inFlightFocusPID == pid || focusInFlight || isUnhiding(pid, at: now)) && frontPID == pid {
                deferred.insert(pid)
            } else {
                hide.insert(pid)
            }
        }
        return (hide, deferred)
    }

    func isVisibleUnmanagedWindow(_ facts: ServerFacts) -> Bool {
        let maxLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return facts.exists && facts.isVisible && !facts.isMinimized && !facts.isAppHidden
            && facts.parentID == 0
            && facts.level >= 0 && facts.level <= maxLevel
            && facts.frame.width >= 40 && facts.frame.height >= 40
    }

    private func hasVisibleUnmanagedWindow(pid: Int32) -> Bool {
        server.windows(of: pid).contains { id, facts in
            records[id]?.stage != .managed && isVisibleUnmanagedWindow(facts)
        }
    }

    func write(_ frame: CGRect, to record: WindowRecord, current: CGRect? = nil, glideGeneration: UInt64? = nil) {
        let id = record.id
        apps.setFrame(id, pid: record.pid, to: frame, current: current ?? record.facts.frame) { [weak self] actual in
            guard let self else { return }
            if let actual {
                let liveFacts = self.server.facts(id)
                let live = liveFacts?.frame
                let settled = if let live, !FrameLedger.same(actual, frame), FrameLedger.same(live, frame) {
                    live
                } else {
                    actual
                }
                let isCurrent = self.ledger.requested(id).map { FrameLedger.same($0, frame) } ?? false
                let staleWrite = glideGeneration != nil
                    ? self.glides[id]?.generation != glideGeneration
                    : self.glides[id] != nil
                if !staleWrite {
                    self.ledger.wrote(id, requested: frame, actual: settled)
                }
                if let glideGeneration, self.glides[id]?.generation == glideGeneration {
                    self.glides.removeValue(forKey: id)
                    self.stopGlideLinkIfIdle()
                    self.scheduleCommit()
                }
                if staleWrite { return }
                let activeAgentDisplay = self.usesSpaces ? nil : self.server.agentDisplay
                let wasOnAgentDisplay = self.records[id].map {
                    self.isOnAgentDisplay(id, $0.facts, on: activeAgentDisplay)
                } ?? false
                if isCurrent {
                    self.records[id]?.facts.frame = settled
                }
                if self.isRunning, !self.isPausedForPermission,
                   let current = self.records[id], current.stage == .managed,
                   !current.isDragged, !current.facts.isChangingFullscreen,
                   self.modifierDrag?.window != id {
                    if wasOnAgentDisplay, !self.isOnAgentDisplay(id, current.facts, on: activeAgentDisplay) {
                        self.scheduleCommit()
                    }
                    if isCurrent, self.held?.contains(id) != true, !self.cornerParked.contains(id),
                       liveFacts?.isVisible == true, liveFacts?.isMinimized == false,
                       liveFacts?.isAppHidden == false,
                       !self.ringHiddenPIDs.contains(current.pid),
                       !self.isUnhiding(current.pid, at: self.scheduler.now),
                       let placement = self.lastRender?.placement(of: id),
                       placement.isVisible, !placement.isFloating, !placement.isFullscreen {
                        let observed = CGSize(
                            width: min(actual.width, live?.width ?? actual.width),
                            height: min(actual.height, live?.height ?? actual.height)
                        )
                        if self.recordMinSize(for: id, observed: observed, requested: frame.size) {
                            self.scheduleCommit()
                        }
                    }
                    if let live {
                        if self.ledger.sighted(id, at: live) == .foreign {
                            self.frameChanged(id)
                            return
                        }
                        if self.ledger.reconcile(id, at: live) {
                            self.records[id]?.facts.frame = live
                            self.scheduleCommit()
                            return
                        }
                    }
                }
                if isCurrent, settled != frame {
                    Log.debug("window \(id): asked for \(frame), its app made it \(settled)")
                    self.scheduleCommit()
                }
            } else {
                let staleWrite = glideGeneration != nil
                    ? self.glides[id]?.generation != glideGeneration
                    : self.glides[id] != nil
                if !staleWrite {
                    self.ledger.failed(id, requested: frame)
                }
                if let glideGeneration, self.glides[id]?.generation == glideGeneration {
                    self.cancelGlide(id)
                    self.scheduleCommit()
                }
                Log.debug("window \(id): frame \(frame) could not be written")
            }
        }
    }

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
        scheduleAgentDisplayTeardownIfIdle()
    }

    private func draw(_ result: RenderResult, activeAgentDisplay: AgentDisplayInfo?) {
        let hasBorders = !result.borders.isEmpty || (usesStages && !result.stagedBorders.isEmpty)
        overlays.pinsToSpaces = usesStages
        var borders: [BorderDrawing] = []
        if hasBorders {
            let radius: (UInt32) -> CGFloat = { [weak self] window in
                guard let self, let record = self.records[window] else { return 0 }
                if let radius = record.cornerRadius { return radius }
                if let radius = self.server.cornerRadius(window) {
                    record.cornerRadius = radius
                    return radius
                }
                record.cornerRadiusAttempts += 1
                if record.cornerRadiusAttempts >= 2 { record.cornerRadius = 12 }
                return 12
            }
            borders = Drawings.borders(result, theme: theme, radius: radius)
            if usesStages, !result.stagedBorders.isEmpty {
                var staged: [UInt32: Bool] = [:]
                staged.reserveCapacity(result.windows.count)
                for placement in result.windows {
                    let hosted = records[placement.window].map {
                        isHostedOnAgentDisplay(placement, record: $0, on: activeAgentDisplay)
                    } ?? false
                    staged[placement.window] = !hosted && (placement.workspace.map { stages.stage[$0] != nil } ?? false)
                }
                borders += Drawings.stagedBorders(result, theme: theme, radius: radius).filter { staged[$0.window] == true }
            }
            for index in borders.indices {
                let window = borders[index].window
                if let glide = glides[window] {
                    borders[index].frame = server.facts(window)?.frame ?? glide.frame
                    borders[index].isGliding = true
                } else if let actual = ledger.settled(window) {
                    borders[index].frame = actual
                }
            }
            borders.removeAll { border in
                guard let record = records[border.window] else { return false }
                if record.isDragged || record.facts.isChangingFullscreen { return true }
                guard !usesSpaces else { return false }
                let facts = server.facts(border.window) ?? record.facts
                return facts.isAppHidden || !facts.isVisible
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
        overlays.show(borders: borders, restack: restack)
        if usesStages { placeOverlays() }
    }

    func actualFrame(of window: UInt32) -> CGRect? {
        if modifierDrag?.window == window { return ledger.requested(window) }
        if let record = records[window], record.isDragged { return record.facts.frame }
        return ledger.settled(window)
    }

    func recordMinSize(for id: UInt32, observed: CGSize, requested: CGSize) -> Bool {
        guard observed.width >= 1, observed.height >= 1 else { return false }
        let previous = windowMinSizes[id] ?? .zero
        var next = previous
        if observed.width > requested.width + 2 {
            if previous.width == 0 || abs(observed.width - previous.width) > 1 {
                next.width = observed.width
            }
        } else if previous.width > 0, observed.width < previous.width - 2 {
            next.width = 0
        }
        if observed.height > requested.height + 2 {
            if previous.height == 0 || abs(observed.height - previous.height) > 1 {
                next.height = observed.height
            }
        } else if previous.height > 0, observed.height < previous.height - 2 {
            next.height = 0
        }
        guard next != previous else { return false }
        windowMinSizes[id] = (next.width > 0 || next.height > 0) ? next : nil
        return true
    }

    func relaxMinSize(for id: UInt32, observed size: CGSize) -> Bool {
        guard size.width >= 1, size.height >= 1, var recorded = windowMinSizes[id] else { return false }
        var changed = false
        if recorded.width > 0, size.width < recorded.width - 2 {
            recorded.width = 0
            changed = true
        }
        if recorded.height > 0, size.height < recorded.height - 2 {
            recorded.height = 0
            changed = true
        }
        guard changed else { return false }
        windowMinSizes[id] = (recorded.width > 0 || recorded.height > 0) ? recorded : nil
        return true
    }

    static let overlaySettle: TimeInterval = 0.05
    static let overlayCheckLimit = 6

    private func placeOverlays() {
        let windows = overlays.windows
        let up = Set(windows.map(\.id))
        overlayPlaces = overlayPlaces.filter { up.contains($0.key) }
        let now = scheduler.now
        for fresh in overlays.takeFreshWindows() { overlayPlaces[fresh] = OverlayPlace(space: nil, readAfter: now + Self.overlaySettle) }
        var moves: [UInt64: [UInt32]] = [:]
        var look: TimeInterval?
        for window in windows {
            guard let wanted = wantedSpaces[window.target] else { continue }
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
                if let wanted = wantedSpaces[window.target], let space = overlayPlaces[window.id]?.space, space != wanted {
                    return true
                }
            }
        }
        return changed
    }

    // MARK: Frames that changed without ring

    func frameChanged(_ id: UInt32) {
        guard isRunning, !isPausedForPermission, let record = records[id], let facts = server.facts(id) else { return }
        let frame = facts.frame
        let activeAgentDisplay = usesSpaces ? nil : server.agentDisplay
        let wasOnAgentDisplay = isOnAgentDisplay(id, record.facts, on: activeAgentDisplay)
        record.facts.frame = frame
        guard record.stage == .managed, !facts.isChangingFullscreen, !isMissionControlActive,
              modifierDrag?.window != id else { return }
        if wasOnAgentDisplay, !isOnAgentDisplay(id, record.facts, on: activeAgentDisplay) {
            scheduleCommit()
        }
        if facts.isVisible, !facts.isMinimized, !facts.isAppHidden, !cornerParked.contains(id),
           relaxMinSize(for: id, observed: frame.size) {
            scheduleCommit()
        }
        if let glide = glides[id], !glide.matchesSent(frame.origin) {
            checkHold()
            if held?.contains(id) == true {
                clearTrailingReassert(id)
                cancelGlide(id)
                ledger.invalidate(id)
                record.isDragged = true
                dragged.insert(id)
                overlays.follow(id, to: frame)
                return
            }
        }
        switch ledger.sighted(id, at: frame) {
        case .expected:
            if ledger.reconcile(id, at: frame) { scheduleCommit() }
            return
        case .inFlight:
            return
        case .foreign:
            break
        }
        let wasDragging = dragged.contains(id) || held?.contains(id) == true
        checkHold()
        if held?.contains(id) == true {
            clearTrailingReassert(id)
            record.isDragged = true
            dragged.insert(id)
            overlays.follow(id, to: frame)
        } else if !wasDragging {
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
            let live = glides[placement.window] != nil ? server.facts(placement.window)?.frame : nil
            let frame = live ?? (record.facts.frame.isEmpty ? placement.frame : record.facts.frame)
            let reach = frame.insetBy(dx: -Self.grabMargin, dy: -Self.grabMargin)
            if reach.contains(point) { found.insert(placement.window) }
        }
        return found
    }

    func checkHold(pressedAt press: CGPoint? = nil, releasedAt release: CGPoint? = nil) {
        if let press {
            if !dragged.isEmpty { finishDrags(at: nil) }
            held = grabbable(at: press)
            return
        }
        let releasePoint: CGPoint? = release ?? (server.isLeftMouseDown ? nil : server.cursor)
        if let releasePoint {
            for id in held ?? [] where !dragged.contains(id) {
                guard let record = records[id], record.stage == .managed,
                      let live = server.facts(id)?.frame else { continue }
                let movedOffGlide = glides[id].map { !$0.matchesSent(live.origin) } ?? false
                guard ledger.sighted(id, at: live) == .foreign || movedOffGlide else { continue }
                clearTrailingReassert(id)
                if movedOffGlide {
                    cancelGlide(id)
                    ledger.invalidate(id)
                }
                record.isDragged = true
                dragged.insert(id)
            }
            let wasHeld = held != nil
            held = nil
            if wasHeld || !dragged.isEmpty { finishDrags(at: releasePoint) }
            return
        }
        if held == nil {
            held = grabbable(at: server.cursor)
        }
    }

    static let trailingReassertDelay: TimeInterval = 0.25

    func clearTrailingReassert(_ id: UInt32) {
        trailingReasserts.removeValue(forKey: id)?.cancel()
        trailingRejected[id] = nil
    }

    private func canAdoptFloating(_ con: Con, window id: UInt32) -> Bool {
        con.isInsideFloating && !cornerParked.contains(id) && !isHostedOnAgentDisplay(id, on: server.agentDisplay)
            && (usesSpaces || lastRender?.placement(of: id)?.isVisible == true)
    }

    private func movedByItself(_ record: WindowRecord, to frame: CGRect) {
        guard let con = tree.con(window: record.id) else { return }
        if canAdoptFloating(con, window: record.id) {
            clearTrailingReassert(record.id)
            floatingWindow(con, record, movedTo: frame)
        } else if ledger.reassert(record.id, foreign: frame, now: scheduler.now), let wanted = ledger.requested(record.id) {
            clearTrailingReassert(record.id)
            Log.debug("window \(record.id) was moved to \(frame) without ring; putting it back at \(wanted)")
            write(wanted, to: record)
        } else {
            Log.debug("window \(record.id) keeps being moved to \(frame) by something else; leaving it there")
            scheduleCommit()
            if let rejected = trailingRejected[record.id], FrameLedger.same(rejected, frame) { return }
            trailingReasserts.removeValue(forKey: record.id)?.cancel()
            let id = record.id
            trailingReasserts[id] = scheduler.after(Self.trailingReassertDelay) { [weak self] in
                self?.runTrailingReassert(id)
            }
        }
    }

    private func runTrailingReassert(_ id: UInt32) {
        trailingReasserts.removeValue(forKey: id)
        guard isRunning, !isPausedForPermission, !isMissionControlActive,
              let record = records[id], record.stage == .managed,
              !record.isDragged, !record.facts.isChangingFullscreen,
              modifierDrag?.window != id, held?.contains(id) != true,
              let con = tree.con(window: id), !canAdoptFloating(con, window: id),
              let live = server.facts(id)?.frame,
              let wanted = ledger.requested(id) else { return }
        if FrameLedger.same(live, wanted) {
            trailingRejected[id] = nil
            record.facts.frame = live
            if ledger.reconcile(id, at: live) { scheduleCommit() }
            return
        }
        trailingRejected[id] = live
        ledger.retry(id, now: scheduler.now)
        write(wanted, to: record)
    }

    struct FloatingWrapperInsets {
        let left: CGFloat
        let top: CGFloat
        let extraWidth: CGFloat
        let extraHeight: CGFloat

        init(con: Con, wrapper: Con) {
            let old = con.windowRect
            left = old.isEmpty ? 0 : old.minX - wrapper.rect.minX
            top = old.isEmpty ? 0 : old.minY - wrapper.rect.minY
            extraWidth = old.isEmpty ? 0 : wrapper.rect.width - old.width
            extraHeight = old.isEmpty ? 0 : wrapper.rect.height - old.height
        }

        func wrapperRect(for frame: CGRect) -> CGRect {
            CGRect(
                x: frame.minX - left,
                y: frame.minY - top,
                width: frame.width + extraWidth,
                height: frame.height + extraHeight
            )
        }

        func windowRect(in wrapperRect: CGRect) -> CGRect {
            CGRect(
                x: wrapperRect.minX + left,
                y: wrapperRect.minY + top,
                width: max(0, wrapperRect.width - extraWidth),
                height: max(0, wrapperRect.height - extraHeight)
            )
        }
    }

    private func floatingWindow(_ con: Con, _ record: WindowRecord, movedTo frame: CGRect, adopt: Bool = true) {
        guard let wrapper = con.floatingWrapper else { return }
        let insets = FloatingWrapperInsets(con: con, wrapper: wrapper)
        treeFloatingMoved(wrapper, to: insets.wrapperRect(for: frame))
        con.windowRect = insets.windowRect(in: wrapper.rect)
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
        var resizedTiled = false
        if config.tilingDrag.contains(.titlebar), let point,
           let output = lastRender?.output(at: point), output.con != con.outputCon?.id {
            drop(con, at: point)
        } else if abs(frame.width - reference.width) > 2 || abs(frame.height - reference.height) > 2 {
            treeResizeTiled(con, toWindowFrame: frame)
            resizedTiled = true
        } else if config.tilingDrag.contains(.titlebar), let point {
            drop(con, at: point)
        }
        if !resizedTiled { releasedGlideStarts[record.id] = frame }
        ledger.invalidate(record.id)
        scheduleCommit()
    }

    private func drop(_ con: Con, at point: CGPoint) {
        guard let result = lastRender else { return }
        if let placement = result.window(at: point), let target = tree.con(id: placement.con),
           !target.isInsideFloating, target !== con, !target.isDescendant(of: con) {
            let frame = placement.frame
            let x = (point.x - frame.minX) / max(frame.width, 1), y = (point.y - frame.minY) / max(frame.height, 1)
            let side: Direction?
            if x < 0.3 { side = .left } else if x > 0.7 { side = .right } else if y < 0.3 { side = .up } else if y > 0.7 { side = .down } else { side = nil }
            treeDrop(con, onto: target, side: side)
        } else if let id = result.workspace(at: point), let workspace = tree.con(id: id),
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
        clearTrailingReassert(placement.window)
        cancelGlide(placement.window)
        let original = server.facts(placement.window)?.frame ?? record.facts.frame
        record.facts.frame = original
        modifierDrag = ModifierDrag(window: placement.window, kind: kind, start: point, original: original)
        if let con = tree.con(id: placement.con) {
            treeActivate(con)
            scheduleCommit()
        }
    }

    func modifierDragMoved(to point: CGPoint) {
        guard !isPausedForPermission, let drag = modifierDrag, let record = records[drag.window], record.stage == .managed else { return }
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
        overlays.follow(drag.window, to: frame)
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
            releasedGlideStarts[drag.window] = server.facts(drag.window)?.frame ?? record.facts.frame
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
        case .window(_, let window):
            if let top = server.window(at: point), top != window { return nil }
            return result.placement(of: window)?.frame.contains(point) == true ? .content : .border
        case nil:
            return server.window(at: point) == nil ? .root : nil
        }
    }

    func pointerMoved(to point: CGPoint) {
        guard config.focusFollowsMouse, !server.isLeftMouseDown, modifierDrag == nil,
              let placement = managedWindow(at: point), placement.window != lastRender?.focusedWindow,
              let con = tree.con(id: placement.con) else { return }
        keepsPointer = true
        treeActivate(con)
        scheduleCommit()
    }
}

struct ModifierDrag {
    var window: UInt32
    var kind: DragKind
    var start: CGPoint
    var original: CGRect
}
