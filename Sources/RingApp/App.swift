import AppKit
import RingAX
import RingIPC
import RingLang
import RingModel
import RingPolicy
import RingRender
import RingTrace
import RingTree

// ring as a running app: the pieces put together. The window manager, the command runner, the socket, the
// menu bar item, the saved state, and what happens on reload, restart and exit.

/// The container of a window that is out of the tree for a while, as it is written to disk.
struct SavedParked: Codable {
    var place: PlacementHint
    /// The window's container, inside its floating container when it floated.
    var container: TreeSnapshot.Node

    init(_ kept: Parked) {
        place = kept.place
        container = RingRender.snapshot(of: kept.top)
    }

    /// The container rebuilt, and the highest container id in it.
    func restored() throws -> (kept: Parked, highestID: ConID) {
        let rebuilt = try RingRender.restoreWindowContainer(container)
        // `Parked` takes hold of the floating container while `rebuilt` still has it.
        return withExtendedLifetime(rebuilt.top) { (Parked(con: rebuilt.con, place: place), rebuilt.highestID) }
    }
}

/// What is written to disk so that a restart, or a crash, loses nothing.
struct SavedState: Codable {
    /// The WindowServer session the window numbers and Space ids belong to.
    var session: String
    var tree: TreeSnapshot
    var stages: Stages
    /// The containers of the windows that are minimized or whose app is hidden, by window.
    var parked: [UInt32: SavedParked]
    /// Where such windows were, from a ring that kept places and not containers.
    var hints: [UInt32: PlacementHint]
    var agents: [Int32: TimeInterval]
    var agentSlots: [Int32: String]?
    var mode: String
    var hiddenPIDs: [Int32]?

    init(session: String, tree: TreeSnapshot, stages: Stages, parked: [UInt32: SavedParked], hints: [UInt32: PlacementHint],
         agents: [Int32: TimeInterval], agentSlots: [Int32: String]? = nil, mode: String, hiddenPIDs: [Int32]? = nil) {
        self.session = session
        self.tree = tree
        self.stages = stages
        self.parked = parked
        self.hints = hints
        self.agents = agents
        self.agentSlots = agentSlots?.isEmpty == true ? nil : agentSlots
        self.mode = mode
        self.hiddenPIDs = hiddenPIDs
    }

    private enum CodingKeys: String, CodingKey {
        case session, tree, stages, roles, parked, hints, agents, agentSlots, mode, hiddenPIDs
    }

    /// The saved desktop for a window manager to start from. A kept container that cannot go back into the
    /// tree (it does not hold a window, or one of its ids is in use) leaves its place.
    func desktop(settings: TreeSettings) throws -> RestoredDesktop {
        var desktop = RestoredDesktop(tree: try restore(tree, settings: settings), stages: stages, hints: hints,
                                      agents: agents, agentSlots: agentSlots ?? [:],
                                      hiddenPIDs: Set(hiddenPIDs ?? []))
        for (window, saved) in parked {
            guard let rebuilt = try? saved.restored(),
                  [rebuilt.kept.con, rebuilt.kept.top].allSatisfy({ desktop.tree.con(id: $0.id) == nil }),
                  desktop.tree.con(window: window) == nil else {
                desktop.hints[window] = saved.place
                continue
            }
            desktop.tree.reserveIDs(through: rebuilt.highestID)
            desktop.parked[window] = rebuilt.kept
        }
        return desktop
    }

    /// What a ring from before stages wrote in place of `stages`: one home and one hidden Space per display.
    private struct Roles: Decodable {
        var home: [String: UInt64]
        var stash: [String: UInt64]
        var created: Set<UInt64>
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        session = try container.decode(String.self, forKey: .session)
        tree = try container.decode(TreeSnapshot.self, forKey: .tree)
        parked = try container.decodeIfPresent([UInt32: SavedParked].self, forKey: .parked) ?? [:]
        hints = try container.decodeIfPresent([UInt32: PlacementHint].self, forKey: .hints) ?? [:]
        agents = try container.decodeIfPresent([Int32: TimeInterval].self, forKey: .agents) ?? [:]
        agentSlots = try container.decodeIfPresent([Int32: String].self, forKey: .agentSlots)
        mode = try container.decode(String.self, forKey: .mode)
        hiddenPIDs = try container.decodeIfPresent([Int32].self, forKey: .hiddenPIDs)
        if let stages = try container.decodeIfPresent(Stages.self, forKey: .stages) {
            self.stages = stages
        } else {
            // The tree is as good as ever. Its windows are on the two Spaces of old and move to their
            // workspaces' own on the first commit.
            let roles = try container.decode(Roles.self, forKey: .roles)
            stages = Stages(home: roles.home, backstage: roles.stash, created: roles.created)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(session, forKey: .session)
        try container.encode(tree, forKey: .tree)
        try container.encode(stages, forKey: .stages)
        try container.encode(parked, forKey: .parked)
        try container.encode(hints, forKey: .hints)
        try container.encode(agents, forKey: .agents)
        try container.encodeIfPresent(agentSlots, forKey: .agentSlots)
        try container.encode(mode, forKey: .mode)
        try container.encodeIfPresent(hiddenPIDs, forKey: .hiddenPIDs)
    }
}

final class Ring: NSObject, NSApplicationDelegate, IPCResponder {
    static var version: String {
        resolveVersion(
            infoVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            bundleURL: Bundle.main.bundleURL,
            executableURL: Bundle.main.executableURL
        )
    }

