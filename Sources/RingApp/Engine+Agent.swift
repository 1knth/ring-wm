import CoreGraphics
import RingInput
import RingLang
import RingModel
import Foundation

// `agent ...`: an AI agent starts an app and works it, looking at its window and clicking and typing in it,
// while the window is on a workspace the user is not looking at and the user's pointer, front app and key
// window stay as they are. ring is the one to ask because it holds the permissions.

extension Engine {
    func agent(_ command: AgentCommand, targets: [Con]?) -> CommandOutcome {
        switch command {
        case .launch(let app, let arguments):
            let done = awaited()
            launch(app, arguments) { [weak self] pid, problem in
                guard let self, let pid else { return done(.failed(problem ?? "Could not start \(app)")) }
                self.wm.agentPIDs.insert(pid)
                // A window that was taken in before the pid was known here went where any new window goes.
                let workspace = WorkspaceTarget.name(WindowManager.agentWorkspace)
                self.run(CommandList([CommandGroup(criteria: Criteria([.pid(pid)]),
                                                   commands: [.moveToWorkspace(workspace, noAutoBackAndForth: true)])]))
                done(CommandOutcome(success: true, error: nil, pid: pid))
            }
            return .ok
        case .release:
            // Every app an agent worked believes it is the active one until it is told otherwise.
            for record in wm.records.values where record.stage == .managed && wm.agentPIDs.contains(record.pid) {
                wm.server.post(.active(false), to: record.id, pid: record.pid)
            }
            return .ok
        case .windows(let asked):
            let pids = asked.map { [Int32($0)] } ?? wm.agentPIDs.sorted()
            let windows = pids.flatMap { pid in
                wm.server.windows(of: pid).sorted { $0.key < $1.key }.map { id, facts in
                    AgentWindow(id: id, pid: pid, frame: facts.frame, level: facts.level,
                                title: tree.con(window: id)?.window?.title ?? "")
                }
            }
            return CommandOutcome(success: true, error: nil, windows: windows)
        default:
            break
        }

        var windows = resolved(targets).compactMap(\.window).map { (id: $0.id, pid: $0.pid) }
        // A menu, a popup or a panel is a window that is not in the tree. `[id=...]` names one.
        if windows.isEmpty, let named, let pid = wm.server.facts(named)?.pid {
            windows = [(named, pid)]
        }
        guard windows.count == 1, let window = windows.first else {
            return .failed("\(Command.agent(command)) needs one window, and \(windows.count) were named")
        }
        switch command {
        case .record(nil):
            wm.server.stopRecording(window.id, completion: { [done = awaited()] problem in
                done(problem.map(CommandOutcome.failed) ?? .ok)
            })
            return .ok
        case .shot(let path, _), .record(let path?):
            let file = NSString(string: path).expandingTildeInPath
            guard file.hasPrefix("/") else { return .failed("\(Command.agent(command)) needs a full path") }
            let done = { [done = awaited()] (problem: String?) in done(problem.map(CommandOutcome.failed) ?? .ok) }
            if case .shot(_, let native) = command {
                wm.server.capture(window.id, to: file, native: native, completion: done)
            } else {
                wm.server.record(window.id, to: file, completion: done)
            }
            return .ok
        default:
            break
        }

        // Input goes only to apps an agent started, so that none is typed into the user's own by mistake.
        guard wm.agentPIDs.contains(window.pid) else {
            return .failed("window \(window.id) belongs to \(wm.appIdentity(window.pid).name), which agent launch did not start")
        }
        let input: AgentInput
        switch command {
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
        case .launch, .shot, .record, .windows, .release:
            return .ok
        }
        guard wm.server.post(input, to: window.id, pid: window.pid) else {
            return .failed("This macOS has no way to send input to a window that is not in front")
        }
        return .ok
    }
}
