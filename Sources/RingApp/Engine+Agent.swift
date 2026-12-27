import CoreGraphics
import RingInput
import RingLang
import RingModel
import Foundation

private typealias TargetWindow = (id: UInt32, pid: Int32)

private final class KeyboardWait {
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

extension Engine {
    func agent(_ command: AgentCommand, targets: [Con]?) -> CommandOutcome {
        switch command {
        case .launch(let app, let arguments, let slot):
            launchForAgent(app, arguments, slot: slot)
            return .ok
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
            let released = wm.borrowedWindows
                .filter { matchesRelease(target, slot: $0.value.slot) }
                .sorted { $0.key < $1.key }
            for (window, _) in released {
                wm.borrowedWindows[window] = nil
            }
            deactivateReleasedBorrowed(released, frontPID: wm.server.frontPID())
            if !released.isEmpty { wm.scheduleCommit() }
            wm.scheduleAgentDisplayTeardownIfIdle(resetRetries: true)
            return .ok
        case .done(let target):
            wm.forgetEndedAgents()
            let matchingAgents = wm.agents
                .filter { matchesRelease(target, slot: $0.value.slot) }
                .sorted { $0.key < $1.key }
            let matchingPIDs = Set(matchingAgents.map(\.key))
            let released = wm.borrowedWindows
                .filter { matchesRelease(target, slot: $0.value.slot) }
                .sorted { $0.key < $1.key }
            var affectedWindows = Set(released.map(\.key))
            for record in wm.records.values where matchingPIDs.contains(record.pid) {
                affectedWindows.insert(record.id)
            }
            for pid in matchingPIDs {
                for id in wm.server.windows(of: pid).keys {
                    affectedWindows.insert(id)
                }
            }
            for id in affectedWindows.sorted() {
                pointerAnimator.cancel(window: id)
                if wm.server.isRecording(id) {
                    wm.server.stopRecording(id) { [weak wm] _ in
                        wm?.scheduleAgentDisplayTeardownIfIdle(resetRetries: true)
                    }
                }
            }
            let frontPID = wm.server.frontPID()
            for record in wm.records.values.sorted(by: { $0.id < $1.id })
                where record.stage == .managed && matchingPIDs.contains(record.pid) {
                guard record.pid != frontPID, wm.server.facts(record.id) != nil else { continue }
                wm.server.post(.active(false), to: record.id, pid: record.pid)
            }
            for (window, _) in released {
                wm.borrowedWindows[window] = nil
            }
            for (pid, app) in matchingAgents {
                if app.assignedSpace != nil { wm.server.assign(pid, toSpace: 0) }
                wm.agents[pid] = nil
            }
            deactivateReleasedBorrowed(released, frontPID: frontPID)
            for (pid, app) in matchingAgents {
                guard wm.processStart(pid) == app.startedAt else { continue }
                terminate(pid)
            }
            if !matchingAgents.isEmpty || !released.isEmpty {
                wm.scheduleCommit()
            }
            wm.scheduleAgentDisplayTeardownIfIdle(resetRetries: true)
            return .ok
        case .sessions:
            return CommandOutcome(success: true, error: nil, sessions: wm.agentSessions())
        case .look(let look):
            return withOneWindow(targets, for: command) { self.look(look, at: $0) }
        case .act(let action):
            return withOneWindow(targets, for: command) { self.act(action, on: $0) }
        }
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

    private func launchForAgent(_ app: String, _ arguments: [String], slot: String?) {
        let done = awaited()
        launch(app, arguments) { [weak self] pid, problem in
            guard let self, let pid else { return done(.failed(problem ?? "Could not start \(app)")) }
            self.finishLaunch(app, pid: pid, slot: slot, done: done)
        }
    }

    private func finishLaunch(_ app: String, pid: Int32, slot: String?, done: @escaping (CommandOutcome) -> Void) {
        guard wm.adoptAgent(pid, slot: slot), let startedAt = wm.agents[pid]?.startedAt else {
            return done(.failed("\(app) quit as soon as it started"))
        }
        wm.ensureAgentDisplay()
        wm.directAgents()
        let workspace = WorkspaceTarget.name(WindowManager.agentWorkspace(for: slot))
        run(CommandList([CommandGroup(criteria: Criteria([.pid(pid)]),
                                      commands: [.moveToWorkspace(workspace, noAutoBackAndForth: true)])]))
        wm.scheduleSync()
        let launched = CommandOutcome(success: true, error: nil, pid: pid)
        guard hasAnotherCopyRunning(pid) else { return done(launched) }
        wm.scheduler.after(2) { [weak self] in
            guard let self else { return done(launched) }
            guard self.wm.processStart(pid) == startedAt, self.wm.agents[pid]?.startedAt == startedAt else {
                if self.wm.agents[pid]?.startedAt == startedAt {
                    if self.wm.agents[pid]?.assignedSpace != nil { self.wm.server.assign(pid, toSpace: 0) }
                    self.wm.agents[pid] = nil
                    self.wm.scheduleAgentDisplayTeardownIfIdle(resetRetries: true)
                }
                let borrow = slot.map { "[id=<window>] agent @\($0) borrow" } ?? "[id=<window>] agent borrow"
                return done(.failed("\(app) was already running and took over the launch, so any window it opened is the user's. "
                    + "To work in a window of the running \(app), use \(borrow)"))
            }
            done(launched)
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
            pointerAnimator.enqueueBarrier(window: window.id, pid: window.pid, stopsRecording: stopsRecording) { done in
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
        let wait = KeyboardWait(completion: completion)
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
        let cancel: (() -> Void)?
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
                        run: @escaping (@escaping () -> Void) -> Void) {
        enqueueTask(window: window, pid: pid, kind: .barrier(stopsRecording: stopsRecording),
                    stopsRecording: stopsRecording, cancel: nil, run: run)
    }

    func enqueue(window: UInt32, pid: Int32, action: Action, done: @escaping (CommandOutcome) -> Void) {
        if hasActiveWork(for: pid) {
            queues[pid, default: []].append(QueuedAction(
                window: window,
                kind: .pointerAction,
                start: { [weak self] in self?.begin(window: window, pid: pid, action: action, done: done) },
                cancel: { done(.failed(Self.recordingEndedError)) }
            ))
            return
        }
        begin(window: window, pid: pid, action: action, done: done)
    }

    func enqueueInput(window: UInt32, pid: Int32, done: @escaping (CommandOutcome) -> Void,
                      run: @escaping (@escaping () -> Void) -> Void) {
        enqueueTask(window: window, pid: pid, kind: .input, stopsRecording: false,
                    cancel: { done(.failed(Self.recordingEndedError)) }, run: run)
    }

    private func enqueueTask(window: UInt32, pid: Int32, kind: QueuedKind, stopsRecording: Bool,
                             cancel: (() -> Void)?, run: @escaping (@escaping () -> Void) -> Void) {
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
                if let cancel = item.cancel { cancelled.append(cancel) }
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

    private func complete(_ session: Session, _ outcome: CommandOutcome, advance: Bool = true) {
        guard !session.finished else { return }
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
        callback?(outcome)
        if advance { startNext(for: session.pid) }
    }

    private func startNext(for pid: Int32) {
        guard active[pid] == nil, var queue = queues[pid], !queue.isEmpty else { return }
        let next = queue.removeFirst()
        if queue.isEmpty { queues[pid] = nil } else { queues[pid] = queue }
        next.start()
    }
}
