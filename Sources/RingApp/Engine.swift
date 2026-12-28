import CoreGraphics
import RingLang
import RingModel
import Foundation

// The command runner: i3's commands, carried out. A command string is parsed by RingLang; here each command
// finds the containers it acts on and is turned into operations on the tree, or into something ring does
// itself (exec, mode, reload). The tree operations are in Engine+Tree.swift.

/// What became of one command, as i3's RUN_COMMAND reports it.
struct CommandOutcome: Equatable {
    var success: Bool
    var error: String?
    var pid: Int32?
    var windows: [AgentWindow]?
    var sessions: [AgentSession]?

    static let ok = CommandOutcome(success: true, error: nil)
    static func failed(_ message: String) -> CommandOutcome { CommandOutcome(success: false, error: message) }

    var json: [String: Any] {
        var json: [String: Any] = ["success": success]
        if let error { json["error"] = error }
        if let pid { json["pid"] = Int(pid) }
        if let windows { json["windows"] = windows.map(\.json) }
        if let sessions { json["sessions"] = sessions.map(\.json) }
        return json
    }
}

/// The outcomes of one command string that are not known when its commands have run: `agent launch` waits
/// for the app to start, `agent shot` for the picture and `agent record` for the file. The reply is held back until they are in.
private final class LateOutcomes {
    /// The place in the reply of the command that is running.
    var index = 0
    var outcomes: [Int: CommandOutcome] = [:]
    var waiting = 0
    var finish: (() -> Void)?
}

final class Engine {
    unowned let wm: WindowManager

    // What only the app as a whole can do.
    /// Reads the config again. Returns what went wrong, nil when it loaded.
    var reload: () -> String? = { nil }
    var restart: () -> Void = {}
    var exit: () -> Void = {}
    /// Switches the binding mode. False when there is no such mode.
    var setMode: (String) -> Bool = { _ in false }
    var exec: (String) -> Void = { Exec.spawn($0) }
    /// Quits an app, for `kill client`.
    var terminate: (Int32) -> Void = { _ in }
    var signalTerm: (Int32) -> Void = { _ in }
    var processClock: () -> TimeInterval = { Date().timeIntervalSince1970 }
    /// `bar mode` and `bar hidden_state`: changes a bar's stored settings. False when there is no such bar.
    var changeBar: (Command) -> Bool = { _ in false }
    /// `agent launch`: starts a new instance of an app, by name, bundle identifier or path, with its command
    /// line arguments, without bringing it to the front. Completes with its pid, or with what went wrong.
    var launch: (String, [String], @escaping (Int32?, String?) -> Void) -> Void = { _, _, done in
        done(nil, "cannot start apps")
    }
    /// `agent key`: the key a name stands for on the keyboard layout in use.
    var keyCode: (String) -> CGKeyCode? = { _ in nil }
    private var late: LateOutcomes?
    /// The window the running command's criteria name by number, which need not be one in the tree. See `agent`.
    var named: UInt32?
    let pointerAnimator: AgentPointerAnimator
    var pendingLaunches: [UUID: PendingAgentLaunch] = [:]
    var activeClosings: [UUID: AgentClosingOperation] = [:]
    var activeKeyboardWaits: [UUID: (window: UInt32, pid: Int32, wait: KeyboardWait)] = [:]

    init(wm: WindowManager) {
        self.wm = wm
        self.pointerAnimator = AgentPointerAnimator(server: wm.server, scheduler: wm.scheduler)
        self.pointerAnimator.refusal = { [weak self] window, pid in
            self?.refusalToAct(window: window, pid: pid)
        }
    }

    var tree: Tree { wm.tree }

    // MARK: Running

    /// Parses and runs a command string. The reply is i3's: one object per command, or a single parse error.
    /// It is given before this returns, except after `agent launch` and `agent shot`, which take a moment.
    func run(_ text: String, client: UInt64? = nil, reply: @escaping ([[String: Any]]) -> Void) {
        let list: CommandList
        do {
            list = try CommandParser.parse(text)
        } catch {
            Log.debug("command '\(text)': \(error.message)")
            return reply([["success": false, "parse_error": true, "error": error.message, "input": error.input,
                           "errorposition": error.pointer]])
        }
        let late = LateOutcomes()
        self.late = late
        var outcomes = run(list, client: client)
        self.late = nil
        late.finish = {
            for (index, outcome) in late.outcomes { outcomes[index] = outcome }
            reply(outcomes.map(\.json))
        }
        if late.waiting == 0 { late.finish?() }
    }

    /// For a command whose outcome comes later: what to call with it, once. Until then it counts as done.
    /// A command string's reply waits for it; a key binding has nobody to tell.
    func awaited() -> (CommandOutcome) -> Void {
        guard let late else { return { _ in } }
        let index = late.index
        late.waiting += 1
        return { outcome in
            if let error = outcome.error { Log.debug("command \(index + 1): \(error)") }
            late.outcomes[index] = outcome
            late.waiting -= 1
            if late.waiting == 0 { late.finish?() }
        }
    }

