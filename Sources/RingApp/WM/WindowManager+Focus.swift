import CoreGraphics
import RingLang
import RingModel
import RingPolicy
import RingRender
import RingTree
import Foundation

// Focus. The tree says which window has it; macOS has its own idea. A commit asks macOS to focus the tree's
// window when the tree's choice changed. A focus check reads what macOS has focused and puts the difference to
// `FocusPolicy`, which says whether the tree follows macOS or macOS is put back.

extension WindowManager {
    // MARK: From the tree to macOS

    func applyFocus(_ result: RenderResult) {
        let wanted = result.focusedWindow
        defer {
            mustApplyFocus = false
            unraisedFocus = nil
            movePointerAlong(result)
        }
        // While the open windows are still being taken in, and right after, the window the user is in is not
        // known yet. Until macOS has said, nothing is focused on the tree's say-so: an empty tree at startup
        // must not send the keyboard to the desktop.
        if isStartingUp || adoptsNextFocus { return }
        // A display that shows a full-screen app has none of its workspace on screen. The keyboard is that
        // app's until the display comes back.
        let focusedKey = tree.focusedOutput?.output.flatMap { spaceKeys[$0.uuid] }
        if let focusedKey, displaySpaces.first(where: { $0.display == focusedKey })?.showsFullscreen == true { return }
        let (overlapSiblings, overlapPeers): ([UInt32], Set<UInt32>)
        if let wanted, let placement = result.placement(of: wanted) {
            (overlapSiblings, overlapPeers) = overlapGroup(for: wanted, placement: placement, in: result)
        } else {
            (overlapSiblings, overlapPeers) = ([], [])
        }
        if overlapPeers.isEmpty { raisedAbove = nil }
        func siblingsToRaise() -> [UInt32] {
            guard !overlapSiblings.isEmpty else { return [] }
            if !mustApplyFocus, let prev = raisedAbove, overlapPeers.isSubset(of: prev.peers) {
                let alreadyRaised = Set([prev.window] + prev.siblings)
                return overlapSiblings.filter { !alreadyRaised.contains($0) }
            }
            return overlapSiblings
        }
        func raiseSiblings(_ siblings: [UInt32]) {
            for sibling in siblings {
                guard let siblingRecord = records[sibling] else { continue }
                server.focus(sibling, pid: siblingRecord.pid, raise: true, previous: nil)
                apps.raise(sibling, pid: siblingRecord.pid) { [weak self] in self?.overlays.restack(sibling) }
                overlays.restack(sibling)
            }
        }
        func raiseOverlappingIfNeeded(_ window: UInt32) {
            guard !overlapPeers.isEmpty, unraisedFocus != window,
                  raisedAbove?.window != window || raisedAbove?.siblings != overlapSiblings || raisedAbove?.peers != overlapPeers,
                  let record = records[window],
                  server.frontPID() == record.pid, !focusCheckScheduled, inFlightFocusPID == nil else { return }
            let pendingSiblings = siblingsToRaise()
            if !pendingSiblings.isEmpty {
                pendingFocus = (window, scheduler.now)
                raiseSiblings(pendingSiblings)
            }
            server.focus(window, pid: record.pid, raise: true, previous: nil)
            apps.raise(window, pid: record.pid) { [weak self] in self?.overlays.restack(window) }
            overlays.restack(window)
            raisedAbove = (window, overlapSiblings, overlapPeers)
        }
        if !mustApplyFocus {
            // Only when the tree's choice is new. A commit for a title or a layout change must not take the
            // keyboard back from a menu, Spotlight or a panel that has it for the moment.
            if case .some(let handled) = handledFocus, handled == wanted {
                if let wanted, observedFocus == .visible(wanted) { raiseOverlappingIfNeeded(wanted) }
                return
            }
            handledFocus = .some(wanted)
            reassertions = 0
            // macOS is there already: the tree followed it.
            if let wanted, observedFocus == .visible(wanted) {
                raiseOverlappingIfNeeded(wanted)
                return
            }
            if wanted == nil, observedFocus == .desktop { return }
        }
        handledFocus = .some(wanted)
        pendingFocus = (wanted, scheduler.now)
        Log.debug("focus \(wanted.map(String.init) ?? "the desktop")")
        guard let wanted else {
            // An empty workspace: the keyboard goes to the desktop, so that nothing typed reaches a window that
            // is not on screen.
            let focused = tree.focusedOutput?.id
            let output = result.outputs.first { $0.con == focused } ?? result.outputs.first
            server.focusDesktop(ofScreen: output?.frame ?? .zero)
            noteFront(server.desktopPID(), on: output?.uuid)
            return
        }
        guard let record = records[wanted], let placement = result.placement(of: wanted) else { return }
        noteFront(record.pid, on: placement.outputUUID)
        let raise = (placement.isFloating || placement.isFullscreen || !overlapPeers.isEmpty) && unraisedFocus != wanted
        if raise {
            raiseSiblings(siblingsToRaise())
        }
        // Within one app the window that is key now is told it lost the keyboard, hidden or not.
        var previous: UInt32?
        switch observedFocus {
        case .visible(let key), .hidden(let key): previous = records[key]?.pid == record.pid && key != wanted ? key : nil
        case .unmanaged, .desktop: break
        }
        server.focus(wanted, pid: record.pid, raise: raise, previous: previous)
        // Where a window cannot be made key by itself, raising it within its app is what makes it the key one.
        if raise || !server.capabilities.focus {
            apps.raise(wanted, pid: record.pid) { [weak self] in self?.overlays.restack(wanted) }
            overlays.restack(wanted)
            if raise, !overlapPeers.isEmpty { raisedAbove = (wanted, overlapSiblings, overlapPeers) }
        }
    }

