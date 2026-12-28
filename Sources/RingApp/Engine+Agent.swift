import CoreGraphics
import RingInput
import RingLang
import RingModel
import Foundation

private typealias TargetWindow = (id: UInt32, pid: Int32)

final class KeyboardWait {
    private var settled = false
    var poll: ScheduledWork?
    var deadline: ScheduledWork?
    private var completion: ((String?) -> Void)?

    init(completion: @escaping (String?) -> Void) {
        self.completion = completion
    }

    var isSettled: Bool { settled }

    func finish(_ error: String?) {
        guard !settled else { return }
        settled = true
        poll?.cancel()
        poll = nil
        deadline?.cancel()
        deadline = nil
        let done = completion
        completion = nil
        done?(error)
    }
}

final class PendingAgentLaunch {
    let slot: String?
    let requestedAt: TimeInterval
    let knownPIDs: Set<Int32>
    var cancelled = false
    var handoverWork: ScheduledWork?
    private var completion: ((CommandOutcome) -> Void)?

    init(slot: String?, requestedAt: TimeInterval, knownPIDs: Set<Int32>,
         completion: @escaping (CommandOutcome) -> Void) {
        self.slot = slot
        self.requestedAt = requestedAt
        self.knownPIDs = knownPIDs
        self.completion = completion
    }

    func finish(_ outcome: CommandOutcome) {
        handoverWork?.cancel()
        handoverWork = nil
        let done = completion
        completion = nil
        done?(outcome)
    }
}

struct AgentClosingOperation {
    let target: AgentReleaseTarget
    let pids: Set<Int32>
    let windows: Set<UInt32>
}

extension Engine {
    func agent(_ command: AgentCommand, targets: [Con]?) -> CommandOutcome {
        switch command {
        case .launch(let app, let arguments, let slot):
            return launchForAgent(app, arguments, slot: slot)
        case .windows(let filter):
            wm.forgetEndedAgents()
            let pids: [Int32]
            let borrowedIDs: [UInt32]
            switch filter {
            case .all:
                pids = wm.agents.keys.sorted()
                borrowedIDs = Array(wm.borrowedWindows.keys)
            case .pid(let asked):
                guard let pid = Int32(exactly: asked), pid > 0 else {
                    return .failed("invalid pid \(asked)")
                }
                pids = [pid]
                borrowedIDs = []
            case .slot(let slot):
                pids = wm.agents.compactMap { $0.value.slot == slot ? $0.key : nil }.sorted()
                borrowedIDs = wm.borrowedWindows.compactMap { $0.value.slot == slot ? $0.key : nil }
            }
            return CommandOutcome(success: true, error: nil, windows: wm.windows(ofApps: pids, borrowedIDs: borrowedIDs))
        case .borrow(let slot):
            wm.forgetEndedAgents()
            guard targets != nil else {
                return .failed("agent borrow requires explicit window criteria such as [id=<window>]")
            }
            return withOneWindow(targets, for: command) { window in
                if isClosing(slot: slot) || isClosing(window: window.id, pid: window.pid) {
                    return .failed("window \(window.id) is closing via agent done")
                }
                if let agent = wm.agents[window.pid] {
                    if agent.slot == slot { return .ok }
                    let owner = agent.slot.map { "@\($0)" } ?? "the default agent session"
                    return .failed("window \(window.id) belongs to \(owner)")
                }
                if let existing = wm.borrowedWindows[window.id] {
                    if existing.pid == window.pid && existing.slot == slot { return .ok }
                    let owner = existing.slot.map { "@\($0)" } ?? "the default slot"
                    return .failed("window \(window.id) is already borrowed by \(owner)")
                }
                wm.cancelAgentDisplayTeardown()
                wm.borrowedWindows[window.id] = BorrowedWindow(pid: window.pid, slot: slot)
                wm.ensureAgentDisplay()
                if !wm.usesSpaces, wm.ringHiddenPIDs.remove(window.pid) != nil {
                    wm.beginUnhide(window.pid, at: wm.scheduler.now)
                }
                wm.scheduleCommit()
                return .ok
            }
        case .release(let target):
            wm.forgetEndedAgents()
            for record in wm.records.values where record.stage == .managed {
                guard let agent = wm.agents[record.pid], matchesRelease(target, slot: agent.slot) else { continue }
                wm.server.post(.active(false), to: record.id, pid: record.pid)
            }
            let released = unborrowWindows(matching: target)
            deactivateReleasedBorrowed(released, frontPID: wm.server.frontPID())
            if !released.isEmpty { wm.scheduleCommit() }
            wm.scheduleAgentDisplayTeardownIfIdle()
            return .ok
        case .done(let target):
            doneAgent(target)
            return .ok
        case .sessions:
            return CommandOutcome(success: true, error: nil, sessions: wm.agentSessions())
        case .look(let look):
            return withOneWindow(targets, for: command) { self.look(look, at: $0) }
        case .act(let action):
            return withOneWindow(targets, for: command) { self.act(action, on: $0) }
        }
    }

    private func unborrowWindows(matching target: AgentReleaseTarget) -> [(key: UInt32, value: BorrowedWindow)] {
        let released = wm.borrowedWindows
            .filter { matchesRelease(target, slot: $0.value.slot) }
            .sorted { $0.key < $1.key }
        for (window, _) in released {
            wm.borrowedWindows[window] = nil
        }
        return released
    }

    private func deactivateReleasedBorrowed(_ released: [(key: UInt32, value: BorrowedWindow)], frontPID: Int32) {
        for (window, borrowed) in released {
            guard borrowed.pid != frontPID,
                  wm.agents[borrowed.pid] == nil,
                  wm.server.facts(window) != nil,
                  !wm.borrowedWindows.values.contains(where: { $0.pid == borrowed.pid }) else { continue }
            wm.server.post(.active(false), to: window, pid: borrowed.pid)
        }
    }

