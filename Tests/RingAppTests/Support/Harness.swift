import CoreGraphics
import RingLang
import RingModel
import RingPolicy
import RingRender
import RingTree
import Foundation
import Testing
@testable import RingApp

/// A window manager on a simulated desktop with a clock the test turns.
final class Harness {
    let desktop: FakeDesktop
    let overlays = FakeOverlays()
    let input = FakeInput()
    let wm: WindowManager
    let engine: Engine
    /// The shell commands `exec` would have started.
    private(set) var executed: [String] = []
    private(set) var reloads = 0
    private(set) var launchArguments: [String] = []

    let scheduler: VirtualScheduler

    /// A second window manager on the desktop of an earlier one, as after a restart.
    convenience init(continuing earlier: Harness, config: String = "") {
        self.init(config: config, desktop: earlier.desktop)
    }

    convenience init(config: String = "", displays: [FakeDesktop.Display]? = nil) {
        let scheduler = VirtualScheduler()
        self.init(config: config, desktop: FakeDesktop(scheduler: scheduler, displays: displays))
    }

    private init(config: String, desktop: FakeDesktop) {
        self.scheduler = desktop.scheduler
        self.desktop = desktop
        overlays.desktop = desktop
        let loaded = ConfigLoader.parse(config, path: "/config", fileSystem: .inMemory([:]))
        precondition(loaded.errors.isEmpty, "config errors: \(loaded.errors)")
        wm = WindowManager(server: desktop.server, apps: desktop.accessibility, overlays: overlays, input: input,
                           scheduler: scheduler, config: loaded,
                           displays: { [unowned desktop] in
                               desktop.displays.enumerated().map { index, display in
                                   OutputInfo(name: display.key, uuid: display.key, frame: display.frame, visibleFrame: display.frame,
                                              isPrimary: index == 0, scale: 2)
                               }
                           },
                           appIdentity: { [unowned desktop] pid in
                               let app = desktop.apps[pid]
                               return (app?.name ?? "?", app?.bundleID ?? "")
                           },
                           processStart: { [unowned desktop] pid in desktop.apps[pid]?.startedAt },
                           ownPID: FakeDesktop.ringPID)
        engine = Engine(wm: wm)
        wm.run = { [unowned self] commands, con in self.engine.run(commands, on: con) }
        wm.onBinding = { [unowned self] binding in self.engine.run(binding.commands) }
        engine.exec = { [unowned self] line in self.executed.append(line) }
        engine.setMode = { [unowned self] name in self.input.setMode(name) }
        engine.reload = { [unowned self] in
            self.reloads += 1
            return nil
        }
        engine.terminate = { [unowned desktop] pid in desktop.terminate(pid) }
        engine.signalTerm = { [unowned desktop] pid in desktop.signalTerm(pid) }
        engine.processClock = { [unowned desktop] in desktop.scheduler.now }
        engine.launch = { [unowned self, unowned desktop] name, arguments, done in
            self.launchArguments = arguments
            // The app is up a moment after it was asked for.
            let pid = name == "Nowhere" ? nil : desktop.launch(name)
            desktop.scheduler.after(0.05) { done(pid, pid == nil ? "No app named \"\(name)\"" : nil) }
        }
        engine.keyCode = { ["a": 0, "return": 36, "tab": 48, "down": 125][$0.lowercased()] }
    }

    /// Runs a command string as `ring msg` would and lets the screen follow. True when every command
    /// succeeded.
    @discardableResult
    func run(_ command: String, sourceLocation: Testing.SourceLocation = #_sourceLocation) -> Bool {
        reply(to: command).allSatisfy { $0["success"] as? Bool == true }
    }

    /// The reply to a command string, once the screen has followed and every command is done.
    func reply(to command: String) -> [[String: Any]] {
        var reply: [[String: Any]]?
        engine.run(command) { reply = $0 }
        settle()
        // An agent command that waits for an app to start or for a picture.
        if reply == nil { wait(0.2) }
        return reply ?? []
    }