    func noteVisiblePIDUnhidden(_ pid: Int32, in render: RenderResult) -> Bool {
        var affected = false
        let focused = render.focusedWindow
        let focusedPlacement = focused.flatMap { render.placement(of: $0) }
        var checkedOverlap = false
        var focusedHasOverlap = false
        for placement in render.windows where placement.isVisible {
            guard let record = records[placement.window], record.stage == .managed, record.pid == pid else { continue }
            affected = true
            if let workspace = placement.workspace { drawnStacking[workspace] = nil }
            if let focused, let focusedPlacement, placement.window != focused,
               placement.workspace == focusedPlacement.workspace {
                if !checkedOverlap {
                    checkedOverlap = true
                    focusedHasOverlap = !overlapGroup(for: focused, placement: focusedPlacement, in: render).peers.isEmpty
                }
                if focusedHasOverlap {
                    raisedAbove = nil
                    if observedFocus != .visible(focused) { mustApplyFocus = true }
                }
            }
        }
        return affected
    }

    private func overlapGroup(for window: UInt32, placement: WindowPlacement, in result: RenderResult) -> (siblings: [UInt32], peers: Set<UInt32>) {
        guard !placement.isFloating, !placement.isFullscreen else { return ([], []) }
        var peers = overlappingVisibleTiled(window, placement: placement, in: result)
        guard let con = tree.con(window: window) else { return ([], peers) }

        var accordionChildren: [Con] = []
        var node = con
        while let parent = node.parent, parent.kind == .con || parent.kind == .workspace {
            if parent.layout == .accordion {
                accordionChildren.append(node)
            }
            if parent.kind == .workspace { break }
            node = parent
        }
        guard !accordionChildren.isEmpty else { return ([], peers) }

        var siblings: [UInt32] = []
        var seenSiblings: Set<UInt32> = [window]
        for branch in accordionChildren.reversed() {
            let leaves = branch.windowLeaves.compactMap { $0.window?.id }
            let branchWindows = Set(leaves)
            for leaf in leaves where !seenSiblings.contains(leaf) {
                guard let leafPlacement = result.placement(of: leaf),
                      leafPlacement.isVisible, !leafPlacement.isFloating, !leafPlacement.isFullscreen,
                      leafPlacement.workspace == placement.workspace else { continue }
                let outsidePeers = overlappingVisibleTiled(leaf, placement: leafPlacement, in: result)
                    .subtracting(branchWindows)
                guard !outsidePeers.isEmpty else { continue }
                seenSiblings.insert(leaf)
                siblings.append(leaf)
                peers.formUnion(outsidePeers)
            }
        }
        return (siblings, peers)
    }