    private func matchesRelease(_ target: AgentReleaseTarget, slot: String?) -> Bool {
        switch target {
        case .defaultSlot: slot == nil
        case .slot(let wanted): slot == wanted
        case .all: true
        }
    }

    private static let politeTerminateTimeout: TimeInterval = 0.6
    private static let sigtermTerminateTimeout: TimeInterval = 0.4
    private static let terminatePollInterval: TimeInterval = 0.05

    private func isClosing(slot: String?) -> Bool {
        activeClosings.values.contains { matchesRelease($0.target, slot: slot) }
    }

    private func isClosing(window: UInt32, pid: Int32) -> Bool {
        activeClosings.values.contains { $0.windows.contains(window) || $0.pids.contains(pid) }
    }

    private func doneAgent(_ target: AgentReleaseTarget) {
        let reply = awaited()
        wm.forgetEndedAgents()

        for (launchID, pending) in pendingLaunches where matchesRelease(target, slot: pending.slot) {
            pending.cancelled = true
            if pending.handoverWork != nil {
                completePendingLaunch(launchID, pending, .failed("agent launch was cancelled by agent done"))
            }
        }

        let matchingAgents = wm.agents
            .filter { matchesRelease(target, slot: $0.value.slot) }
            .sorted { $0.key < $1.key }
        let matchingPIDs = Set(matchingAgents.map(\.key))
        let released = unborrowWindows(matching: target)

        var affectedWindows = Set(released.map(\.key))
        for record in wm.records.values where matchingPIDs.contains(record.pid) {
            affectedWindows.insert(record.id)
        }
        for pid in matchingPIDs {
            for id in wm.server.windows(of: pid).keys {
                affectedWindows.insert(id)
            }
        }
        affectedWindows.formUnion(pointerAnimator.windows(for: matchingPIDs))

        let closingID = UUID()
        activeClosings[closingID] = AgentClosingOperation(
            target: target,
            pids: matchingPIDs,
            windows: affectedWindows
        )

        pointerAnimator.cancelAll(for: affectedWindows, pids: matchingPIDs, reason: "cancelled by agent done")
        let waitsToCancel = activeKeyboardWaits.values.filter {
            affectedWindows.contains($0.window) || matchingPIDs.contains($0.pid)
        }
        for entry in waitsToCancel {
            entry.wait.finish("cancelled by agent done")
        }

        let frontPID = wm.server.frontPID()
        for record in wm.records.values.sorted(by: { $0.id < $1.id })
            where record.stage == .managed && matchingPIDs.contains(record.pid) {
            guard record.pid != frontPID, wm.server.facts(record.id) != nil else { continue }
            wm.server.post(.active(false), to: record.id, pid: record.pid)
        }
        deactivateReleasedBorrowed(released, frontPID: frontPID)
        if !released.isEmpty {
            wm.scheduleCommit()
        }

        var removedAnyAgent = false
        var pidsToTerminate: [(pid: Int32, startedAt: TimeInterval)] = []
        for (pid, app) in matchingAgents {
            if wm.processStart(pid) == app.startedAt {
                wm.agents[pid]?.directsNewWindows = false
                if wm.usesSpaces {
                    wm.server.assign(pid, toSpace: 0)
                    wm.agents[pid]?.assignedSpace = nil
                }
                pidsToTerminate.append((pid, app.startedAt))
            } else {
                wm.agents[pid] = nil
                removedAnyAgent = true
            }
        }

        let recordingWindows = affectedWindows.sorted().filter { wm.server.isRecording($0) }
        var recordingErrors: [(window: UInt32, error: String)] = []
        var stubbornPIDs: [Int32] = []

        let finishDone: () -> Void = { [weak self] in
            guard let self else { return }
            self.activeClosings[closingID] = nil
            if !released.isEmpty || removedAnyAgent {
                self.wm.scheduleCommit()
            }
            self.wm.scheduleAgentDisplayTeardownIfIdle()
            var errors = recordingErrors
                .sorted { $0.window < $1.window }
                .map { "window \($0.window): \($0.error)" }
            let stubborn = stubbornPIDs.sorted()
            if stubborn.count == 1 {
                errors.append("process \(stubborn[0]) did not exit")
            } else if stubborn.count > 1 {
                errors.append("processes \(stubborn.map(String.init).joined(separator: ", ")) did not exit")
            }
            reply(errors.isEmpty ? .ok : .failed(errors.joined(separator: "; ")))
        }

        let terminateAll: () -> Void = { [weak self] in
            guard let self else { return }
            guard !pidsToTerminate.isEmpty else {
                finishDone()
                return
            }
            var remaining = pidsToTerminate.count
            for entry in pidsToTerminate {
                self.terminateProcess(entry.pid, startedAt: entry.startedAt) { [weak self] exited in
                    if let self {
                        if exited {
                            if self.wm.agents[entry.pid]?.startedAt == entry.startedAt {
                                self.wm.agents[entry.pid] = nil
                                removedAnyAgent = true
                            }
                        } else {
                            stubbornPIDs.append(entry.pid)
                        }
                    }
                    remaining -= 1
                    if remaining == 0 { finishDone() }
                }
            }
        }

        guard !recordingWindows.isEmpty else {
            terminateAll()
            return
        }
        var remainingStops = recordingWindows.count
        for window in recordingWindows {
            wm.server.stopRecording(window) { problem in
                if let problem {
                    recordingErrors.append((window, problem))
                }
                remainingStops -= 1
                if remainingStops == 0 { terminateAll() }
            }
        }
    }

