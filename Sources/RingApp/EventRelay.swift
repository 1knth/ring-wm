import RingIPC
import RingLang
import RingModel
import RingRender
import Foundation

// What happened, told to whoever listens: subscribers on the IPC socket get i3's events, and the config's
// `on <event> exec` lines run their commands.

final class EventRelay {
    private let ipc: IPCService
    private let scheduler: Scheduler
    private let tree: () -> Tree
    var hooks: [EventHook] = []
    /// Starts a shell command with extra environment. Replaced in tests.
    var spawn: (String, [String: String]) -> Void = { Exec.spawn($0, extra: $1) }

    /// Hook runs waiting to start, by hook. A burst of events (a terminal retitling its window on every key)
    /// runs a hook once, with the last event's values.
    private var waiting: [Int: (environment: [String: String], work: ScheduledWork)] = [:]
    /// How long a hook waits for more events of its kind before it runs.
    static let settleTime: TimeInterval = 0.03

    init(ipc: IPCService, scheduler: Scheduler, tree: @escaping () -> Tree) {
        self.ipc = ipc
        self.scheduler = scheduler
        self.tree = tree
    }

    // MARK: Events

    /// The tree's events of one commit.
    func relay(_ events: [TreeEvent]) {
        let tree = tree()
        for event in events {
            let kind: EventHook.Event
            var environment: [String: String] = [:]
            switch event {
            case .workspace(let change, _, let old):
                kind = .workspace
                environment["RING_CHANGE"] = change.rawValue
                environment["RING_PREV_WORKSPACE"] = old?.name ?? ""
            case .window(let change, _):
                kind = .window
                environment["RING_CHANGE"] = change.rawValue
            case .output:
                kind = .output
                environment["RING_CHANGE"] = "unspecified"
            }
            let wanted = IPCEventType(name: kind.rawValue)
            if let wanted, ipc.hasSubscribers(for: wanted) {
                ipc.send(wanted, data: I3JSON.eventData(event, in: tree))
            }
            runHooks(kind, environment)
        }
    }

    func modeChanged(to name: String, pangoMarkup: Bool) {
        ipc.send(.mode, ["change": name, "pango_markup": pangoMarkup])
        runHooks(.mode, ["RING_CHANGE": name, "RING_MODE": name])
    }

    func bindingRan(_ binding: Binding) {
        if ipc.hasSubscribers(for: .binding) {
            var mask: [String] = []
            if binding.modifiers.contains(.shift) { mask.append("shift") }
            if binding.modifiers.contains(.control) { mask.append("ctrl") }
            if binding.modifiers.contains(.option) { mask.append("Mod1") }
            if binding.modifiers.contains(.command) { mask.append("Mod4") }
            var code = 0
            var symbol: Any = NSNull()
            var type = "keyboard"
            switch binding.trigger {
            case .keysym(let name): symbol = name
            case .keycode(let number): code = number
            case .button(let number):
                code = number
                type = "mouse"
            }
            ipc.send(.binding, ["change": "run",
                                "binding": ["command": binding.command, "event_state_mask": mask, "input_code": code,
                                            "symbol": symbol, "input_type": type] as [String: Any]])
        }
        runHooks(.binding, ["RING_CHANGE": "run"])
    }

    /// ring is going away. The hooks start at once: there is no later.
    func shuttingDown(_ change: String) {
        ipc.send(.shutdown, ["change": change])
        for hook in hooks where hook.event == .shutdown {
            spawn(hook.command, environment(for: .shutdown, ["RING_CHANGE": change]))
        }
    }

    func ticked(_ payload: String) {
        runHooks(.tick, ["RING_CHANGE": payload])
    }

    // MARK: Hooks

    private func environment(for event: EventHook.Event, _ extra: [String: String]) -> [String: String] {
        let tree = tree()
        var environment = extra
        environment["RING_EVENT"] = event.rawValue
        environment["RING_WORKSPACE"] = tree.focusedWorkspace?.name ?? ""
        environment["RING_OUTPUT"] = tree.focusedOutput?.name ?? ""
        return environment
    }

    private func runHooks(_ event: EventHook.Event, _ extra: [String: String]) {
        for (index, hook) in hooks.enumerated() where hook.event == event {
            var values = environment(for: event, extra)
            // A change of focus is what a bar wants to hear about. The events that come with it in the same
            // moment (the workspace that was left turning up empty, a title) do not replace it.
            if let earlier = waiting[index]?.environment, earlier["RING_CHANGE"] == "focus", values["RING_CHANGE"] != "focus" {
                values["RING_CHANGE"] = "focus"
                values["RING_PREV_WORKSPACE"] = earlier["RING_PREV_WORKSPACE"]
            }
            waiting[index]?.work.cancel()
            let work = scheduler.after(Self.settleTime) { [weak self] in
                guard let self, let run = self.waiting.removeValue(forKey: index) else { return }
                self.spawn(hook.command, run.environment)
            }
            waiting[index] = (values, work)
        }
    }

    /// Drops hook runs that have not started, for a config reload.
    func cancelWaiting() {
        for run in waiting.values { run.work.cancel() }
        waiting = [:]
    }
}