    func overlappingVisibleTiled(_ window: UInt32, placement: WindowPlacement, in result: RenderResult) -> Set<UInt32> {
        guard !placement.isFloating, !placement.isFullscreen else { return [] }
        let wantedFrame = actualFrame(of: window) ?? placement.frame
        var peers: Set<UInt32> = []
        for other in result.windows where other.window != window {
            if other.isVisible, !other.isFloating, !other.isFullscreen, other.workspace == placement.workspace {
                let otherFrame = actualFrame(of: other.window) ?? records[other.window]?.facts.frame ?? other.frame
                let actualOverlap = wantedFrame.intersection(otherFrame)
                let plannedOverlap = placement.frame.intersection(other.frame)
                if (!actualOverlap.isNull && actualOverlap.width > 1 && actualOverlap.height > 1)
                    || (!plannedOverlap.isNull && plannedOverlap.width > 1 && plannedOverlap.height > 1) {
                    peers.insert(other.window)
                }
            } else if cornerParked.contains(other.window) {
                let otherFrame = actualFrame(of: other.window) ?? ledger.requested(other.window)
                    ?? records[other.window]?.facts.frame ?? other.frame
                let overlap = wantedFrame.intersection(otherFrame)
                if !overlap.isNull && overlap.width > 0 && overlap.height > 0 {
                    peers.insert(other.window)
                }
            }
        }
        return peers
    }

    private func noteFront(_ pid: Int32, on outputUUID: String?) {
        guard usesStages, pid > 0, let key = outputUUID.flatMap({ spaceKeys[$0] }),
              let home = stages.home[key] else { return }
        server.setFrontApp(pid, ofSpace: home)
    }

    /// The window macOS has key went off screen with its workspace. macOS keeps it key until something else is
    /// focused; that is remembered so it is not taken for an app asking for attention.
    func noteKeyWindowHidden(_ result: RenderResult) {
        guard case .visible(let window) = observedFocus, result.placement(of: window)?.isVisible != true else { return }
        if records[window]?.stage == .managed {
            keyWhenHidden = window
            observedFocus = .hidden(window)
        } else {
            observedFocus = .unmanaged
        }
    }

    /// `mouse_warping output`: when a command moves focus to another display, the pointer goes along.
    private func movePointerAlong(_ result: RenderResult) {
        let output = tree.focusedOutput?.id
        defer {
            lastFocusedOutput = output
            keepsPointer = false
        }
        guard config.mouseWarping == .output, !keepsPointer, let output, let last = lastFocusedOutput, output != last,
              let layout = result.output(output), !layout.frame.contains(server.cursor) else { return }
        let target = result.focusedWindow.flatMap { result.placement(of: $0)?.frame } ?? layout.workspaceRect
        server.warpCursor(to: CGPoint(x: target.midX, y: target.midY))
    }

    // MARK: From macOS to the tree

    func checkFocus() {
        focusCheckScheduled = false
        guard isRunning, !isPausedForPermission, !isStartingUp, !isMissionControlActive else { return }
        focusRecheck?.cancel()
        focusRecheck = nil
        let front = server.frontPID()
        focusGeneration += 1
        let generation = focusGeneration
        guard front != 0, front != ownPID else {
            inFlightFocusPID = nil
            observed(.unmanaged)
            return
        }
        inFlightFocusPID = front
        apps.focusedWindow(pid: front) { [weak self] window in
            guard let self else { return }
            if generation == self.focusGeneration { self.inFlightFocusPID = nil }
            guard self.isRunning, !self.isPausedForPermission, generation == self.focusGeneration, self.server.frontPID() == front else { return }
            self.observed(self.classify(front: front, window: window))
        }
    }