    private func terminateProcess(_ pid: Int32, startedAt: TimeInterval, completion: @escaping (Bool) -> Void) {
        guard wm.processStart(pid) == startedAt else { return completion(true) }
        terminate(pid)
        if wm.processStart(pid) != startedAt { return completion(true) }
        let politeDeadline = wm.scheduler.now + Self.politeTerminateTimeout
        waitForExit(pid: pid, startedAt: startedAt, deadline: politeDeadline) { [weak self] exited in
            guard let self else { return completion(exited) }
            if exited { return completion(true) }
            self.signalTerm(pid)
            if self.wm.processStart(pid) != startedAt { return completion(true) }
            let termDeadline = self.wm.scheduler.now + Self.sigtermTerminateTimeout
            self.waitForExit(pid: pid, startedAt: startedAt, deadline: termDeadline, completion: completion)
        }
    }

    private func waitForExit(pid: Int32, startedAt: TimeInterval, deadline: TimeInterval,
                             completion: @escaping (Bool) -> Void) {
        let remaining = deadline - wm.scheduler.now
        guard remaining > 0 else {
            return completion(wm.processStart(pid) != startedAt)
        }
        wm.scheduler.after(min(Self.terminatePollInterval, remaining)) { [weak self] in
            guard let self else { return completion(true) }
            if self.wm.processStart(pid) != startedAt { return completion(true) }
            self.waitForExit(pid: pid, startedAt: startedAt, deadline: deadline, completion: completion)
        }
    }

    private func knownProcessIDs() -> Set<Int32> {
        var pids = Set(wm.agents.keys)
        pids.formUnion(wm.records.values.map(\.pid))
        pids.formUnion(wm.borrowedWindows.values.map(\.pid))
        let front = wm.server.frontPID()
        if front > 0 { pids.insert(front) }
        pids.insert(wm.ownPID)
        return pids
    }

    private func isPreExistingProcess(_ pid: Int32, startedAt: TimeInterval, pending: PendingAgentLaunch) -> Bool {
        pending.knownPIDs.contains(pid) || startedAt < pending.requestedAt - 1.0
    }

    private func handoverError(app: String, slot: String?) -> String {
        let borrow = slot.map { "[id=<window>] agent @\($0) borrow" } ?? "[id=<window>] agent borrow"
        return "\(app) was already running and took over the launch, so any window it opened is the user's. "
            + "To work in a window of the running \(app), use \(borrow)"
    }

    private func completePendingLaunch(_ launchID: UUID, _ pending: PendingAgentLaunch, _ outcome: CommandOutcome) {
        pendingLaunches[launchID] = nil
        pending.finish(outcome)
    }

    private func launchForAgent(_ app: String, _ arguments: [String], slot: String?) -> CommandOutcome {
        if isClosing(slot: slot) {
            return .failed("agent launch rejected while agent done is in progress")
        }
        let launchID = UUID()
        let pending = PendingAgentLaunch(
            slot: slot,
            requestedAt: processClock(),
            knownPIDs: knownProcessIDs(),
            completion: awaited()
        )
        pendingLaunches[launchID] = pending
        launch(app, arguments) { [weak self] pid, problem in
            guard let self else { return }
            if pending.cancelled {
                if let pid, let startedAt = self.wm.processStart(pid),
                   !self.isPreExistingProcess(pid, startedAt: startedAt, pending: pending) {
                    self.terminateProcess(pid, startedAt: startedAt) { [weak self] _ in
                        self?.wm.scheduleAgentDisplayTeardownIfIdle()
                    }
                }
                self.completePendingLaunch(launchID, pending, .failed("agent launch was cancelled by agent done"))
                return
            }
            guard let pid else {
                self.completePendingLaunch(launchID, pending, .failed(problem ?? "Could not start \(app)"))
                return
            }
            self.finishLaunch(app, pid: pid, launchID: launchID, pending: pending)
        }
        return .ok
    }

    private func finishLaunch(_ app: String, pid: Int32, launchID: UUID, pending: PendingAgentLaunch) {
        guard let startedAt = wm.processStart(pid) else {
            completePendingLaunch(launchID, pending, .failed("\(app) quit as soon as it started"))
            return
        }
        if isPreExistingProcess(pid, startedAt: startedAt, pending: pending) {
            completePendingLaunch(launchID, pending, .failed(handoverError(app: app, slot: pending.slot)))
            return
        }
        guard wm.adoptAgent(pid, slot: pending.slot) else {
            completePendingLaunch(launchID, pending, .failed("\(app) quit as soon as it started"))
            return
        }
        wm.ensureAgentDisplay()
        wm.directAgents()
        let workspace = WorkspaceTarget.name(WindowManager.agentWorkspace(for: pending.slot))
        run(CommandList([CommandGroup(criteria: Criteria([.pid(pid)]),
                                      commands: [.moveToWorkspace(workspace, noAutoBackAndForth: true)])]))
        wm.scheduleSync()
        let launched = CommandOutcome(success: true, error: nil, pid: pid)
        guard hasAnotherCopyRunning(pid) else {
            completePendingLaunch(launchID, pending, launched)
            return
        }
        pending.handoverWork = wm.scheduler.after(2) { [weak self] in
            guard let self else { return }
            guard self.wm.processStart(pid) == startedAt, self.wm.agents[pid]?.startedAt == startedAt else {
                if self.wm.agents[pid]?.startedAt == startedAt {
                    self.wm.agents[pid] = nil
                    self.wm.scheduleAgentDisplayTeardownIfIdle()
                }
                self.completePendingLaunch(launchID, pending, .failed(self.handoverError(app: app, slot: pending.slot)))
                return
            }
            self.completePendingLaunch(launchID, pending, launched)
        }
    }

    private func hasAnotherCopyRunning(_ pid: Int32) -> Bool {
        let bundleID = wm.appIdentity(pid).bundleID
        return Set(wm.records.values.map(\.pid)).contains { $0 != pid && wm.appIdentity($0).bundleID == bundleID }
    }