    /// Presses a bound key, written as in the config after variables: "Mod1+Shift+h".
    func press(_ keys: String, sourceLocation: Testing.SourceLocation = #_sourceLocation) {
        #expect(input.press(keys), "no binding for \(keys) in mode \(input.mode)", sourceLocation: sourceLocation)
        settle()
    }

    /// Starts the window manager and lets it take in the windows that are open.
    func start() {
        wm.start()
        settle()
    }

    func settle() { scheduler.settle() }

    /// What ring would write to its state file now, through the same codec.
    func saved() throws -> Data {
        try JSONEncoder().encode(SavedState(session: "test", tree: RingRender.snapshot(of: tree), stages: wm.stages,
                                            parked: wm.parked.mapValues(SavedParked.init), hints: wm.suspendHints,
                                            agents: wm.agents.mapValues(\.startedAt),
                                            agentSlots: wm.agents.compactMapValues(\.slot),
                                            mode: input.mode, hiddenPIDs: wm.ringHiddenPIDs.sorted()))
    }

    /// The desktop a state file describes, for this window manager to start from.
    func restored(_ data: Data) throws -> RestoredDesktop {
        try JSONDecoder().decode(SavedState.self, from: data).desktop(settings: tree.settings)
    }

    /// The user presses the left mouse button at a point and holds it.
    func pressMouse(at point: CGPoint) {
        desktop.cursor = point
        desktop.isLeftMouseDown = true
        input.onAction?(.leftMouseDown(at: point))
    }

    /// The user lets the left mouse button go where the pointer is.
    func releaseMouse() {
        desktop.isLeftMouseDown = false
        input.onAction?(.leftMouseUp(at: desktop.cursor))
        settle()
    }

    /// Lets time pass, for answers and deadlines.
    func wait(_ seconds: TimeInterval) { scheduler.advance(by: seconds) }

    var tree: Tree { wm.tree }

    /// The tree on one line; see `Tree.dump`.
    var dump: String { tree.dump() }

    /// The container of a window.
    func con(_ window: UInt32) -> Con { tree.con(window: window)! }

    /// Shows a workspace as a command would and lets the screen follow.
    func show(_ name: String) {
        tree.show(workspace: tree.workspace(named: name)!)
        wm.scheduleCommit()
        settle()
    }

    /// The Space a display keeps windows on that are in a workspace but not to be seen in it. Without stages,
    /// every hidden window.
    func backstage(_ display: String = "A") -> UInt64? { wm.stages.backstage[display] }
    /// The Space the Dock has a display on.
    func home(_ display: String = "A") -> UInt64? { wm.stages.home[display] }
    /// The Space a workspace has to itself.
    func stage(_ workspace: String) -> UInt64? { tree.workspace(named: workspace).flatMap { wm.stages.stage[$0.id] } }

    /// The border windows that are not on the Space of the window they surround, by that window.
    var strayBorders: [UInt32: UInt64] {
        var strays: [UInt32: UInt64] = [:]
        for border in overlays.windows {
            guard let wanted = wm.wantedSpaces[border.target], let space = desktop.panels[border.id], space != wanted else { continue }
            strays[border.target] = space
        }
        return strays
    }

    /// Fails the test when the tree is unsound, the window manager did something it must never do, or a border
    /// is not with its window a moment later.
    func expectSound(sourceLocation: Testing.SourceLocation = #_sourceLocation) {
        let problems = tree.validate()
        #expect(problems.isEmpty, "\(problems.joined(separator: "; ")) in \(dump)", sourceLocation: sourceLocation)
        #expect(desktop.violations.isEmpty, "\(desktop.violations)", sourceLocation: sourceLocation)
        scheduler.advance(by: 0.4)
        #expect(strayBorders.isEmpty, "borders away from their windows: \(strayBorders)", sourceLocation: sourceLocation)
    }
}