    func observedFocusFromEvent(front: Int32, window: UInt32) {
        focusCheckScheduled = false
        focusRecheck?.cancel()
        focusRecheck = nil
        inFlightFocusPID = nil
        focusGeneration += 1
        observed(classify(front: front, window: window))
    }

    private func classify(front: Int32, window: UInt32?) -> ObservedFocus {
        guard let window, window != 0 else { return front == server.desktopPID() ? .desktop : .unmanaged }
        guard let record = records[window], record.stage == .managed else { return .unmanaged }
        return lastRender?.placement(of: window)?.isVisible == true ? .visible(window) : .hidden(window)
    }

    private var activationPolicy: ActivationPolicy {
        switch config.focusOnWindowActivation {
        case .smart: return .smart
        case .urgent: return .urgent
        case .focus: return .focus
        case .none: return .none
        }
    }

    private func observed(_ focus: ObservedFocus) {
        if focus != observedFocus { Log.debug("macOS has focus on \(focus)") }
        observedFocus = focus
        if adoptsNextFocus {
            // The first look after startup: the tree takes over where the user is.
            adoptsNextFocus = false
            switch focus {
            case .visible(let window), .hidden(let window):
                guard let con = tree.con(window: window) else { break }
                focusSettled()
                keepsPointer = true
                treeActivate(con)
                scheduleCommit()
                return
            case .unmanaged, .desktop:
                // Something ring does not manage has the keyboard. It keeps it until a command says otherwise.
                handledFocus = .some(lastRender?.focusedWindow)
            }
        }
        let wanted = lastRender?.focusedWindow
        let pendingAge = pendingFocus.map { scheduler.now - $0.at } ?? 0
        let requestInFlight = pendingFocus != nil && pendingAge < FocusPolicy.grace

        if let wanted, focus != .visible(wanted),
           server.facts(wanted).map({ presence(of: $0, record: records[wanted]) != .present }) ?? true {
            scheduleSync()
            return
        }

        if let wanted, focus != .visible(wanted),
           let pid = records[wanted]?.pid, let grace = unhidingPIDs[pid], scheduler.now < grace.deadline {
            let stillHidden = server.facts(wanted).map { $0.isAppHidden || !$0.isVisible } ?? true
            if stillHidden {
                recheckFocus(after: FocusPolicy.grace)
                return
            }
            if pendingFocus?.window == wanted {
                if scheduler.now >= grace.earliestClear {
                    scheduleSync()
                    recheckFocus(after: FocusPolicy.grace)
                } else {
                    recheckFocus(after: max(grace.earliestClear - scheduler.now, FocusPolicy.grace - pendingAge))
                }
                return
            }
        }

        let front = server.frontPID()
        if focus == .unmanaged, let grace = unhidingPIDs[front], scheduler.now < grace.deadline,
           records.values.contains(where: { $0.pid == front && $0.stage == .managed }) {
            recheckFocus(after: FocusPolicy.grace)
            return
        }

        if case .hidden(let window) = focus, window == keyWhenHidden {
            // Still the window ring hid, not an activation. The request made for its successor gets its time,
            // then focus is put where the tree wants it.
            if requestInFlight {
                recheckFocus(after: FocusPolicy.grace - pendingAge)
            } else {
                reassert()
            }
            return
        }
        if focus == .unmanaged, let wanted, pendingFocus?.window == wanted,
           records[wanted]?.pid == server.frontPID() {
            if requestInFlight {
                recheckFocus(after: FocusPolicy.grace - pendingAge)
            } else {
                reassert()
            }
            return
        }
        if case .hidden = focus {} else { keyWhenHidden = nil }

        // An agent's app made itself the front app while its window is out of sight. Nobody at the keyboard
        // asked for that, whatever they were pressing at the time: no workspace switch and no urgency mark,
        // the keyboard goes back where the tree has it.
        if isAgentInFrontOutOfSight(focus) {
            if requestInFlight {
                recheckFocus(after: FocusPolicy.grace - pendingAge)
            } else {
                reassert()
            }
            return
        }

        // A window that a `no_focus` rule kept from taking focus was given the keyboard by macOS all the same,
        // as every newly opened window is. Shortly after it opened, and unless the user clicked, that is undone.
        if case .visible(let window) = focus, window != wanted, let record = records[window], let denied = record.deniedFocusAt {
            if scheduler.now - denied < 2, !input.mousePressed(since: denied) {
                if requestInFlight {
                    recheckFocus(after: FocusPolicy.grace - pendingAge)
                } else {
                    reassert()
                }
                return
            }
            record.deniedFocusAt = nil
        }

        // A click after the focused window went away is the user choosing, not macOS picking a successor.
        let wentAway = focusedWindowWentAway && !input.mousePressed(since: focusedWindowWentAwayAt)
        let activatedUnhide: Bool
        if let pending = pendingUserActivation {
            if scheduler.now >= pending.deadline || (front != 0 && front != pending.pid) {
                pendingUserActivation = nil
                activatedUnhide = false
            } else {
                activatedUnhide = pending.pid == front
            }
        } else {
            activatedUnhide = false
        }
        let situation = FocusSituation(observed: focus, wanted: wanted,
                                       pending: pendingFocus.map { $0.window ?? 0 }, pendingAge: pendingAge,
                                       previousFocusGone: wentAway, userActed: input.userActedRecently || activatedUnhide,
                                       policy: activationPolicy)
        switch FocusPolicy.decide(situation) {
        case .nothing:
            let agrees: Bool
            switch focus {
            case .visible(let window): agrees = window == wanted
            case .desktop: agrees = wanted == nil
            case .hidden, .unmanaged: agrees = false
            }
            if agrees {
                focusSettled()
                if case .visible(let window) = focus,
                   let render = lastRender, let placement = render.placement(of: window) {
                    let group = overlapGroup(for: window, placement: placement, in: render)
                    if !group.peers.isEmpty,
                       raisedAbove?.window != window || raisedAbove?.siblings != group.siblings || raisedAbove?.peers != group.peers {
                        scheduleCommit()
                    }
                }
            }
        case .wait:
            recheckFocus(after: FocusPolicy.grace - pendingAge)
        case .adopt(let window), .follow(let window):
            guard let con = tree.con(window: window) else { return }
            focusSettled()
            keepsPointer = true
            treeActivate(con)
            scheduleCommit()
        case .reassert:
            reassert()
        case .markUrgent(let window, _):
            if let con = tree.con(window: window) { treeSetUrgent(con, true) }
            reassert()
        }
    }