    private func withOneWindow(_ targets: [Con]?, for command: AgentCommand,
                               _ body: (TargetWindow) -> CommandOutcome) -> CommandOutcome {
        var windows: [TargetWindow] = resolved(targets).compactMap(\.window).map { ($0.id, $0.pid) }
        // A menu, a popup or a panel is a window that is not in the tree. `[id=...]` names one.
        if windows.isEmpty, let named, let pid = wm.server.facts(named)?.pid { windows = [(named, pid)] }
        guard windows.count == 1 else {
            return .failed("\(Command.agent(command)) needs one window, and \(windows.count) were named")
        }
        return body(windows[0])
    }

    private func look(_ look: AgentLook, at window: TargetWindow) -> CommandOutcome {
        if isClosing(window: window.id, pid: window.pid) {
            return .failed("window \(window.id) is closing via agent done")
        }
        func file(_ path: String) -> String? {
            let file = NSString(string: path).expandingTildeInPath
            return file.hasPrefix("/") ? file : nil
        }
        let needsFullPath = CommandOutcome.failed("\(Command.agent(.look(look))) needs a full path")
        func finish() -> (String?) -> Void {
            let done = awaited()
            return { problem in done(problem.map(CommandOutcome.failed) ?? .ok) }
        }
        func runAfterActiveWork(stopsRecording: Bool = false,
                                _ work: @escaping (@escaping (String?) -> Void) -> Void) {
            let reply = finish()
            pointerAnimator.enqueueBarrier(
                window: window.id,
                pid: window.pid,
                stopsRecording: stopsRecording,
                onCancel: { reply($0) }
            ) { done in
                work { problem in
                    reply(problem)
                    done()
                }
            }
        }
        switch look {
        case .shot(let path, let native):
            guard let file = file(path) else { return needsFullPath }
            runAfterActiveWork { [wm] reply in
                wm.server.capture(window.id, to: file, native: native, completion: reply)
            }
        case .record(let path, let raw):
            guard let file = file(path) else { return needsFullPath }
            runAfterActiveWork { [wm, weak pointerAnimator] reply in
                wm.server.record(window.id, to: file, cursor: !raw, onEnded: { [weak wm] in
                    pointerAnimator?.cancel(window: window.id)
                    wm?.scheduleAgentDisplayTeardownIfIdle()
                }) { problem in
                    if problem == nil { pointerAnimator?.resetCursor(for: window.id) }
                    reply(problem)
                }
            }
        case .stopRecording:
            runAfterActiveWork(stopsRecording: true) { [wm, pointerAnimator] reply in
                pointerAnimator.resetCursor(for: window.id)
                wm.server.stopRecording(window.id) { [weak wm] problem in
                    wm?.scheduleAgentDisplayTeardownIfIdle()
                    reply(problem)
                }
            }
        }
        return .ok
    }

    private func act(_ action: AgentAction, on window: TargetWindow) -> CommandOutcome {
        if isClosing(window: window.id, pid: window.pid) {
            return .failed("window \(window.id) is closing via agent done")
        }
        if !pointerAnimator.hasActiveWork(for: window.pid), let refusal = refusalToAct(window: window.id, pid: window.pid) {
            return .failed(refusal)
        }
        if wm.server.isRecordingWithCursor(window.id),
           !pointerAnimator.hasPendingRecordingStop(for: window.id, pid: window.pid),
           let pointerAction = AgentPointerAnimator.Action(action) {
            pointerAnimator.enqueue(window: window.id, pid: window.pid, action: pointerAction, done: awaited())
            return .ok
        }
        let input: AgentInput
        switch action {
        case .click(let x, let y, let right, let double):
            input = .click(CGPoint(x: x, y: y), right: right, count: double ? 2 : 1)
        case .move(let x, let y):
            input = .move(CGPoint(x: x, y: y))
        case .drag(let x1, let y1, let x2, let y2):
            input = .drag(CGPoint(x: x1, y: y1), to: CGPoint(x: x2, y: y2))
        case .scroll(let x, let y, let up, let lines):
            input = .scroll(CGPoint(x: x, y: y), lines: up ? lines : -lines)
        case .type(let text):
            input = .text(text)
        case .key(let combo):
            // `cmd+shift+a`: modifiers as the config names them, then a key as `bindsym` names it.
            let names = combo.split(separator: "+").map(String.init)
            var flags = CGEventFlags()
            for name in names.dropLast() {
                guard let modifier = Modifiers(name: name) else { return .failed("\"\(name)\" in \(combo) is not a modifier") }
                flags.formUnion(modifier.eventFlags)
            }
            guard let code = names.last.flatMap(keyCode) else {
                return .failed("No key named \"\(names.last ?? "")\". Join names with +, as in cmd+shift+slash")
            }
            input = .key(code, flags)
        }
        let done = awaited()
        pointerAnimator.enqueueInput(window: window.id, pid: window.pid, done: done) { [weak self] finished in
            guard let self else { return finished() }
            self.send(input, to: window) { problem in
                done(problem.map(CommandOutcome.failed) ?? .ok)
                finished()
            }
        }
        return .ok
    }

    private func send(_ input: AgentInput, to window: TargetWindow, completion: @escaping (String?) -> Void) {
        if let problem = preflight(window) { return completion(problem) }
        let multiWindow = otherTopLevelWindows(of: window)
        let hasOthers = !multiWindow.others.isEmpty
        let needsKeyboard: Bool
        switch input {
        case .text, .key: needsKeyboard = hasOthers && multiWindow.isTopLevel
        default: needsKeyboard = false
        }
        if needsKeyboard {
            giveKeyboard(to: window, others: multiWindow.others, isMenuOpen: multiWindow.isMenuOpen) { [weak self] error in
                guard let self else { return }
                if let problem = self.preflight(window) { return completion(problem) }
                if let error { return completion(error) }
                self.post(input, to: window, settleAfter: hasOthers, completion: completion)
            }
        } else {
            post(input, to: window, settleAfter: hasOthers, completion: completion)
        }
    }

