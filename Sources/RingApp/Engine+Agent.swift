import CoreGraphics
import RingInput
import RingLang
import RingModel
import Foundation

// `agent ...`: an AI agent starts an app and works it, looking at its window and clicking and typing in it,
// while the window is on a workspace the user is not looking at and the user's pointer, front app and key
// window stay as they are. ring is the one to ask because it holds the permissions.

private typealias TargetWindow = (id: UInt32, pid: Int32)

extension Engine {
    func agent(_ command: AgentCommand, targets: [Con]?) -> CommandOutcome {
        switch command {
        case .launch(let app, let arguments, let slot):
            launchForAgent(app, arguments, slot: slot)
            return .ok
        case .windows(let filter):
            wm.forgetEndedAgents()
            let pids: [Int32]
            switch filter {
            case .all:
                pids = wm.agents.keys.sorted()
            case .pid(let asked):
                guard let pid = Int32(exactly: asked), pid > 0 else {
                    return .failed("invalid pid \(asked)")
                }
                pids = [pid]
            case .slot(let slot):
                pids = wm.agents.compactMap { $0.value.slot == slot ? $0.key : nil }.sorted()
            }
            return CommandOutcome(success: true, error: nil, windows: wm.windows(ofApps: pids))
        case .release(let target):
            wm.forgetEndedAgents()
            for record in wm.records.values where record.stage == .managed {
                guard let agent = wm.agents[record.pid] else { continue }
                switch target {
                case .defaultSlot where agent.slot != nil: continue
                case .slot(let slot) where agent.slot != slot: continue
                case .defaultSlot, .slot, .all:
                    wm.server.post(.active(false), to: record.id, pid: record.pid)
                }
            }
            return .ok
        case .sessions:
            return CommandOutcome(success: true, error: nil, sessions: wm.agentSessions())
        case .look(let look):
            return withOneWindow(targets, for: command) { self.look(look, at: $0) }
        case .act(let action):
            return withOneWindow(targets, for: command) { self.act(action, on: $0) }
        }
    }

