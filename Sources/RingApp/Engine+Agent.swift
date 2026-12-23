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
        case .launch(let app, let arguments):
            launchForAgent(app, arguments)
            return .ok
        case .windows(let asked):
            let pids = asked.map { [Int32($0)] } ?? wm.agents.keys.sorted()
            return CommandOutcome(success: true, error: nil, windows: wm.windows(ofApps: pids))
        case .release:
            // Every app an agent worked believes it is the active one until it is told otherwise.
            for record in wm.records.values where record.stage == .managed && wm.agents[record.pid] != nil {
                wm.server.post(.active(false), to: record.id, pid: record.pid)
            }
            return .ok
        case .look(let look):
            return withOneWindow(targets, for: command) { self.look(look, at: $0) }
        case .act(let action):
            return withOneWindow(targets, for: command) { self.act(action, on: $0) }
        }
    }

    private func launchForAgent(_ app: String, _ arguments: [String]) {
        let done = awaited()
        launch(app, arguments) { [weak self] pid, problem in
            guard let self, let pid else { return done(.failed(problem ?? "Could not start \(app)")) }
            guard self.wm.adoptAgent(pid) else { return done(.failed("\(app) quit as soon as it started")) }
            // A window that was taken in before the pid was known here went where any new window goes.
            let workspace = WorkspaceTarget.name(WindowManager.agentWorkspace)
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
        switch look {
        case .shot(let path, let native):
            guard let file = file(path) else { return needsFullPath }
            wm.server.capture(window.id, to: file, native: native, completion: finish())
        case .record(let path):
            guard let file = file(path) else { return needsFullPath }
            wm.server.record(window.id, to: file, completion: finish())
        case .stopRecording:
            wm.server.stopRecording(window.id, completion: finish())
        }
        return .ok
    }

    private func act(_ action: AgentAction, on window: TargetWindow) -> CommandOutcome {
        // Input goes only to apps an agent started, so that none is typed into the user's own by mistake.
        guard wm.agents[window.pid] != nil else {
            return .failed("window \(window.id) belongs to \(wm.appIdentity(window.pid).name), which agent launch did not start")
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
        guard wm.server.post(input, to: window.id, pid: window.pid) else {
            return .failed("This macOS has no way to send input to a window that is not in front")
        }
        return .ok
    }
}