    private func preflight(_ window: TargetWindow) -> String? {
        guard wm.server.facts(window.id) != nil else {
            return "window \(window.id) closed before action could be sent"
        }
        return refusalToAct(window: window.id, pid: window.pid)
    }

    private func post(_ input: AgentInput, to window: TargetWindow, settleAfter: Bool,
                      completion: @escaping (String?) -> Void) {
        guard wm.server.post(input, to: window.id, pid: window.pid) else {
            return completion("This macOS has no way to send input to a window that is not in front")
        }
        guard settleAfter else { return completion(nil) }
        wm.scheduler.after(secondsToHandle(input)) { completion(nil) }
    }

    private func secondsToHandle(_ input: AgentInput) -> TimeInterval {
        guard case .text(let text) = input else { return 0.1 }
        return 0.1 + 0.001 * Double(text.count)
    }

    private func otherTopLevelWindows(of window: TargetWindow) -> (others: [UInt32], isTopLevel: Bool, isMenuOpen: Bool) {
        let windows = wm.server.windows(of: window.pid)
        let others = windows.filter { $0.key != window.id && $0.value.level == 0 && $0.value.parentID == 0 }.keys.sorted()
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let isMenuOpen = windows.values.contains { $0.level >= menuLevel }
        let isTopLevel = windows[window.id].map { $0.level == 0 && $0.parentID == 0 } ?? false
        return (others, isTopLevel, isMenuOpen)
    }

    private func giveKeyboard(to window: TargetWindow, others: [UInt32], isMenuOpen: Bool,
                              completion: @escaping (String?) -> Void) {
        let app = wm.appIdentity(window.pid).name
        let refusal = isMenuOpen
            ? "a menu is open in \(app)"
            : "\(app) did not give window \(window.id) the keyboard, so nothing was typed"
        guard wm.processStart(window.pid) != nil else { return completion(refusal) }
        let waitID = UUID()
        let wait = KeyboardWait { [weak self] error in
            self?.activeKeyboardWaits[waitID] = nil
            completion(error)
        }
        activeKeyboardWaits[waitID] = (window: window.id, pid: window.pid, wait: wait)
        wait.deadline = wm.scheduler.after(2) {
            wait.finish(refusal)
        }
        wm.apps.focusedWindow(pid: window.pid) { [weak self] focused in
            guard !wait.isSettled else { return }
            guard let self else { return wait.finish(refusal) }
            if focused == window.id || self.preflight(window) != nil {
                return wait.finish(nil)
            }
            if isMenuOpen || self.wm.processStart(window.pid) == nil {
                return wait.finish(refusal)
            }
            for other in others {
                self.wm.server.post(.active(false), to: other, pid: window.pid)
            }
            self.wm.server.post(.active(true), to: window.id, pid: window.pid)
            self.waitForKeyboard(in: window, refusal: refusal, wait: wait)
        }
    }

    private func waitForKeyboard(in window: TargetWindow, refusal: String, wait: KeyboardWait) {
        guard !wait.isSettled else { return }
        if preflight(window) != nil { return wait.finish(nil) }
        guard wm.processStart(window.pid) != nil else { return wait.finish(refusal) }
        wm.apps.focusedWindow(pid: window.pid) { [weak self] focused in
            guard !wait.isSettled else { return }
            guard let self else { return wait.finish(refusal) }
            if focused == window.id || self.preflight(window) != nil {
                return wait.finish(nil)
            }
            guard self.wm.processStart(window.pid) != nil else {
                return wait.finish(refusal)
            }
            self.scheduleKeyboardPoll(in: window, refusal: refusal, wait: wait)
        }
    }

    private func scheduleKeyboardPoll(in window: TargetWindow, refusal: String, wait: KeyboardWait) {
        wait.poll = wm.scheduler.after(0.02) { [weak self] in
            guard !wait.isSettled else { return }
            guard let self else { return wait.finish(refusal) }
            self.waitForKeyboard(in: window, refusal: refusal, wait: wait)
        }
    }

    private func isPopupOfBorrowedApp(window: UInt32, pid: Int32) -> Bool {
        guard tree.con(window: window) == nil else { return false }
        if let stage = wm.records[window]?.stage {
            switch stage {
            case .dormant, .held, .managed, .suspended:
                return false
            case .describing, .ignored:
                break
            }
        }
        guard let facts = wm.server.facts(window),
              facts.pid == pid,
              !facts.isMinimized,
              !facts.isAppHidden else {
            return false
        }
        if facts.level > 0,
           wm.borrowedWindows.contains(where: { $0.value.pid == pid && tree.con(window: $0.key) != nil }) {
            return true
        }
        var current = facts
        var visited: Set<UInt32> = [window]
        while current.parentID != 0, visited.count <= 16 {
            let parentID = current.parentID
            guard visited.insert(parentID).inserted else { return false }
            if wm.borrowedWindows[parentID]?.pid == pid { return true }
            guard let parentFacts = wm.server.facts(parentID) else { return false }
            current = parentFacts
        }
        return false
    }