    private func isAgentInFrontOutOfSight(_ focus: ObservedFocus) -> Bool {
        let front = server.frontPID()
        guard agents[front] != nil else { return false }
        switch focus {
        case .visible, .desktop: return false
        case .hidden: return true
        case .unmanaged: return !server.windows(of: front).contains { isInSight($0.key, $0.value) }
        }
    }

    private func focusSettled() {
        pendingFocus = nil
        focusedWindowWentAway = false
        reassertions = 0
        pendingUserActivation = nil
        if !deferredHidePIDs.isEmpty {
            deferredHidePIDs.removeAll()
            scheduleCommit()
        }
    }

    private func reassert() {
        guard reassertions < 3 else {
            pendingFocus = nil
            focusedWindowWentAway = false
            pendingUserActivation = nil
            if !deferredHidePIDs.isEmpty {
                deferredHidePIDs.removeAll()
                scheduleCommit()
            }
            return
        }
        reassertions += 1
        mustApplyFocus = true
        scheduleCommit()
        recheckFocus(after: FocusPolicy.grace)
    }

    private func recheckFocus(after delay: TimeInterval) {
        focusRecheck?.cancel()
        focusRecheck = scheduler.after(max(delay, 0) + 0.01) { [weak self] in self?.scheduleFocusCheck() }
    }
}