    static func resolveVersion(
        infoVersion: String?,
        bundleURL: URL,
        executableURL: URL?
    ) -> String {
        if let infoVersion, !infoVersion.isEmpty, infoVersion != "VERSION" {
            return infoVersion
        }
        if let appURL = Updater.resolvedAppBundleURL(bundleURL: bundleURL, executableURL: executableURL),
           let bundled = Updater.bundleVersion(at: appURL) {
            return bundled
        }
        return "dev"
    }

    /// Set in the environment of a ring that was started by `restart`.
    static let restartMarker = "RING_RESTARTED"

    private let configPath: String?
    /// Started with `--replace`: a ring that is already running is asked to step aside.
    private let replace: Bool
    private let noAutostart: Bool
    /// This ring took over from another one, which left its tree and the windows as they were.
    private var tookOver = false
    private var loaded: LoadedConfig
    private let scheduler = MainScheduler()
    private let onboarding = Onboarding()
    private let updater = Updater()
    private let stateFile = StateFile<SavedState>(name: "state.json")

    private var server: SkyLightServer!
    private var accessibility: AXBridge!
    private var overlays: OverlayBridge!
    private var input: InputBridge!
    private var wm: WindowManager!
    private var engine: Engine!
    private var ipc: IPCService!
    private var relay: EventRelay!
    private var statusItem: StatusItem!
    private var borderCustomizer: BorderCustomizer?
    private var lastAnimationDuration = BorderConfigPatcher.defaultAnimationDuration
    private var displayMonitor: DisplayMonitor?
    private var watchdog: WatchdogClient?
    private var observers: [NSObjectProtocol] = []
    private var signals: [DispatchSourceSignal] = []
    private var pendingSave: ScheduledWork?
    private var tapRetry: ScheduledWork?
    private var updateCheckTimer: ScheduledWork?
    private var tapWaits = false
    private var runState: StatusSnapshot.RunState = .stopped
    private var startError: String?
    private var isShuttingDown = false
    private var leaving: [() -> Void] = []
    private var activity: NSObjectProtocol?
    private var statusRefreshScheduled = false
    private let saveQueue = DispatchQueue(label: "ring.state.save", qos: .utility)
    private var cachedTilerWarning: String?
    private var tilerCheckedAt: TimeInterval = -.infinity
    private var tilerCheckInFlight = false

    init(configPath: String?, replace: Bool = false, noAutostart: Bool = false) {
        self.configPath = configPath
        self.replace = replace
        self.noAutostart = noAutostart
        loaded = ConfigLoader.load(path: configPath)
        super.init()
        onboarding.configPath = { [weak self] in self?.loaded.path ?? "" }
    }

    /// Runs ring as an app. Does not return.
    static func launch(configPath: String?, replace: Bool = false, noAutostart: Bool = false) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let ring = Ring(configPath: configPath, replace: replace, noAutostart: noAutostart)
        app.delegate = ring
        withExtendedLifetime(ring) { app.run() }
        exit(0)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.redirectToFileIfDetached()
        Log.info("ring \(Self.version) starting, config \(loaded.path.isEmpty ? "(built in)" : loaded.path)")
        for problem in loaded.problems { Log.error("config: \(problem)") }
        onboarding.run(asksAutoSwoosh: loaded.config.hideMethod != .corner) { [weak self] in self?.start(initial: true) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if onboarding.isVisible {
            onboarding.focusIfVisible()
            return true
        }
        let hasFinishedFirstStart = statusItem != nil
        if hasFinishedFirstStart, runState == .stopped { toggleRunning() }
        return true
    }

    // MARK: Start

    private func start(initial: Bool) {
        guard wm == nil else { return }
        if !initial {
            loaded = ConfigLoader.load(path: configPath)
            for problem in loaded.problems { Log.error("config: \(problem)") }
        }
        isShuttingDown = false
        tookOver = false
        startError = nil
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Window management"
        )
        server = SkyLightServer(scheduler: scheduler)
        accessibility = AXBridge(scheduler: scheduler)
        overlays = OverlayBridge()
        input = InputBridge()
        input.shouldReenable = { [weak self] in self?.accessibility?.isTrusted ?? false }
        input.onGestureTapFailed = {
            Log.warn("trackpad swipe is off: gesture event tap could not start (key bindings remain active)")
        }

        // Before the socket: a ring that can be found there can be asked to go.
        watchSignals()
        ipc = IPCService(path: loaded.config.ipcSocket.map { ConfigLoader.absolute($0) } ?? IPCSocketPath.defaultPath())
        do {
            try openSocket(allowReplace: initial && replace)
        } catch IPCServerError.addressInUse {
            Log.error("another ring is running on \(ipc.path)" + (initial && replace ? " and did not step aside" : "; ring --replace takes over from it"))
            if initial { exit(1) }
            failStart("Another ring is already running")
            return
        } catch {
            Log.error("cannot open the socket \(ipc.path): \(error)")
            if initial { exit(1) }
            failStart("Cannot open IPC socket")
            return
        }
        Exec.socketPath = ipc.path