    func refusalToAct(window: UInt32, pid: Int32) -> String? {
        if isClosing(window: window, pid: pid) {
            return "window \(window) is closing via agent done"
        }
        wm.forgetEndedAgents()
        if wm.agents[pid] != nil { return nil }
        let app = wm.appIdentity(pid).name
        let isPopup = isPopupOfBorrowedApp(window: window, pid: pid)
        guard wm.borrowedWindows[window]?.pid == pid || isPopup else {
            return "window \(window) belongs to \(app), which agent launch did not start. "
                + "If the user agreed to it, [id=\(window)] agent borrow lets input into this window"
        }
        if wm.server.frontPID() == pid {
            guard let focused = tree.focused.window,
                  focused.pid == pid,
                  focused.id == window || (isPopup && wm.borrowedWindows[focused.id]?.pid == pid) else {
                return "the user is working in another window of \(app)"
            }
        }
        return nil
    }
}

final class AgentPointerAnimator {
    enum Action {
        case click(CGPoint, right: Bool, double: Bool)
        case move(CGPoint)
        case drag(CGPoint, to: CGPoint)
        case scroll(CGPoint, lines: Int)

        init?(_ action: AgentAction) {
            switch action {
            case .click(let x, let y, let right, let double):
                self = .click(CGPoint(x: x, y: y), right: right, double: double)
            case .move(let x, let y):
                self = .move(CGPoint(x: x, y: y))
            case .drag(let x1, let y1, let x2, let y2):
                self = .drag(CGPoint(x: x1, y: y1), to: CGPoint(x: x2, y: y2))
            case .scroll(let x, let y, let up, let lines):
                self = .scroll(CGPoint(x: x, y: y), lines: up ? lines : -lines)
            case .type, .key:
                return nil
            }
        }
    }

    static let frameInterval: TimeInterval = 1.0 / 60.0
    static let landPause: TimeInterval = 2.0 / 60.0
    static let clickHold: TimeInterval = 0.035
    static let doubleClickGap: TimeInterval = 0.05
    static let postClickSettle: TimeInterval = 0.05
    static let postScrollSettle: TimeInterval = 0.035

    private static let noInputError = "This macOS has no way to send input to a window that is not in front"
    private static let recordingEndedError = "recording ended before action could be sent"

    private struct HeldButton {
        var point: CGPoint
        var right: Bool
        var count: Int
    }

    private final class Session {
        let window: UInt32
        let pid: Int32
        var scheduled: ScheduledWork?
        var heldButton: HeldButton?
        var didPostInput = false
        var finished = false
        var done: ((CommandOutcome) -> Void)?

        init(window: UInt32, pid: Int32, done: @escaping (CommandOutcome) -> Void) {
            self.window = window
            self.pid = pid
            self.done = done
        }
    }

    private enum ActiveWork {
        case session(Session)
        case task(UUID, window: UInt32, stopsRecording: Bool)

        var window: UInt32 {
            switch self {
            case .session(let session): session.window
            case .task(_, let window, _): window
            }
        }
    }

    private enum QueuedKind {
        case pointerAction
        case input
        case barrier(stopsRecording: Bool)
    }

    private struct QueuedAction {
        let window: UInt32
        let kind: QueuedKind
        let start: () -> Void
        let cancel: ((String) -> Void)?
    }

    private unowned let server: WindowServer
    private unowned let scheduler: Scheduler
    var refusal: (UInt32, Int32) -> String? = { _, _ in nil }
    private var cursorPositions: [UInt32: CGPoint] = [:]
    private var curveSigns: [UInt32: CGFloat] = [:]
    private var active: [Int32: ActiveWork] = [:]
    private var queues: [Int32: [QueuedAction]] = [:]

    init(server: WindowServer, scheduler: Scheduler) {
        self.server = server
        self.scheduler = scheduler
    }

    func resetCursor(for window: UInt32) {
        cursorPositions[window] = nil
        curveSigns[window] = nil
    }

    func windows(for pids: Set<Int32>) -> Set<UInt32> {
        var result: Set<UInt32> = []
        for pid in pids {
            if let work = active[pid] { result.insert(work.window) }
            if let queue = queues[pid] {
                for item in queue { result.insert(item.window) }
            }
        }
        return result
    }

    func cancelAll(for windows: Set<UInt32>, pids: Set<Int32>, reason: String) {
        guard !windows.isEmpty || !pids.isEmpty else { return }
        let affectedPIDs = Set(active.compactMap { pid, work in
            (pids.contains(pid) || windows.contains(work.window)) ? pid : nil
        }).union(queues.compactMap { pid, items in
            (pids.contains(pid) || items.contains(where: { windows.contains($0.window) })) ? pid : nil
        })
        var callbacks: [() -> Void] = []
        var pidsToAdvance: [Int32] = []
        for window in windows { resetCursor(for: window) }
        for pid in affectedPIDs.sorted() {
            if let pending = queues.removeValue(forKey: pid) {
                var kept: [QueuedAction] = []
                for item in pending {
                    if pids.contains(pid) || windows.contains(item.window) {
                        resetCursor(for: item.window)
                        if let cancel = item.cancel {
                            callbacks.append { cancel(reason) }
                        }
                    } else {
                        kept.append(item)
                    }
                }
                if !kept.isEmpty { queues[pid] = kept }
            }
            if case .session(let session) = active[pid],
               pids.contains(pid) || windows.contains(session.window) {
                resetCursor(for: session.window)
                if let callback = finishSessionWithoutAdvancing(
                    session,
                    outcome: session.didPostInput ? .ok : .failed(reason)
                ) {
                    callbacks.append(callback)
                }
                pidsToAdvance.append(pid)
            }
        }
        for callback in callbacks { callback() }
        for pid in pidsToAdvance { startNext(for: pid) }
    }