    /// Runs parsed commands. With `con`, commands without criteria act on that container instead of the
    /// focused one, as for the window a `for_window` rule matched.
    @discardableResult
    func run(_ list: CommandList, on con: Con? = nil, client: UInt64? = nil) -> [CommandOutcome] {
        var outcomes: [CommandOutcome] = []
        for group in list.groups {
            // Each command of a group starts from the same containers: the ones the criteria matched when the
            // group began, as in i3.
            var targets: [Con]?
            named = group.criteria?.criteria.lazy.compactMap { if case .id(let id) = $0 { id } else { nil } }.first
            if let criteria = group.criteria {
                if criteria.criteria.count == 1 {
                    switch criteria.criteria[0] {
                    case .id(let id):
                        if let match = tree.con(window: id), match.kind == .con || match.kind == .floatingCon {
                            targets = [match]
                        } else {
                            targets = []
                        }
                    case .conID(.value(let id)):
                        if let match = tree.con(id: id), match.kind == .con || match.kind == .floatingCon {
                            targets = [match]
                        } else {
                            targets = []
                        }
                    case .conID(.focused):
                        if tree.focused.kind == .con || tree.focused.kind == .floatingCon {
                            targets = [tree.focused]
                        } else {
                            targets = []
                        }
                    default:
                        let focused = Candidates.focused(tree)
                        let matched = criteria.filter(Candidates.all(tree), focused: focused)
                        targets = matched.compactMap { tree.con(id: $0.conID) }
                    }
                } else {
                    let focused = Candidates.focused(tree)
                    let matched = criteria.filter(Candidates.all(tree), focused: focused)
                    targets = matched.compactMap { tree.con(id: $0.conID) }
                }
            } else if let con {
                targets = [con]
            }
            for command in group.commands {
                late?.index = outcomes.count
                let outcome = execute(command, targets: targets, client: client)
                if let error = outcome.error { Log.debug("command '\(command)': \(error)") }
                outcomes.append(outcome)
            }
        }
        wm.scheduleCommit()
        return outcomes
    }

    // MARK: One command

    private func execute(_ command: Command, targets: [Con]?, client: UInt64?) -> CommandOutcome {
        switch command {
        case .exec(let line, _):
            exec(line)
            return .ok
        case .mode(let name):
            return setMode(name) ? .ok : .failed("Mode \"\(name)\" not found")
        case .reload:
            if let problem = reload() { return .failed(problem) }
            return .ok
        case .restart:
            restart()
            return .ok
        case .exit:
            exit()
            return .ok
        case .nop:
            return .ok
        case .debuglog(let argument):
            switch argument {
            case .on: Log.verbose = true
            case .off: Log.verbose = false
            case .toggle: Log.verbose.toggle()
            }
            return .ok
        case .shmlog:
            // i3's shared-memory log has no counterpart; the log file is always written.
            return .ok
        case .titleWindowIcon:
            return .ok
        case .barMode, .barHiddenState:
            return changeBar(command) ? .ok : .failed("No such bar")
        case .open:
            return .failed("open is not supported: ring has no placeholder containers")
        case .appendLayout:
            return .failed("append_layout is not supported")
        case .kill(let mode):
            return kill(mode, targets: targets)
        case .reserve(let space):
            guard let client else {
                return .failed("reserve lasts as long as the IPC connection that sends it, so it does not work from a key binding or the config")
            }
            tree.clientReserved[client] = space
            return .ok
        case .agent(let command):
            return agent(command, targets: targets)
        default:
            return executeOnTree(command, targets: targets)
        }
    }

    /// The containers a command acts on: what the criteria matched, or the focused container.
    func resolved(_ targets: [Con]?) -> [Con] {
        if let targets { return targets }
        return tree.focused.kind == .root ? [] : [tree.focused]
    }

    /// `kill`: asks each window to close, as its close button would. `kill client` quits the app.
    private func kill(_ mode: KillMode, targets: [Con]?) -> CommandOutcome {
        var windows: [WindowInfo] = []
        for con in resolved(targets) {
            windows += ([con] + con.descendants).compactMap(\.window)
        }
        guard !windows.isEmpty else {
            return targets == nil ? .failed("No window to kill") : .ok
        }
        switch mode {
        case .client:
            for pid in Set(windows.map(\.pid)) { terminate(pid) }
        case .window:
            for window in windows {
                wm.apps.close(window.id, pid: window.pid) { closed in
                    if !closed { Log.info("\(window.appName): window \(window.id) has no close button to press") }
                }
            }
        }
        return .ok
    }
}