        wm = WindowManager(server: server, apps: accessibility, overlays: overlays, input: input, scheduler: scheduler,
                           config: loaded, displays: { Displays.current() },
                           appIdentity: { pid in
                               let app = NSRunningApplication(processIdentifier: pid)
                               return (app?.localizedName ?? "", app?.bundleIdentifier ?? "")
                           },
                           processStart: Session.processStart)
        wm.reducesMotion = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        if let only = ProcessInfo.processInfo.environment["RING_ONLY"] {
            wm.onlyApps = Set(only.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
            Log.warn("RING_ONLY is set: managing only windows of \(only.isEmpty ? "no app" : only)")
        }
        engine = Engine(wm: wm)
        relay = EventRelay(ipc: ipc, scheduler: scheduler, tree: { [unowned self] in self.wm.tree })
        relay.hooks = loaded.config.eventHooks
        wire()

        runState = .running
        updater.onStateChange = { [weak self] in self?.statusItem?.refresh() }
        if statusItem == nil {
            statusItem = StatusItem(
                snapshot: { [unowned self] in self.snapshot() },
                run: { [unowned self] in self.engine.run($0) { _ in } },
                openBorders: { [unowned self] anchor in self.openBorderCustomizer(from: anchor) },
                toggleAnimations: { [unowned self] in self.toggleAnimations() },
                toggleRunning: { [unowned self] in self.toggleRunning() },
                grantAccess: { [unowned self] in self.onboarding.showPermissionGuide() },
                showShortcuts: { [unowned self] in self.onboarding.showKeybindsGuide() },
                updateAction: { [unowned self] in self.performUpdateAction() },
                quit: { [unowned self] in self.quit() }
            )
        } else {
            statusItem.refresh()
        }
        if !server.start() { Log.warn("WindowServer notifications are not available; windows are found by looking only") }
        if wm.usesSpaces { watchdog = WatchdogClient(statePath: stateFile.url.path, stages: wm.stages) }
        wm.isPausedForPermission = !accessibility.isTrusted
        wm.start(restored: restoredState())
        watchdog?.update(stages: wm.stages)
        keepTap()
        watchTheSystem()
        let startAtLogin = loaded.config.startAtLogin
        DispatchQueue.global(qos: .utility).async { applyStartAtLogin(startAtLogin) }
        refreshTilerWarning()
        scheduleUpdateCheck(after: 10)

        let restarted = !initial || noAutostart || ProcessInfo.processInfo.environment[Self.restartMarker] != nil || tookOver
        unsetenv(Self.restartMarker)
        for entry in loaded.config.exec where entry.always || !restarted { Exec.spawn(entry.command) }
        Log.info("ready: socket \(ipc.path)")
    }

    static func isValidAppBundle(at url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              resolved.pathExtension.lowercased() == "app" else { return false }
        let plistPath = resolved.appendingPathComponent("Contents/Info.plist").path
        var plistIsDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: plistPath, isDirectory: &plistIsDirectory) && !plistIsDirectory.boolValue
    }