    func cancel(window: UInt32) {
        let pids = Set(active.compactMap { $0.value.window == window ? $0.key : nil })
            .union(queues.compactMap { $0.value.contains(where: { $0.window == window }) ? $0.key : nil })
        for pid in pids {
            switch active[pid] {
            case .session(let session) where session.window == window:
                cancelSession(session)
            case .task(_, let activeWindow, stopsRecording: true) where activeWindow == window:
                resetCursor(for: window)
            default:
                let cancelled = pruneRecordingWork(for: window, pid: pid)
                resetCursor(for: window)
                for cancel in cancelled { cancel() }
                startNext(for: pid)
            }
        }
        if pids.isEmpty { resetCursor(for: window) }
    }

    func hasActiveWork(for pid: Int32) -> Bool {
        active[pid] != nil || queues[pid] != nil
    }

    func hasPendingRecordingStop(for window: UInt32, pid: Int32) -> Bool {
        if case .task(_, let activeWindow, stopsRecording: true) = active[pid], activeWindow == window {
            return true
        }
        return queues[pid]?.contains { item in
            guard item.window == window, case .barrier(stopsRecording: true) = item.kind else { return false }
            return true
        } ?? false
    }

    func enqueueBarrier(window: UInt32, pid: Int32, stopsRecording: Bool = false,
                        onCancel: ((String) -> Void)? = nil,
                        run: @escaping (@escaping () -> Void) -> Void) {
        enqueueTask(window: window, pid: pid, kind: .barrier(stopsRecording: stopsRecording),
                    stopsRecording: stopsRecording, cancel: onCancel, run: run)
    }

    func enqueue(window: UInt32, pid: Int32, action: Action, done: @escaping (CommandOutcome) -> Void) {
        if hasActiveWork(for: pid) {
            queues[pid, default: []].append(QueuedAction(
                window: window,
                kind: .pointerAction,
                start: { [weak self] in self?.begin(window: window, pid: pid, action: action, done: done) },
                cancel: { done(.failed($0)) }
            ))
            return
        }
        begin(window: window, pid: pid, action: action, done: done)
    }

    func enqueueInput(window: UInt32, pid: Int32, done: @escaping (CommandOutcome) -> Void,
                      run: @escaping (@escaping () -> Void) -> Void) {
        enqueueTask(window: window, pid: pid, kind: .input, stopsRecording: false,
                    cancel: { done(.failed($0)) }, run: run)
    }

    private func enqueueTask(window: UInt32, pid: Int32, kind: QueuedKind, stopsRecording: Bool,
                             cancel: ((String) -> Void)?, run: @escaping (@escaping () -> Void) -> Void) {
        let start: () -> Void = { [weak self] in
            self?.runTask(window: window, pid: pid, stopsRecording: stopsRecording, run: run)
        }
        if hasActiveWork(for: pid) {
            queues[pid, default: []].append(QueuedAction(window: window, kind: kind, start: start, cancel: cancel))
            return
        }
        start()
    }

    private func runTask(window: UInt32, pid: Int32, stopsRecording: Bool,
                         run: @escaping (@escaping () -> Void) -> Void) {
        let token = UUID()
        active[pid] = .task(token, window: window, stopsRecording: stopsRecording)
        run { [weak self] in
            guard let self else { return }
            if case .task(let current, _, _) = self.active[pid], current == token {
                self.active[pid] = nil
            }
            self.startNext(for: pid)
        }
    }

    private func begin(window: UInt32, pid: Int32, action: Action, done: @escaping (CommandOutcome) -> Void) {
        guard server.isRecordingWithCursor(window), server.facts(window) != nil else {
            resetCursor(for: window)
            done(.failed(Self.recordingEndedError))
            startNext(for: pid)
            return
        }
        if let error = refusal(window, pid) {
            done(.failed(error))
            startNext(for: pid)
            return
        }
        let session = Session(window: window, pid: pid, done: done)
        active[pid] = .session(session)

        switch action {
        case .click(let target, let right, let double):
            glide(on: session, to: target, linear: false, dragging: false) { [weak self] in
                guard let self else { return }
                self.after(Self.landPause, on: session) {
                    self.performClick(1, total: double ? 2 : 1, at: target, right: right, on: session)
                }
            }
        case .move(let target):
            glide(on: session, to: target, linear: false, dragging: false) { [weak self] in
                self?.complete(session, .ok)
            }
        case .drag(let startPoint, let endPoint):
            glide(on: session, to: startPoint, linear: false, dragging: false) { [weak self] in
                guard let self else { return }
                self.after(Self.landPause, on: session) { [weak self] in
                    guard let self else { return }
                    self.server.updateRecordingCursor(.press(startPoint, ripple: true), for: session.window)
                    guard self.server.post(.mouseDown(startPoint, right: false, count: 1), to: session.window, pid: session.pid) else {
                        self.server.updateRecordingCursor(.release(startPoint), for: session.window)
                        self.complete(session, .failed(Self.noInputError))
                        return
                    }
                    session.heldButton = HeldButton(point: startPoint, right: false, count: 1)
                    self.glide(on: session, to: endPoint, linear: true, dragging: true) { [weak self] in
                        guard let self else { return }
                        session.heldButton = nil
                        _ = self.server.post(.mouseUp(endPoint, right: false, count: 1), to: session.window, pid: session.pid)
                        session.didPostInput = true
                        self.server.updateRecordingCursor(.release(endPoint), for: session.window)
                        self.after(Self.postClickSettle, on: session) {
                            self.complete(session, .ok)
                        }
                    }
                }
            }
        case .scroll(let target, let lines):
            glide(on: session, to: target, linear: false, dragging: false) { [weak self] in
                guard let self else { return }
                self.after(Self.landPause, on: session) {
                    guard self.server.post(.scroll(target, lines: lines), to: session.window, pid: session.pid) else {
                        self.complete(session, .failed(Self.noInputError))
                        return
                    }
                    session.didPostInput = true
                    self.after(Self.postScrollSettle, on: session) {
                        self.complete(session, .ok)
                    }
                }
            }
        }
    }