    private func launchForAgent(_ app: String, _ arguments: [String], slot: String?) {
        let done = awaited()
        launch(app, arguments) { [weak self] pid, problem in
            guard let self, let pid else { return done(.failed(problem ?? "Could not start \(app)")) }
            guard self.wm.adoptAgent(pid, slot: slot) else { return done(.failed("\(app) quit as soon as it started")) }
            let workspace = WorkspaceTarget.name(WindowManager.agentWorkspace(for: slot))
            self.run(CommandList([CommandGroup(criteria: Criteria([.pid(pid)]),
                                               commands: [.moveToWorkspace(workspace, noAutoBackAndForth: true)])]))
            self.wm.scheduleSync()
            done(CommandOutcome(success: true, error: nil, pid: pid))
        }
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
            pointerAnimator.enqueueBarrier(window: window.id, stopsRecording: stopsRecording) { done in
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
                wm.server.record(window.id, to: file, cursor: !raw, onEnded: {
                    pointerAnimator?.cancel(window: window.id)
                }) { problem in
                    if problem == nil { pointerAnimator?.resetCursor(for: window.id) }
                    reply(problem)
                }
            }
        case .stopRecording:
            runAfterActiveWork(stopsRecording: true) { [wm, pointerAnimator] reply in
                pointerAnimator.resetCursor(for: window.id)
                wm.server.stopRecording(window.id, completion: reply)
            }
        }
        return .ok
    }

    private func act(_ action: AgentAction, on window: TargetWindow) -> CommandOutcome {
        // Input goes only to apps an agent started, so that none is typed into the user's own by mistake.
        guard wm.agents[window.pid] != nil else {
            return .failed("window \(window.id) belongs to \(wm.appIdentity(window.pid).name), which agent launch did not start")
        }
        if wm.server.isRecordingWithCursor(window.id),
           !pointerAnimator.hasPendingRecordingStop(for: window.id),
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
        if pointerAnimator.hasActiveWork(for: window.id) {
            pointerAnimator.enqueue(window: window.id, pid: window.pid, input: input, done: awaited())
            return .ok
        }
        guard wm.server.post(input, to: window.id, pid: window.pid) else {
            return .failed("This macOS has no way to send input to a window that is not in front")
        }
        return .ok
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
        case barrier(UUID, stopsRecording: Bool)
    }

    private enum QueuedKind {
        case pointerAction
        case input
        case barrier(stopsRecording: Bool)
    }

    private struct QueuedAction {
        let kind: QueuedKind
        let start: () -> Void
        let cancel: (() -> Void)?
    }

    private unowned let server: WindowServer
    private unowned let scheduler: Scheduler
    private var cursorPositions: [UInt32: CGPoint] = [:]
    private var curveSigns: [UInt32: CGFloat] = [:]
    private var active: [UInt32: ActiveWork] = [:]
    private var queues: [UInt32: [QueuedAction]] = [:]

    init(server: WindowServer, scheduler: Scheduler) {
        self.server = server
        self.scheduler = scheduler
    }

    func resetCursor(for window: UInt32) {
        cursorPositions[window] = nil
        curveSigns[window] = nil
    }

    func cancel(window: UInt32) {
        switch active[window] {
        case .session(let session):
            cancelSession(session)
        case .barrier(_, stopsRecording: true):
            resetCursor(for: window)
        case .barrier(_, stopsRecording: false), nil:
            let cancelled = pruneRecordingWork(for: window)
            resetCursor(for: window)
            for cancel in cancelled { cancel() }
            startNext(for: window)
        }
    }

    func hasActiveWork(for window: UInt32) -> Bool {
        active[window] != nil || queues[window] != nil
    }

    func hasPendingRecordingStop(for window: UInt32) -> Bool {
        if case .barrier(_, stopsRecording: true) = active[window] { return true }
        return queues[window]?.contains {
            if case .barrier(stopsRecording: true) = $0.kind { return true }
            return false
        } ?? false
    }

    func enqueueBarrier(window: UInt32, stopsRecording: Bool = false, run: @escaping (@escaping () -> Void) -> Void) {
        let start = { [weak self] in
            guard let self else { return }
            let token = UUID()
            self.active[window] = .barrier(token, stopsRecording: stopsRecording)
            run { [weak self] in
                guard let self else { return }
                if case .barrier(let current, _) = self.active[window], current == token {
                    self.active[window] = nil
                }
                self.startNext(for: window)
            }
        }
        if hasActiveWork(for: window) {
            queues[window, default: []].append(QueuedAction(kind: .barrier(stopsRecording: stopsRecording), start: start, cancel: nil))
            return
        }
        start()
    }

    func enqueue(window: UInt32, pid: Int32, action: Action, done: @escaping (CommandOutcome) -> Void) {
        if hasActiveWork(for: window) {
            queues[window, default: []].append(QueuedAction(
                kind: .pointerAction,
                start: { [weak self] in self?.begin(window: window, pid: pid, action: action, done: done) },
                cancel: { done(.failed(Self.recordingEndedError)) }
            ))
            return
        }
        begin(window: window, pid: pid, action: action, done: done)
    }

    func enqueue(window: UInt32, pid: Int32, input: AgentInput, done: @escaping (CommandOutcome) -> Void) {
        let run = { [weak self] in
            guard let self else { return }
            guard self.server.facts(window) != nil else {
                done(.failed("window \(window) closed before action could be sent"))
                self.startNext(for: window)
                return
            }
            let ok = self.server.post(input, to: window, pid: pid)
            done(ok ? .ok : .failed(Self.noInputError))
            self.startNext(for: window)
        }
        if hasActiveWork(for: window) {
            queues[window, default: []].append(QueuedAction(
                kind: .input,
                start: run,
                cancel: { done(.failed(Self.recordingEndedError)) }
            ))
            return
        }
        run()
    }

    private func begin(window: UInt32, pid: Int32, action: Action, done: @escaping (CommandOutcome) -> Void) {
        guard server.isRecordingWithCursor(window), server.facts(window) != nil else {
            resetCursor(for: window)
            done(.failed(Self.recordingEndedError))
            startNext(for: window)
            return
        }
        let session = Session(window: window, pid: pid, done: done)
        active[window] = .session(session)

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
            body()
        }
    }

    private func pruneRecordingWork(for window: UInt32) -> [() -> Void] {
        guard let pending = queues.removeValue(forKey: window) else { return [] }
        var kept: [QueuedAction] = []
        var cancelled: [() -> Void] = []
        var sawRecordingStop = false
        for item in pending {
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
        if !kept.isEmpty { queues[window] = kept }
        return cancelled
    }

    private func cancelSession(_ session: Session) {
        guard !session.finished else { return }
        let cancelled = pruneRecordingWork(for: session.window)
        resetCursor(for: session.window)
        complete(session, session.didPostInput ? .ok : .failed(Self.recordingEndedError), advance: false)
        for cancel in cancelled { cancel() }
        startNext(for: session.window)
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
        if case .session(let current) = active[session.window], current === session {
            active[session.window] = nil
        }
        let callback = session.done
        session.done = nil
        callback?(outcome)
        if advance { startNext(for: session.window) }
    }

    private func startNext(for window: UInt32) {
        guard active[window] == nil, var queue = queues[window], !queue.isEmpty else { return }
        let next = queue.removeFirst()
        if queue.isEmpty { queues[window] = nil } else { queues[window] = queue }
        next.start()
    }
}