    static func resolveLaunchAppURL(
        _ app: String,
        searchFolders: [String] = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            NSHomeDirectory() + "/Applications",
        ],
        bundleLookup: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    ) -> (url: URL?, error: String?) {
        let trimmed = app.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, "No app named \"\(app)\"") }
        if trimmed.contains("/") || trimmed.hasPrefix("~") {
            let expanded = URL(fileURLWithPath: NSString(string: trimmed).expandingTildeInPath).standardizedFileURL
            let resolved = expanded.resolvingSymlinksInPath()
            guard FileManager.default.fileExists(atPath: resolved.path) else {
                return (nil, "No app at \"\(app)\"")
            }
            guard isValidAppBundle(at: resolved) else {
                return (nil, "\"\(app)\" is not a macOS application bundle (.app)")
            }
            return (expanded, nil)
        }
        let name = trimmed.hasSuffix(".app") ? trimmed : trimmed + ".app"
        if let byBundle = bundleLookup(trimmed), isValidAppBundle(at: byBundle) {
            return (byBundle, nil)
        }
        if let found = searchFolders
            .map({ URL(fileURLWithPath: $0).appendingPathComponent(name) })
            .first(where: { isValidAppBundle(at: $0) }) {
            return (found, nil)
        }
        return (nil, "No app named \"\(app)\"")
    }

    private static func launchInBackground(_ app: String, _ arguments: [String],
                                           _ done: @escaping (Int32?, String?) -> Void) {
        let resolved = resolveLaunchAppURL(app)
        guard let found = resolved.url else { return done(nil, resolved.error ?? "No app named \"\(app)\"") }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.createsNewApplicationInstance = true
        configuration.addsToRecentItems = false
        configuration.arguments = arguments
        NSWorkspace.shared.openApplication(at: found, configuration: configuration) { running, error in
            DispatchQueue.main.async { done(running?.processIdentifier, error?.localizedDescription) }
        }
    }

    /// Opens the IPC socket. With `--replace`, a ring that holds it is asked to step aside first.
    private func openSocket(allowReplace: Bool) throws {
        do {
            try ipc.start(responder: self)
        } catch IPCServerError.addressInUse where allowReplace {
            guard Handover.ask(path: ipc.path) else { throw IPCServerError.addressInUse(path: ipc.path) }
            Log.info("asked the running ring to step aside")
            tookOver = true
            try Handover.retry { try ipc.start(responder: self) }
        }
    }

    private func wire() {
        wm.run = { [unowned self] commands, con in _ = self.engine.run(commands, on: con) }
        wm.onBinding = { [unowned self] binding in
            Trace.mark("binding")
            self.relay.bindingRan(binding)
            _ = self.engine.run(binding.commands)
            Trace.mark("command")
            self.wm.commitIfNeeded()
        }
        wm.onTreeEvents = { [unowned self] events in self.relay.relay(events) }
        wm.onCommit = { [unowned self] in
            self.watchdog?.update(stages: self.wm.stages)
            self.scheduleStatusRefresh()
            self.scheduleSave()
            Trace.mark("menu")
        }
        input.onRebind = { [unowned self] problems in
            self.wm.bindingProblems = problems
            self.statusItem?.refresh()
        }
        engine.reload = { [unowned self] in self.reload() }
        engine.restart = { [unowned self] in self.scheduler.soon { self.restart() } }
        engine.exit = { [unowned self] in self.scheduler.soon { self.quit() } }
        engine.setMode = { [unowned self] name in
            guard self.input.setMode(name) else { return false }
            let markup = self.loaded.config.modes.first { $0.name == name }?.pangoMarkup ?? false
            self.relay.modeChanged(to: name, pangoMarkup: markup)
            self.statusItem?.refresh()
            self.scheduleSave()
            return true
        }
        engine.terminate = { pid in NSRunningApplication(processIdentifier: pid)?.terminate() }
        engine.signalTerm = { pid in
            guard pid > 0 else { return }
            _ = kill(pid, SIGTERM)
        }
        engine.changeBar = { [unowned self] command in self.changeBar(command) }
        engine.launch = { app, arguments, done in Self.launchInBackground(app, arguments, done) }
        engine.keyCode = { [unowned self] name in self.input.keyCode(named: name) }
    }

    /// Keeps the event tap in step with the Accessibility grant, which is read and never assumed: it may come
    /// a moment after the first window asked, and it may be taken away while ring runs. A tap that is still
    /// switched on after the grant went holds every key and click and passes none on, for every app, until
    /// the Mac is restarted. So the tap is removed within a second of the grant going, and made again when
    /// it is back.
    private func keepTap() {
        tapRetry?.cancel()
        let trusted = accessibility.isTrusted
        if !trusted {
            let changed = input.isRunning || !wm.isPausedForPermission || !tapWaits
            if input.isRunning {
                input.stop()
                Log.warn("\(AXRegistry.settingName) was taken away: key bindings are off until it is granted again")
            } else if !tapWaits {
                Log.warn("key bindings are off until \(AXRegistry.settingName) is granted")
            }
            wm.isPausedForPermission = true
            tapWaits = true
            if changed {
                checkedWarnings = nil
                statusItem?.refresh()
            }
        } else {
            let wasPaused = wm.isPausedForPermission
            if wasPaused { accessibility.retryFailedObservers() }
            wm.isPausedForPermission = false
            if input.isRunning, !input.isEnabled {
                input.stop()
            } else if input.isRunning {
                input.checkGestureTap()
            }
            if !input.isRunning, input.start() {
                if tapWaits { Log.info("key bindings are on") }
                tapWaits = false
                checkedWarnings = nil
                statusItem?.refresh()
            } else if !input.isRunning, !tapWaits {
                Log.warn("key bindings are off until \(AXRegistry.settingName) is granted")
                tapWaits = true
                checkedWarnings = nil
                statusItem?.refresh()
            } else if wasPaused {
                checkedWarnings = nil
                statusItem?.refresh()
            }
        }
        tapRetry = scheduler.after(1) { [weak self] in self?.keepTap() }
    }

    private func watchTheSystem() {
        displayMonitor = DisplayMonitor { [unowned self] in self.wm.displaysChanged() }
        let center = NSWorkspace.shared.notificationCenter
        func watch(_ name: Notification.Name, _ body: @escaping (Notification) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main, using: body))
        }
        // Belt and braces beside WindowServer's own events: each of these only asks for another look.
        watch(NSWorkspace.didLaunchApplicationNotification) { [unowned self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self.accessibility.track(pid: app.processIdentifier)
            }
            self.wm.scheduleSync()
        }
        watch(NSWorkspace.didTerminateApplicationNotification) { [unowned self] _ in self.wm.scheduleSync() }
        watch(NSWorkspace.didActivateApplicationNotification) { [unowned self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self.wm.appActivated(app.processIdentifier)
            } else {
                self.wm.scheduleFocusCheck(appLevel: true)
            }
        }
        watch(NSWorkspace.didHideApplicationNotification) { [unowned self] _ in self.wm.scheduleSync() }
        watch(NSWorkspace.didUnhideApplicationNotification) { [unowned self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self.wm.appUnhidden(app.processIdentifier)
            } else {
                self.wm.scheduleSync()
            }
        }
        watch(NSWorkspace.activeSpaceDidChangeNotification) { [unowned self] _ in
            self.wm.handleSpacesChanged()
        }
        watch(NSWorkspace.didWakeNotification) { [unowned self] _ in
            self.input.resetTrackpadSwipe()
            self.wm.displaysChanged(afterWake: true)
        }
    }

    private func unwatchTheSystem() {
        displayMonitor = nil
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers { center.removeObserver(observer) }
        observers.removeAll()
    }

    /// The handlers run on the main queue, so none of them can come in the middle of starting.
    private func watchSignals() {
        guard signals.isEmpty else { return }
        func on(_ number: Int32, _ body: @escaping () -> Void) {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler(handler: body)
            source.resume()
            signals.append(source)
        }
        // Asked to go, ring puts the windows back first.
        for number in [SIGTERM, SIGINT, SIGHUP] { on(number) { [unowned self] in self.quit() } }
        // Asked by a ring that takes over, it leaves them where they are.
        on(Handover.signal) { [unowned self] in self.stepAside() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard wm != nil else { return .terminateNow }
        // The desktop is put back first, which WindowServer and the apps take a moment over.
        var answersLater = false
        leave { if answersLater { sender.reply(toApplicationShouldTerminate: true) } }
        if runState == .stopped { return .terminateNow }
        answersLater = true
        return .terminateLater
    }

    // MARK: State on disk

    private func restoredState() -> RestoredDesktop? {
        guard let saved = stateFile.load() else { return nil }
        wm.stages = Stages(createdUUIDs: saved.stages.createdUUIDs)
        guard let session = Session.identity(), saved.session == session else {
            Log.info("saved state is from another login session; starting fresh")
            stateFile.remove()
            return nil
        }
        do {
            let desktop = try saved.desktop(settings: ConfigLoader.treeSettings(loaded.config, outputs: Displays.current()))
            if saved.mode != BindingMode.defaultName { pendingMode = saved.mode }
            Log.info("restored the tree saved earlier in this session")
            return desktop
        } catch {
            Log.warn("saved state could not be used: \(error)")
            return nil
        }
    }

    /// A binding mode to go back to once the bindings are loaded, after a restart.
    private var pendingMode: String? {
        didSet {
            guard let mode = pendingMode else { return }
            scheduler.soon { [weak self] in
                guard let self, self.pendingMode == mode else { return }
                self.pendingMode = nil
                _ = self.engine?.setMode(mode)
            }
        }
    }

    private func scheduleStatusRefresh() {
        guard !statusRefreshScheduled else { return }
        statusRefreshScheduled = true
        scheduler.soon { [weak self] in
            guard let self else { return }
            self.statusRefreshScheduled = false
            self.statusItem?.refresh()
        }
    }

    private func scheduleSave() {
        guard pendingSave == nil, !isShuttingDown else { return }
        pendingSave = scheduler.after(1) { [weak self] in
            self?.pendingSave = nil
            self?.save(synchronous: false)
        }
    }

    private func save(synchronous: Bool = true) {
        guard let session = Session.identity(), wm != nil else { return }
        let state = SavedState(session: session, tree: RingRender.snapshot(of: wm.tree), stages: wm.stages,
                               parked: wm.parked.mapValues(SavedParked.init), hints: wm.suspendHints,
                               agents: wm.agents.mapValues(\.startedAt),
                               agentSlots: wm.agents.compactMapValues(\.slot), mode: input.mode,
                               hiddenPIDs: wm.ringHiddenPIDs.sorted())
        if synchronous {
            saveQueue.sync { _ = self.stateFile.save(state) }
        } else {
            let file = stateFile
            saveQueue.async { _ = file.save(state) }
        }
    }

    // MARK: Reload, restart, exit

    private func reload() -> String? {
        let new = ConfigLoader.load(path: configPath)
        loaded = new
        for problem in new.problems { Log.error("config: \(problem)") }
        relay.cancelWaiting()
        relay.hooks = new.config.eventHooks
        wm.apply(new)
        borderCustomizer?.configReloaded(new, containerBorders: wm.captureContainerBorders())
        let startAtLogin = new.config.startAtLogin
        DispatchQueue.global(qos: .utility).async { applyStartAtLogin(startAtLogin) }
        statusItem.refresh()
        Log.info("config reloaded: \(new.errors.count) errors, \(new.warnings.count) warnings")
        // As in i3, a config with errors still loads what it could; the errors are shown, not returned.
        return nil
    }

    /// Ends everything that reacts to the outside. False when that was done before.
    private func beginShutDown(_ change: String) -> Bool {
        guard !isShuttingDown, wm != nil else { return false }
        isShuttingDown = true
        borderCustomizer?.flushAndClose()
        pendingSave?.cancel()
        pendingSave = nil
        tapRetry?.cancel()
        tapRetry = nil
        updateCheckTimer?.cancel()
        updateCheckTimer = nil
        tapWaits = false
        pendingMode = nil
        unwatchTheSystem()
        relay.cancelWaiting()
        relay.shuttingDown(change)
        return true
    }

    private func tearDown() {
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        wm = nil
        engine = nil
        relay = nil
        server = nil
        accessibility = nil
        input = nil
        overlays = nil
        ipc = nil
        borderCustomizer = nil
        checkedWarnings = nil
    }

    private func failStart(_ message: String) {
        accessibility?.stop()
        tearDown()
        runState = .stopped
        startError = message
        statusItem?.refresh()
    }

    private func stopRuntimeBeforeTeardown() {
        ipc.stop()
        input.stop()
        overlays.removeAll()
        server.onEvent = nil
        accessibility.onEvent = nil
        server.stopRecordings()
    }

    /// Lets go of the desktop and leaves everything on it as it is, for the ring that comes next: a restart
    /// or a takeover. The tree goes to disk first.
    private func handOver(change: String) {
        guard beginShutDown(change) else { return }
        save()
        stopRuntimeBeforeTeardown()
        watchdog?.disarm()
        watchdog = nil
        wm.stop()
        accessibility.stop()
        server.stop()
    }

    private func leave(_ done: @escaping () -> Void) {
        if runState == .stopped { return done() }
        leaving.append(done)
        guard leaving.count == 1 else { return }
        guard beginShutDown("exit") else {
            runState = .stopped
            leaving = []
            return done()
        }
        runState = .stopping
        statusItem?.refresh()
        let trusted = accessibility.isTrusted
        if trusted {
            saveQueue.sync { self.stateFile.remove() }
        } else {
            save()
        }
        stopRuntimeBeforeTeardown()
        wm.release(restoreFrames: trusted) { [unowned self] in
            self.server.stop()
            self.watchdog?.disarm()
            self.watchdog = nil
            self.accessibility.stop()
            self.tearDown()
            self.isShuttingDown = false
            self.runState = .stopped
            self.statusItem?.refresh()
            let waiting = self.leaving
            self.leaving = []
            for done in waiting { done() }
        }
    }

    private func toggleRunning() {
        switch runState {
        case .running:
            Log.info("stopping")
            leave {}
        case .stopped:
            Log.info("starting")
            start(initial: false)
        case .stopping:
            break
        }
    }

    private func quit() {
        Log.info("exiting")
        leave { exit(0) }
    }

    private func scheduleUpdateCheck(after delay: TimeInterval) {
        updateCheckTimer?.cancel()
        updateCheckTimer = scheduler.after(delay) { [weak self] in
            guard let self else { return }
            self.updater.checkInBackgroundIfDue()
            self.scheduleUpdateCheck(after: Updater.checkInterval)
        }
    }

    private func performUpdateAction() {
        updater.handleMenuAction { [weak self] ready in
            guard let self else { return }
            self.leave(ready)
        }
    }

    /// Another ring is taking over (`ring --replace`). The tree goes to disk and the windows stay where they
    /// are, as for a restart; the socket is free for the other one once this is done.
    private func stepAside() {
        guard wm != nil else { exit(0) }
        if runState == .stopping {
            leave { exit(0) }
            return
        }
        Log.info("stepping aside for another ring")
        handOver(change: "restart")
        exit(0)
    }

    static func relaunchArguments(
        oldPID: pid_t,
        bundleURL: URL?,
        executablePath: String,
        configPath: String?,
        verbose: Bool
    ) -> [String] {
        var forward: [String] = []
        if let configPath { forward += ["-c", ConfigLoader.absolute(configPath)] }
        if verbose { forward.append("-V") }
        forward.append("-a")

        let target: String
        let launchCommand: String
        if let resolved = bundleURL?.resolvingSymlinksInPath(), resolved.pathExtension == "app" {
            target = resolved.path
            launchCommand = #"/usr/bin/open -n -g "$target" --args "$@""#
        } else {
            target = executablePath
            launchCommand = #"\#(restartMarker)=1 exec "$target" "$@""#
        }
        let script = """
            trap '' HUP
            old_pid="$1"
            target="$2"
            shift 2
            i=0
            while kill -0 "$old_pid" 2>/dev/null && [ "$i" -lt 100 ]; do
              sleep 0.05
              i=$((i + 1))
            done
            \(launchCommand)
            """
        return ["-c", script, "ring-restart", String(oldPID), target] + forward
    }

    private func restart() {
        Log.info("restarting")
        handOver(change: "restart")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = Self.relaunchArguments(
            oldPID: getpid(),
            bundleURL: Bundle.main.bundleURL,
            executablePath: Bundle.main.executablePath ?? CommandLine.arguments[0],
            configPath: configPath,
            verbose: Log.verbose
        )
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            exit(0)
        } catch {
            Log.error("restart failed: \(error.localizedDescription)")
            exit(1)
        }
    }

    // MARK: The menu bar item

    private func openBorderCustomizer(from anchor: NSStatusBarButton?) {
        if borderCustomizer == nil {
            borderCustomizer = BorderCustomizer(
                onApply: { [weak self] updated, previous, updatedLoaded, restoreBorders in
                    guard let self else { return }
                    self.loaded = updatedLoaded
                    self.wm?.applyBorders(updated, previous: previous, loaded: updatedLoaded, restoreBorders: restoreBorders)
                },
                onWrite: { path, text in
                    do {
                        try text.write(toFile: path, atomically: true, encoding: .utf8)
                        return true
                    } catch {
                        Log.error("could not write config \(path): \(error.localizedDescription)")
                        return false
                    }
                }
            )
        }
        borderCustomizer?.present(
            snapshot: BorderCustomizer.Snapshot(loaded: loaded, containerBorders: wm?.captureContainerBorders() ?? [:]),
            anchor: anchor
        )
    }

    private func toggleAnimations() {
        let current = loaded.config.animationDuration
        let nextDuration: Int
        if current > 0 {
            lastAnimationDuration = current
            nextDuration = 0
        } else {
            nextDuration = lastAnimationDuration > 0 ? lastAnimationDuration : BorderConfigPatcher.defaultAnimationDuration
        }
        let sourceText: String
        if !loaded.path.isEmpty, let diskText = try? String(contentsOfFile: loaded.path, encoding: .utf8) {
            sourceText = diskText
        } else {
            sourceText = loaded.text
        }
        let patched = BorderConfigPatcher.patchAnimationDuration(sourceText, path: loaded.path, duration: nextDuration)
        if !loaded.path.isEmpty {
            do {
                try patched.write(toFile: loaded.path, atomically: true, encoding: .utf8)
            } catch {
                Log.error("could not write config \(loaded.path): \(error.localizedDescription)")
                return
            }
        }
        loaded.text = patched
        loaded.config.animationDuration = nextDuration
        wm?.loaded = loaded
        if nextDuration == 0 {
            wm?.cancelAllGlides()
        }
        statusItem?.refresh()
    }

    private func snapshot() -> StatusSnapshot {
        var snapshot = StatusSnapshot()
        snapshot.runState = runState
        snapshot.configPath = loaded.path
        snapshot.version = Self.version
        snapshot.updateState = updater.state
        snapshot.animationsEnabled = loaded.config.animationDuration > 0
        if let startError { snapshot.warnings = [startError] }
        guard runState == .running, let wm else { return snapshot }
        let tree = wm.tree
        let focused = tree.focusedWorkspace
        let focusedOutput = tree.focusedOutput
        for (offset, output) in tree.orderedOutputs.enumerated() {
            snapshot.outputs.append(.init(index: offset + 1, name: output.name, isFocused: output === focusedOutput))
            for workspace in output.nodes {
                snapshot.workspaces.append(.init(name: workspace.name, output: output.name,
                                                 isVisible: tree.isVisible(workspace: workspace),
                                                 isFocused: workspace === focused, isUrgent: workspace.urgent))
            }
        }
        snapshot.focusedOutput = focusedOutput?.name ?? ""
        snapshot.mode = input.mode
        snapshot.configErrors = loaded.problems + wm.bindingProblems
        snapshot.needsAccessibility = !accessibility.isTrusted
        snapshot.warnings = warnings()
        return snapshot
    }

    private var checkedWarnings: (at: TimeInterval, warnings: [String])?

    private func refreshTilerWarning() {
        guard !tilerCheckInFlight else { return }
        tilerCheckInFlight = true
        tilerCheckedAt = scheduler.now
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let found = OtherTilers.warning()
            DispatchQueue.main.async {
                guard let self else { return }
                self.tilerCheckInFlight = false
                if self.cachedTilerWarning != found {
                    self.cachedTilerWarning = found
                    self.checkedWarnings = nil
                    self.scheduleStatusRefresh()
                }
            }
        }
    }

    private func warnings() -> [String] {
        let now = scheduler.now
        if now - tilerCheckedAt >= 10 { refreshTilerWarning() }
        var warnings: [String]
        if let checked = checkedWarnings, now - checked.at < 10 {
            warnings = checked.warnings
        } else {
            warnings = []
            let suffix = AXRegistry.grantsPerApp ? " for all apps" : ""
            if !accessibility.isTrusted {
                if AXRegistry.grantsPerApp, AXRegistry.accessLevel() == .perApp {
                    warnings.append("\(AXRegistry.settingName) is limited to chosen apps")
                } else {
                    warnings.append("\(AXRegistry.settingName) is not granted\(suffix)")
                }
            } else if !input.isRunning {
                warnings.append("Key bindings are off: event tap is inactive")
            }
            if input.isSecureInput { warnings.append("A password field has the keyboard: key bindings are off for now") }
            if let tilers = cachedTilerWarning { warnings.append(tilers) }
            checkedWarnings = (now, warnings)
        }
        if wm.hasWindowsOnOtherDesktops {
            warnings.append(WindowManager.otherDesktopWindowsWarning)
        }
        return warnings
    }

    // MARK: IPC

    func runCommand(_ text: String, client: UInt64, reply: @escaping ([[String: Any]]) -> Void) {
        engine.run(text, client: client, reply: reply)
    }

    var tree: Tree { wm.tree }

    var barIDs: [String] { loaded.config.bars.map(\.id) }

    var version: [String: Any] {
        // i3 clients look at these numbers to decide what the window manager can do.
        let accessLevel = AXRegistry.accessLevel()
        return [
            "major": 4, "minor": 23, "patch": 0, "human_readable": "ring \(Self.version) (speaks i3 4.23)",
            "loaded_config_file_name": loaded.path,
            "accessibility_granted": accessLevel == .allApps,
            "accessibility_level": accessLevel.rawValue,
            "event_tap_running": input.isRunning && input.isEnabled,
            "gesture_tap_running": input.isGestureTapRunning,
            "secure_input": input.isSecureInput,
            "hide_method": wm.activeHideMethod,
            "paused_for_permission": wm.isPausedForPermission,
        ]
    }

    var bindingModes: [String] { loaded.config.modes.map(\.name) }

    var bindingMode: String { input?.mode ?? BindingMode.defaultName }

    var configReply: [String: Any] {
        ["config": loaded.text,
         "included_configs": [["path": loaded.path, "raw_contents": loaded.text, "variable_replaced_contents": loaded.text]]]
    }

    func flush() {
        wm.commit()
    }

    func flushIfNeeded() {
        wm.commitIfNeeded()
    }

    func barConfig(id: String) -> [String: Any]? {
        guard let bar = loaded.config.bars.first(where: { $0.id == id }) else { return nil }
        func color(_ color: Color?) -> Any { color.map { $0.description as Any } ?? NSNull() }
        var colors: [String: Any] = [
            "background": bar.colors.background.description, "statusline": bar.colors.statusline.description,
            "separator": bar.colors.separator.description,
        ]
        if let value = bar.colors.focusedBackground { colors["focused_background"] = value.description }
        if let value = bar.colors.focusedStatusline { colors["focused_statusline"] = value.description }
        if let value = bar.colors.focusedSeparator { colors["focused_separator"] = value.description }
        for (name, set) in [("focused_workspace", bar.colors.focusedWorkspace), ("active_workspace", bar.colors.activeWorkspace),
                            ("inactive_workspace", bar.colors.inactiveWorkspace), ("urgent_workspace", bar.colors.urgentWorkspace),
                            ("binding_mode", bar.colors.bindingMode)] {
            colors["\(name)_border"] = set.border.description
            colors["\(name)_bg"] = set.background.description
            colors["\(name)_text"] = set.text.description
        }
        return [
            "id": bar.id, "mode": bar.mode.rawValue, "hidden_state": bar.hiddenState.rawValue,
            "position": bar.position.rawValue, "status_command": bar.statusCommand ?? NSNull(),
            "font": bar.font ?? loaded.config.font ?? "", "workspace_buttons": bar.workspaceButtons,
            "workspace_min_width": bar.workspaceMinWidth, "strip_workspace_numbers": bar.stripWorkspaceNumbers,
            "strip_workspace_name": bar.stripWorkspaceName, "binding_mode_indicator": bar.bindingModeIndicator,
            "verbose": bar.verbose, "outputs": bar.outputs, "tray_outputs": bar.trayOutputs,
            "tray_padding": bar.trayPadding, "separator_symbol": bar.separatorSymbol ?? NSNull(),
            "bar_height": bar.height ?? 0, "modifier": bar.modifier.names.first ?? "none",
            "bindings": bar.bindings.map { ["input_code": $0.button, "command": $0.command, "release": $0.release] as [String: Any] },
            "colors": colors,
        ]
    }

    /// `bar mode` and `bar hidden_state`. ring draws no bar; the setting is kept for clients that draw one and
    /// they are told about the change.
    private func changeBar(_ command: Command) -> Bool {
        var changed = false
        func each(_ id: String?, _ body: (inout BarConfig) -> Void) {
            for index in loaded.config.bars.indices where id == nil || loaded.config.bars[index].id == id {
                body(&loaded.config.bars[index])
                changed = true
                if let payload = barConfig(id: loaded.config.bars[index].id) { ipc.send(.barconfigUpdate, payload) }
            }
        }
        switch command {
        case .barMode(let mode, let id):
            each(id) { bar in
                switch mode {
                case .dock: bar.mode = .dock
                case .hide: bar.mode = .hide
                case .invisible: bar.mode = .invisible
                case .toggle: bar.mode = bar.mode == .dock ? .hide : .dock
                }
            }
        case .barHiddenState(let state, let id):
            each(id) { bar in
                switch state {
                case .hide: bar.hiddenState = .hide
                case .show: bar.hiddenState = .show
                case .toggle: bar.hiddenState = bar.hiddenState == .hide ? .show : .hide
                }
            }
        default:
            break
        }
        return changed
    }
}