    private func performClick(_ index: Int, total: Int, at target: CGPoint, right: Bool, on session: Session) {
        server.updateRecordingCursor(.press(target, ripple: true), for: session.window)
        guard server.post(.mouseDown(target, right: right, count: index), to: session.window, pid: session.pid) else {
            server.updateRecordingCursor(.release(target), for: session.window)
            complete(session, .failed(Self.noInputError))
            return
        }
        if index == total { session.didPostInput = true }
        session.heldButton = HeldButton(point: target, right: right, count: index)
        after(Self.clickHold, on: session) { [weak self] in
            guard let self else { return }
            session.heldButton = nil
            _ = self.server.post(.mouseUp(target, right: right, count: index), to: session.window, pid: session.pid)
            self.server.updateRecordingCursor(.release(target), for: session.window)
            if index < total {
                self.after(Self.doubleClickGap, on: session) {
                    self.performClick(index + 1, total: total, at: target, right: right, on: session)
                }
            } else {
                self.after(Self.postClickSettle, on: session) {
                    self.complete(session, .ok)
                }
            }
        }
    }

    private func glide(on session: Session, to target: CGPoint, linear: Bool, dragging: Bool, then next: @escaping () -> Void) {
        let bounds = server.facts(session.window).map { CGRect(origin: .zero, size: $0.frame.size) } ?? .zero
        let start = cursorPositions[session.window] ?? AgentCursorPath.initialPosition(for: target, in: bounds)
        let path: AgentCursorPath
        if linear {
            path = AgentCursorPath.linear(from: start, to: target, in: bounds)
        } else {
            let sign = curveSigns[session.window] ?? 1
            curveSigns[session.window] = -sign
            path = AgentCursorPath.make(from: start, to: target, in: bounds, curveSign: sign)
        }

        func emit(_ point: CGPoint) -> Bool {
            cursorPositions[session.window] = point
            server.updateRecordingCursor(.move(point), for: session.window)
            if dragging { session.heldButton?.point = point }
            return server.post(dragging ? .mouseDragged(point) : .move(point), to: session.window, pid: session.pid)
        }

        if path.duration <= 0 {
            guard emit(target) else {
                complete(session, .failed(Self.noInputError))
                return
            }
            next()
            return
        }

        let steps = max(1, Int((path.duration / Self.frameInterval).rounded()))
        if !dragging {
            guard emit(start) else {
                complete(session, .failed(Self.noInputError))
                return
            }
        }

        func step(_ index: Int) {
            after(Self.frameInterval, on: session) { [weak self] in
                guard let self else { return }
                let point = path.position(at: Double(index) / Double(steps))
                guard emit(point) else {
                    self.complete(session, .failed(Self.noInputError))
                    return
                }
                if index >= steps {
                    next()
                } else {
                    step(index + 1)
                }
            }
        }

        step(1)
    }

    private func after(_ delay: TimeInterval, on session: Session, _ body: @escaping () -> Void) {
        session.scheduled = scheduler.after(delay) { [weak self] in
            guard let self, !session.finished else { return }
            guard self.server.isRecordingWithCursor(session.window), self.server.facts(session.window) != nil else {
                self.cancelSession(session)
                return
            }
            if !session.didPostInput, let error = self.refusal(session.window, session.pid) {
                self.complete(session, .failed(error))
                return
            }
            body()
        }
    }

    private func pruneRecordingWork(for window: UInt32, pid: Int32) -> [() -> Void] {
        guard let pending = queues.removeValue(forKey: pid) else { return [] }
        var kept: [QueuedAction] = []
        var cancelled: [() -> Void] = []
        var sawRecordingStop = false
        for item in pending {
            guard item.window == window else {
                kept.append(item)
                continue
            }
            switch item.kind {
            case .barrier(let stopsRecording):
                if stopsRecording { sawRecordingStop = true }
                kept.append(item)
            case .input where sawRecordingStop:
                kept.append(item)
            case .pointerAction, .input:
                if let cancel = item.cancel { cancelled.append { cancel(Self.recordingEndedError) } }
            }
        }
        if !kept.isEmpty { queues[pid] = kept }
        return cancelled
    }

    private func cancelSession(_ session: Session) {
        guard !session.finished else { return }
        let cancelled = pruneRecordingWork(for: session.window, pid: session.pid)
        resetCursor(for: session.window)
        complete(session, session.didPostInput ? .ok : .failed(Self.recordingEndedError), advance: false)
        for cancel in cancelled { cancel() }
        startNext(for: session.pid)
    }

    private func finishSessionWithoutAdvancing(_ session: Session, outcome: CommandOutcome) -> (() -> Void)? {
        guard !session.finished else { return nil }
        session.finished = true
        session.scheduled?.cancel()
        session.scheduled = nil
        if let held = session.heldButton {
            session.heldButton = nil
            if server.facts(session.window) != nil {
                _ = server.post(.mouseUp(held.point, right: held.right, count: held.count),
                                to: session.window, pid: session.pid)
            }
            server.updateRecordingCursor(.release(held.point), for: session.window)
        }
        if case .session(let current) = active[session.pid], current === session {
            active[session.pid] = nil
        }
        let callback = session.done
        session.done = nil
        return callback.map { cb in { cb(outcome) } }
    }

    private func complete(_ session: Session, _ outcome: CommandOutcome, advance: Bool = true) {
        guard let callback = finishSessionWithoutAdvancing(session, outcome: outcome) else { return }
        callback()
        if advance { startNext(for: session.pid) }
    }

    private func startNext(for pid: Int32) {
        guard active[pid] == nil, var queue = queues[pid], !queue.isEmpty else { return }
        let next = queue.removeFirst()
        if queue.isEmpty { queues[pid] = nil } else { queues[pid] = queue }
        next.start()
    }
}
