import CoreGraphics
import RingInput
import RingLang
import RingModel
import RingPolicy
import RingRender
import RingTree
import Foundation

// The window manager: keeps the tree and the screen the same.
//
// Everything macOS reports is a hint. A hint schedules one of three things, each of which reads the present
// state for itself: a sync (which windows are there), a focus check (who has the keyboard), a commit (make the
// screen match the tree). Several hints in one turn of the run loop cost one of each.
//
// Main thread only. The files beside this one hold the parts: windows coming and going, the commit, focus, and
// the calls into the tree.

/// A desktop as a ring before this one left it: the tree, the Spaces its workspaces were on, and the windows
/// that were out of the tree for the while.
struct RestoredDesktop {
    var tree: Tree
    var stages: Stages
    var parked: [UInt32: Parked] = [:]
    var hints: [UInt32: PlacementHint] = [:]
    var agents: [Int32: TimeInterval] = [:]
    var agentSlots: [Int32: String] = [:]
    var hiddenPIDs: Set<Int32> = []
}

/// What the window manager asks WindowServer for.
enum ServerRead: String {
    case spaces = "the displays' Spaces"
    case windows = "the windows"
}

struct UnhideGrace {
    var earliestClear: TimeInterval
    var deadline: TimeInterval
}

final class WindowManager {
    // MARK: The outside world

    let server: WindowServer
    let apps: Accessibility
    let overlays: Overlays
    let input: Input
    let scheduler: Scheduler
    /// The connected displays.
    var displays: () -> [OutputInfo]
    /// An app's name and bundle identifier.
    var appIdentity: (Int32) -> (name: String, bundleID: String)
    var processStart: (Int32) -> TimeInterval?
    /// For developing on a desktop that is in use: when set, only windows of apps with one of these names or
    /// bundle identifiers are looked at; every other window is left alone as if ring were not running.
    /// Set from `RING_ONLY` (comma separated).
    var onlyApps: Set<String>?
    let ownPID: Int32

    // MARK: State

    var tree: Tree
    var loaded: LoadedConfig
    var config: Config { loaded.config }
    var theme: Theme
    /// What could not be bound when the config's keys were resolved.
    var bindingProblems: [String] = []

    var records: [UInt32: WindowRecord] = [:]
    var agents: [Int32: AgentApp] = [:]
    var borrowedWindows: [UInt32: BorrowedWindow] = [:]
    /// Which Space every workspace lives on. See WindowManager+Stages.swift.
    var stages = Stages()
    /// Each display's Spaces as of the last look.
    var displaySpaces: [DisplaySpaces] = []
    /// What each stage was last told to be: true for slid away. A stage that is not here has not been told.
    var stageAway: [UInt64: Bool] = [:]
    /// The stages that have been asked to be drawn.
    var shownStages: Set<UInt64> = []
    /// The Space last asked to be drawn on each display, which windows on every Space are drawn with.
    var drawnLast: [String: UInt64] = [:]
    /// The current Space each display should have, as of the last commit.
    var wantedCurrent: [String: UInt64] = [:]
    /// The current Space last asked for on each display, and when.
    var claimed: [String: (space: UInt64, at: TimeInterval)] = [:]
    /// The current Space each display had at the last look, to tell a change from a request still on its way.
    var lastShown: [String: UInt64] = [:]
    /// When making a Space last failed, by what it was for.
    var refusedAt: [String: TimeInterval] = [:]
    var stageCheck: ScheduledWork?
    var tidying: ScheduledWork?
    /// Displays the Dock itself took to a workspace's Space, until ring next tells them their current Space.
    var dockStages: Set<String> = []
    /// The Space every managed window belongs on, as of the last commit.
    var wantedSpaces: [UInt32: UInt64] = [:]
    static let unhideGraceMin: TimeInterval = 0.15
    static let unhideGraceMax: TimeInterval = 2.0
    static let hideVerifyDelay: TimeInterval = 0.6
    var cornerParked: Set<UInt32> = []
    var ringHiddenPIDs: Set<Int32> = []
    var hideVerifyDeadlines: [Int32: TimeInterval] = [:]
    var inFlightHides: [Int32: [TimeInterval]] = [:]
    var hideVerifyTimer: ScheduledWork?
    var hideRefusedPIDs: Set<Int32> = []
    var unhidingPIDs: [Int32: UnhideGrace] = [:]
    var deferredHidePIDs: Set<Int32> = []
    var pendingUserActivation: (pid: Int32, deadline: TimeInterval)?
    var hiddenAgentFrames: [UInt32: CGRect] = [:]
    var parkedAgentStrays: Set<UInt32> = []
    var unmovableAgentStrays: Set<UInt32> = []
    var inFlightAgentStrayMoves: [UInt32: UInt64] = [:]
    var nextAgentStrayMoveGeneration: UInt64 = 0
    var overlayPlaces: [UInt32: OverlayPlace] = [:]
    var overlayCheck: ScheduledWork?
    var overlayChecks = 0
    var drawnStacking: [ConID: [UInt32]] = [:]
    var ledger = FrameLedger()
    var glides: [UInt32: Glide] = [:]
    var nextGlideGeneration: UInt64 = 0
    var glideLink: ScheduledWork?
    var releasedGlideStarts: [UInt32: CGRect] = [:]
    var reducesMotion: () -> Bool = { false }
    var windowMinSizes: [UInt32: CGSize] = [:]
    var trailingReasserts: [UInt32: ScheduledWork] = [:]
    var trailingRejected: [UInt32: CGRect] = [:]
    var tabs = TabTracker()
    /// The containers of suspended windows (minimized, or their app hidden), kept whole outside the tree
    /// until the window is back. By window.
    var parked: [UInt32: Parked] = [:]
    /// The places of suspended windows whose container was not kept: read from the state file of a ring
    /// that wrote places only. Used up as the windows come back.
    var suspendHints: [UInt32: PlacementHint] = [:]
    /// Where windows that just left were, for a successor that arrives a moment later. By the window that left.
    var departedHints: [UInt32: PlacementHint] = [:]
    /// Containers kept for a moment after their window became an unselected tab, for the tab that replaces it.
    /// By the window that left.
    var vacated: [UInt32: ConID] = [:]
    /// Places noted at the start of a sync for the windows that leave the tree in it. Several windows of one
    /// app leave together when the app is hidden, and each one's place is its place among all of them.
    var leavingHints: [UInt32: PlacementHint] = [:]
    /// The key of each output's Space roles, by output UUID.
    var spaceKeys: [String: String] = [:]
    var lastPhysicalDisplayFrames: [CGRect] = []
    var agentDisplayNeedsReposition = false
    var isEvacuatingAgentDisplay = false
    var agentDisplayTeardown: ScheduledWork?
    /// The result of the last commit's layout pass.
    var lastRender: RenderResult?
    /// The container whose window had focus at the last commit, to announce a change of focused window.
    var announcedFocus: ConID?

    var isRunning = false
    var isPausedForPermission = false {
        didSet {
            guard isRunning, oldValue != isPausedForPermission else { return }
            updateOverlayVisibility()
            if isPausedForPermission {
                focusGeneration += 1
                focusRecheck?.cancel()
                focusRecheck = nil
                inFlightFocusPID = nil
                clearHideVerification()
                deferredHidePIDs.removeAll()
                pendingUserActivation = nil
                cancelAllGlides()
                unhideRingHiddenPIDs()
            } else {
                resumeAfterPermission()
            }
        }
    }
    /// Until the windows that were open when ring started are in the tree.
    var isStartingUp = false
    /// Windows found at startup, waiting to enter the tree together.
    var startupArrivals: [UInt32] = []
    var startupDeadline: ScheduledWork?
    /// The workspace each native Space's windows are imported into at a first start, by Space.
    var importWorkspaces: [UInt64: String] = [:]
    /// Whether Mission Control is up, as last read; see `checkMissionControl`.
    var isMissionControlActive = false
    var missionControlCheck: ScheduledWork?

    var syncScheduled = false
    var watchedWindows: Set<UInt32> = []
    var movedToVerify: [UInt32: UInt64] = [:]
    var unread: Set<ServerRead> = []
    var retries = 0
    var retry: ScheduledWork?
    /// The desktop is being put back on the way out. See `release`.
    var releasing: Release?
    var commitScheduled = false
    var focusCheckScheduled = false
    var tabDeadline: ScheduledWork?
    var verification: ScheduledWork?
    var heartbeat: ScheduledWork?

    // Focus. See WindowManager+Focus.swift.
    /// The window ring last asked macOS to focus, nil for the desktop, and when.
    var pendingFocus: (window: UInt32?, at: TimeInterval)?
    /// What macOS was last seen to have focused.
    var observedFocus = ObservedFocus.unmanaged
    /// The tree's focused window was unmanaged or suspended and macOS has not been brought in line since.
    var focusedWindowWentAway = false
    /// A window that was key when its workspace was hidden. macOS keeps it key until something else is
    /// focused; seeing it key is not an app asking for attention.
    var keyWhenHidden: UInt32?
    /// When that happened, on the scheduler's clock.
    var focusedWindowWentAwayAt: TimeInterval = 0
    /// Focus has to be applied by the next commit whatever was applied before.
    var mustApplyFocus = false
    var unraisedFocus: UInt32?
    var raisedAbove: (window: UInt32, siblings: [UInt32], peers: Set<UInt32>)?
    /// The next thing macOS is seen to have focused becomes the tree's focus: after startup, the window the
    /// user was working in.
    var adoptsNextFocus = false
    /// The focus the last commit dealt with, so that a commit for some other reason does not take the keyboard
    /// from a panel or a menu that has it for the moment.
    var handledFocus: UInt32??
    /// How often focus was put back in a row without macOS agreeing.
    var reassertions = 0
    var focusGeneration = 0
    var inFlightFocusPID: Int32?
    var focusRecheck: ScheduledWork?
    /// The focused output as of the last commit, to move the pointer along when a command changes it.
    var lastFocusedOutput: ConID?
    /// The next change of output came from the pointer or from macOS, so the pointer stays where it is.
    var keepsPointer = false

    // Windows the user is moving with the mouse. See WindowManager+Commit.swift.
    /// While the left button is down: the windows the pointer was on as it went down, the only ones the
    /// user can be dragging or resizing. Nil while the button is up. See `checkHold`.
    var held: Set<UInt32>?
    /// The held windows whose frame has changed since.
    var dragged: Set<UInt32> = []
    var modifierDrag: ModifierDrag?

    // MARK: Hooks for the rest of the app

    /// Runs a parsed command list as if typed, on a container when one is given. Set by the command runner.
    var run: ((CommandList, Con?) -> Void)?
    /// The tree's events since the last commit, in order.
    var onTreeEvents: (([TreeEvent]) -> Void)?
    /// Called after every commit: the menu bar item and the saved state follow from here.
    var onCommit: (() -> Void)?
    /// A binding fired.
    var onBinding: ((Binding) -> Void)?

    init(server: WindowServer, apps: Accessibility, overlays: Overlays, input: Input, scheduler: Scheduler,
         config: LoadedConfig, displays: @escaping () -> [OutputInfo],
         appIdentity: @escaping (Int32) -> (name: String, bundleID: String),
         processStart: @escaping (Int32) -> TimeInterval?,
         ownPID: Int32 = ProcessInfo.processInfo.processIdentifier) {
        self.server = server
        self.apps = apps
        self.overlays = overlays
        self.input = input
        self.scheduler = scheduler
        self.loaded = config
        self.theme = config.theme
        self.displays = displays
        self.appIdentity = appIdentity
        self.processStart = processStart
        self.ownPID = ownPID
        self.tree = Tree(settings: ConfigLoader.treeSettings(config.config, outputs: displays()))
    }

    // MARK: Starting and stopping

    /// Takes over the desktop. `restored` is what was saved earlier in this login session; without it, the
    /// windows that are open are imported.
    func start(restored: RestoredDesktop? = nil) {
        precondition(!isRunning)
        isRunning = true
        if let restored {
            tree = restored.tree
            tree.settings = ConfigLoader.treeSettings(config, outputs: displays())
            stages = restored.stages
            parked = restored.parked
            suspendHints = restored.hints
            agents = Dictionary(uniqueKeysWithValues: restored.agents.map { pid, startedAt in
                (pid, AgentApp(startedAt: startedAt, slot: restored.agentSlots[pid]))
            })
            let treePIDs = Set(tree.allCons.compactMap { $0.window?.pid })
            ringHiddenPIDs = restored.hiddenPIDs.filter { treePIDs.contains($0) && processStart($0) != nil }
        }
        server.onEvent = { [weak self] event in self?.handle(event) }
        apps.onEvent = { [weak self] event in self?.handle(event) }
        input.onAction = { [weak self] action in self?.handle(action) }
        input.areaAt = { [weak self] point in self?.area(at: point) }
        input.claimsDrag = { [weak self] kind, point in self?.claimsDrag(kind, at: point) ?? false }
        bindingProblems = input.load(config)
        input.reportsPointerMoves = config.focusFollowsMouse
        isMissionControlActive = server.isMissionControlShowing
        updateOverlayVisibility()

        syncOutputs()
        refreshSpaces()
        if !agents.isEmpty {
            ensureAgentDisplay()
            directAgents()
        }
        if restored == nil {
            if usesSpaces { stages.adoptLeftovers(displaySpaces) }
            stages.dockStartedAt = server.dockPID().flatMap(processStart)
            planImport()
        }
        scheduleHeartbeat()
        isStartingUp = true
        // Give the apps a moment to say what their windows are, then go on with those that answered.
        startupDeadline = scheduler.after(3) { [weak self] in self?.startupTimedOut() }
        sync()
    }

    /// Apps that have not said what their windows are by now are not waited for. WindowServer is: until it
    /// has listed the windows there is nothing to start with, and what starts later is not an import.
    private func startupTimedOut() {
        guard isRunning, isStartingUp else { return }
        if isPausedForPermission || unread.contains(.windows) {
            startupDeadline = scheduler.after(1) { [weak self] in self?.startupTimedOut() }
            return
        }
        finishStartup()
    }

    /// Lets go of the desktop and leaves everything where it is, for the ring that comes next: a restart, or
    /// another ring taking over.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        server.onEvent = nil
        apps.onEvent = nil
        input.onAction = nil
        startupDeadline?.cancel()
        tabDeadline?.cancel()
        verification?.cancel()
        overlayCheck?.cancel()
        heartbeat?.cancel()
        stageCheck?.cancel()
        tidying?.cancel()
        retry?.cancel()
        missionControlCheck?.cancel()
        focusRecheck?.cancel()
        focusRecheck = nil
        clearHideVerification()
        inFlightHides.removeAll()
        pendingUserActivation = nil
        for work in trailingReasserts.values { work.cancel() }
        trailingReasserts.removeAll()
        trailingRejected.removeAll()
        cancelAllGlides()
        releasedGlideStarts.removeAll()
        agentDisplayNeedsReposition = false
        cancelAgentDisplayTeardown()
        unhideRingHiddenPIDs()
        evacuateAgentDisplay()
        hiddenAgentFrames.removeAll()
        parkedAgentStrays.removeAll()
        unmovableAgentStrays.removeAll()
        inFlightAgentStrayMoves.removeAll()
        unhidingPIDs.removeAll()
        deferredHidePIDs.removeAll()
        cornerParked.removeAll()
        raisedAbove = nil
        windowMinSizes.removeAll()
        for (pid, app) in agents where app.assignedSpace != nil {
            server.assign(pid, toSpace: 0)
            agents[pid]?.assignedSpace = nil
        }
        overlays.show(borders: [], restack: false)
    }

    // MARK: Scheduling

    /// How often the windows are looked at when nothing said they changed. Every change is announced by
    /// WindowServer or by the app, usually by both; this is for the announcement that never came.
    static let heartbeatInterval: TimeInterval = 5

    private func scheduleHeartbeat() {
        heartbeat?.cancel()
        heartbeat = scheduler.after(Self.heartbeatInterval) { [weak self] in
            guard let self, self.isRunning else { return }
            // Where each stage is, is asked for again with the next commit: a request costs next to nothing,
            // and a stage that something else put back in place would show a hidden workspace's windows.
            self.stageAway.removeAll()
            self.look()
            self.scheduleHeartbeat()
        }
    }

    /// Looks at everything WindowServer knows and brings the screen in line: the displays' Spaces now, the
    /// windows and the commit on the next turn.
    func look() {
        refreshSpaces()
        if missionControlCheck == nil { checkMissionControl() }
        scheduleSync()
        scheduleCommit()
    }

    /// How often Mission Control is looked for after a hint. Its window appears about 150 ms after the Space
    /// whose arrival is the hint.
    static let missionControlLooks = 4

    func checkMissionControl(looks: Int = 0, confirming: Bool = false) {
        missionControlCheck?.cancel()
        missionControlCheck = nil
        guard isRunning else { return }
        let showing = server.isMissionControlShowing
        guard showing != isMissionControlActive else {
            // No change yet. After a hint there may be one on its way.
            if looks > 0 {
                missionControlCheck = scheduler.after(0.1) { [weak self] in self?.checkMissionControl(looks: looks - 1) }
            } else if showing {
                watchForMissionControlClosing()
            }
            return
        }
        guard confirming else {
            missionControlCheck = scheduler.after(0.08) { [weak self] in
                self?.checkMissionControl(looks: looks, confirming: true)
            }
            return
        }
        isMissionControlActive = showing
        updateOverlayVisibility()
        if showing {
            watchForMissionControlClosing()
        } else {
            // What comes back on screen comes back on the current Space.
            forgetStageState()
            raisedAbove = nil
            scheduleSync()
            scheduleCommit()
            scheduleFocusCheck()
        }
    }

    private func watchForMissionControlClosing() {
        missionControlCheck = scheduler.after(0.25) { [weak self] in self?.checkMissionControl() }
    }

    private func updateOverlayVisibility() {
        overlays.setHidden(isPausedForPermission || isMissionControlActive)
    }

    /// Notes whether WindowServer answered a question. No answer says nothing about what was asked: whoever
    /// asked leaves everything as it was, and everything is looked at again, a few times soon and after that
    /// with the heartbeat, until there is an answer.
    func read(_ what: ServerRead, answered: Bool) {
        if answered {
            guard unread.remove(what) != nil else { return }
            Log.info("WindowServer answers again: \(what.rawValue)")
            if unread.isEmpty { retries = 0 }
            return
        }
        if unread.insert(what).inserted {
            Log.warn("WindowServer did not answer: \(what.rawValue). Keeping what was known and asking again")
        }
        guard retry == nil, retries < 4 else { return }
        retries += 1
        retry = scheduler.after(0.1 * Double(1 << retries)) { [weak self] in
            guard let self else { return }
            self.retry = nil
            if self.isRunning, !self.unread.isEmpty { self.look() }
        }
    }

    func scheduleSync() {
        guard isRunning, !syncScheduled else { return }
        syncScheduled = true
        scheduler.soon { [weak self] in self?.sync() }
    }

    func scheduleCommit() {
        guard isRunning, !commitScheduled else { return }
        commitScheduled = true
        scheduler.soon { [weak self] in
            guard let self, self.commitScheduled else { return }
            self.commit()
        }
    }

    func commitIfNeeded() {
        guard isRunning, commitScheduled else { return }
        commit()
    }

    func scheduleFocusCheck(appLevel: Bool = false) {
        guard isRunning, !focusCheckScheduled else { return }
        if appLevel, let inFlight = inFlightFocusPID, server.frontPID() == inFlight { return }
        focusCheckScheduled = true
        scheduler.soon { [weak self] in self?.checkFocus() }
    }

    func handleSpacesChanged() {
        if refreshSpaces() {
            scheduleSync()
            scheduleCommit()
        }
    }

    // MARK: Hints from macOS

    private func handle(_ event: ServerEvent) {
        switch event {
        case .windowsChanged:
            scheduleSync()
        case .windowAppeared(let window, let pid):
            hideNewAgentWindow(window, pid: pid)
            scheduleSync()
        case .frameChanged(let window):
            frameChanged(window)
        case .windowReordered(let window):
            if records[window]?.stage == .managed { overlays.restack(window) }
        case .spacesChanged:
            handleSpacesChanged()
        case .frontAppChanged:
            appActivated(server.frontPID())
        case .missionControlChanged:
            checkMissionControl(looks: Self.missionControlLooks)
        }
    }

    func beginUnhide(_ pid: Int32, at now: TimeInterval, requestUnhide: Bool = true) {
        hideVerifyDeadlines[pid] = nil
        hideRefusedPIDs.remove(pid)
        let pendingDeadline = inFlightHides[pid]?.filter { $0 > now }.max() ?? now
        unhidingPIDs[pid] = UnhideGrace(
            earliestClear: now + Self.unhideGraceMin,
            deadline: max(now + Self.unhideGraceMax, pendingDeadline)
        )
        if requestUnhide { apps.setHidden(false, for: pid) }
    }

    func isUnhiding(_ pid: Int32, at now: TimeInterval) -> Bool {
        unhidingPIDs[pid].map { now < $0.deadline } ?? false
    }

    func unhideRingHiddenPIDs() {
        let hidden = ringHiddenPIDs.sorted()
        ringHiddenPIDs.removeAll()
        hideVerifyDeadlines.removeAll()
        let now = scheduler.now
        for pid in hidden {
            beginUnhide(pid, at: now)
        }
    }

    func clearHideVerification() {
        hideVerifyTimer?.cancel()
        hideVerifyTimer = nil
        hideVerifyDeadlines.removeAll()
        hideRefusedPIDs.removeAll()
    }

    func appActivated(_ pid: Int32) {
        let now = scheduler.now
        guard server.frontPID() == pid else { return scheduleFocusCheck(appLevel: true) }
        let wasHidden = ringHiddenPIDs.remove(pid) != nil
        guard wasHidden || isUnhiding(pid, at: now) else { return scheduleFocusCheck(appLevel: true) }
        if input.userActedRecently {
            pendingUserActivation = (pid, now + Self.unhideGraceMax + FocusPolicy.grace)
        }
        if wasHidden { beginUnhide(pid, at: now) }
        scheduleFocusCheck()
    }

    func isVisibleInLastRender(_ pid: Int32) -> Bool {
        lastRender?.windows.contains {
            $0.isVisible && records[$0.window]?.pid == pid && records[$0.window]?.stage == .managed
        } ?? false
    }

    func appUnhidden(_ pid: Int32) {
        let isFront = server.frontPID() == pid
        if ringHiddenPIDs.remove(pid) != nil {
            beginUnhide(pid, at: scheduler.now, requestUnhide: isFront || isVisibleInLastRender(pid))
            if isFront {
                scheduleFocusCheck()
            } else {
                scheduleCommit()
            }
        } else if isFront, records.values.contains(where: { $0.pid == pid && $0.stage == .managed }) {
            scheduleFocusCheck()
        }
        if let render = lastRender {
            var needsCommit = false
            if let focused = render.focusedWindow, records[focused]?.pid == pid {
                mustApplyFocus = true
                needsCommit = true
            }
            if noteVisiblePIDUnhidden(pid, in: render) { needsCommit = true }
            if needsCommit { scheduleCommit() }
        }
        scheduleSync()
    }

    private func handle(_ event: AppEvent) {
        switch event {
        case .focusChanged(let pid, let window, let appLevel):
            if server.frontPID() == pid, ringHiddenPIDs.remove(pid) != nil {
                let now = scheduler.now
                if input.userActedRecently {
                    pendingUserActivation = (pid, now + Self.unhideGraceMax + FocusPolicy.grace)
                }
                beginUnhide(pid, at: now)
            }
            if let window, window != 0, isRunning, !isPausedForPermission, !isStartingUp, !isMissionControlActive,
               server.frontPID() == pid {
                observedFocusFromEvent(front: pid, window: window)
            } else {
                scheduleFocusCheck(appLevel: appLevel)
            }
        case .appActivated(let pid):
            appActivated(pid)
        case .appUnhidden(let pid):
            appUnhidden(pid)
        case .windowsChanged:
            scheduleSync()
        case .frameChanged(let window):
            frameChanged(window)
        case .titleChanged(let window, let title):
            guard let con = tree.con(window: window), con.window?.title != title else { return }
            con.window?.title = title
            tree.events.append(.window(.title, container: con))
            scheduleCommit()
        }
    }

    private func handle(_ action: InputAction) {
        switch action {
        case .binding(let binding):
            onBinding?(binding)
        case .leftMouseDown(let point):
            checkHold(pressedAt: point)
        case .leftMouseUp(let point):
            checkHold(releasedAt: point)
        case .dragBegan(let kind, let point):
            modifierDragBegan(kind, at: point)
        case .dragMoved(_, let point):
            modifierDragMoved(to: point)
        case .dragEnded(_, let point):
            modifierDragEnded(at: point)
        case .pointerMoved(let point):
            pointerMoved(to: point)
        case .trackpadSwipe(let direction):
            handleTrackpadSwipe(direction)
        }
    }

    var focusedOutputShowsFullscreen: Bool {
        guard let focusedKey = tree.focusedOutput?.output.flatMap({ spaceKeys[$0.uuid] }) else { return false }
        return displaySpaces.first(where: { $0.display == focusedKey })?.showsFullscreen == true
    }

    private func handleTrackpadSwipe(_ direction: TrackpadSwipeDirection) {
        guard isRunning, !isPausedForPermission, !isStartingUp,
              !isMissionControlActive, !server.isMissionControlShowing,
              modifierDrag == nil, held == nil else { return }
        guard tree.fullscreenCon(in: tree.root, mode: .global) == nil else { return }
        let swipedOutputs = [tree.focusedOutput, tree.output(containing: server.cursor)].compactMap { $0 }
        let swipedDisplayKeys = swipedOutputs.compactMap { $0.output.flatMap { spaceKeys[$0.uuid] } }
        guard !displaySpaces.contains(where: { $0.showsFullscreen && swipedDisplayKeys.contains($0.display) }) else { return }
        for output in swipedOutputs {
            if let workspace = tree.visibleWorkspace(of: output),
               workspace.windowLeaves.contains(where: { con in
                   con.window.flatMap { records[$0.id]?.facts.isChangingFullscreen } == true
               }) {
                return
            }
        }
        guard let target = tree.swipeWorkspace(next: direction == .next, wrap: config.trackpadSwipeWrap) else { return }
        pendingUserActivation = nil
        tree.show(workspace: target)
        scheduleCommit()
    }

    // MARK: Config

    /// Applies a config that was just read: settings, colours, bindings, and a new layout pass.
    func apply(_ config: LoadedConfig) {
        loaded = config
        theme = config.theme
        tree.settings = ConfigLoader.treeSettings(config.config, outputs: displays())
        bindingProblems = input.load(config.config)
        input.reportsPointerMoves = config.config.focusFollowsMouse
        refreshSpaces()
        tree.events.append(.workspace(.reload, current: nil, old: nil))
        scheduleCommit()
    }

    private var windowContainers: [Con] {
        tree.allCons.filter { $0.window != nil } + parked.values.map(\.con)
    }

    func captureContainerBorders() -> [ConID: (BorderStyle, Int)] {
        Dictionary(uniqueKeysWithValues: windowContainers.map { ($0.id, ($0.borderStyle, $0.borderWidth)) })
    }

    func applyBorders(
        _ customization: BorderCustomization,
        previous: BorderCustomization,
        loaded updatedLoaded: LoadedConfig,
        restoreBorders: [ConID: (BorderStyle, Int)]? = nil
    ) {
        loaded = updatedLoaded
        theme = updatedLoaded.theme
        tree.settings = ConfigLoader.treeSettings(updatedLoaded.config, outputs: displays())
        if let restoreBorders {
            for con in windowContainers {
                if let saved = restoreBorders[con.id] {
                    con.borderStyle = saved.0
                    con.borderWidth = saved.1
                } else {
                    let setting = con.isInsideFloating ? customization.defaultFloatingBorder : customization.defaultBorder
                    con.borderStyle = setting.style
                    con.borderWidth = setting.style == .none ? 0 : -1
                }
            }
        } else {
            if customization.defaultBorder != previous.defaultBorder {
                applyDefaultBorder(customization.defaultBorder, floating: false)
            }
            if customization.defaultFloatingBorder != previous.defaultFloatingBorder {
                applyDefaultBorder(customization.defaultFloatingBorder, floating: true)
            }
        }
        scheduleCommit()
    }

    private func applyDefaultBorder(_ setting: BorderSetting, floating: Bool) {
        let width = setting.style == .none ? 0 : -1
        for con in windowContainers where con.isInsideFloating == floating {
            con.borderStyle = setting.style
            con.borderWidth = width
        }
    }

    // MARK: Displays and Spaces

    private static func sortedDisplayFrames(_ outputs: [OutputInfo]) -> [CGRect] {
        outputs.map(\.frame).sorted { lhs, rhs in
            (lhs.minX, lhs.minY, lhs.width, lhs.height) < (rhs.minX, rhs.minY, rhs.width, rhs.height)
        }
    }

    /// Brings the tree's outputs in line with the displays that are connected.
    func syncOutputs() {
        let connected = displays()
        tree.settings.reserved = ConfigLoader.reserved(config.reserved, outputs: connected)
        // New displays first: an output that is gone hands its workspaces to one that is there, so the last
        // old one must still be in the tree when its successor arrives. With no display at all (the moment
        // between unplugging one and waking another) the tree is left as it is.
        guard !connected.isEmpty else { return }
        lastPhysicalDisplayFrames = Self.sortedDisplayFrames(connected)
        for info in connected {
            if let con = tree.outputs.first(where: { $0.output?.uuid == info.uuid }) {
                if con.output != info { treeUpdateOutput(con, info) }
            } else {
                treeAddOutput(info)
            }
        }
        for con in tree.outputs where !connected.contains(where: { $0.uuid == con.output?.uuid }) {
            treeRemoveOutput(con)
        }
        keyOutputs()
        updatePointerFence()
    }

    /// Works out which set of Spaces each output has, from the displays as they were last read. An output
    /// whose display is missing there for the moment keeps the set it had: its Spaces are still its own.
    func keyOutputs() {
        var keys: [String: String] = [:]
        for uuid in tree.outputs.compactMap({ $0.output?.uuid }) {
            keys[uuid] = displaySpaces.spaceKey(forOutput: uuid) ?? spaceKeys[uuid]
        }
        spaceKeys = keys
    }

    /// The displays changed: outputs, Space roles, and everything that follows from them.
    func displaysChanged(afterWake: Bool = false) {
        guard isRunning else { return }
        if afterWake, server.hasAgentDisplayHandle {
            agentDisplayNeedsReposition = true
        }
        let physicalFrames = Self.sortedDisplayFrames(displays())
        let physicalChanged = !physicalFrames.isEmpty && physicalFrames != lastPhysicalDisplayFrames
        if physicalChanged {
            lastPhysicalDisplayFrames = physicalFrames
        }
        if server.hasAgentDisplayHandle,
           physicalChanged || agentDisplayNeedsReposition || server.agentDisplayNeedsReposition {
            agentDisplayNeedsReposition = false
            server.repositionAgentDisplay()
        }
        // A display that came, went or woke may have lost what its Spaces were told.
        forgetStageState()
        syncOutputs()
        refreshSpaces()
        _ = server.agentDisplay
        updatePointerFence()
        directAgents()
        scheduleSync()
        scheduleCommit()
    }

    /// At a first start the windows on each native Space become one workspace, numbered by the Space's place
    /// among its display's Spaces, so that a desktop arranged by hand keeps its grouping. Spaces ring made
    /// itself (left over from an earlier run whose tree is gone) come after the others.
    private func planImport() {
        importWorkspaces = [:]
        if tree.settings.workspaceScope == .output {
            for display in displaySpaces {
                let output = tree.outputs.first { $0.output.map { spaceKeys[$0.uuid] == display.display } ?? false }
                var number = 0
                var leftovers: [UInt64] = []
                for space in display.spaces where space.kind == .user {
                    if stages.created.contains(space.id) {
                        leftovers.append(space.id)
                    } else {
                        number += 1
                        importWorkspaces[space.id] = output.map { tree.scopedWorkspaceName(number: number, on: $0) } ?? String(number)
                    }
                }
                for space in leftovers {
                    number += 1
                    importWorkspaces[space] = output.map { tree.scopedWorkspaceName(number: number, on: $0) } ?? String(number)
                }
            }
            return
        }
        var number = 0
        var leftovers: [UInt64] = []
        for display in displaySpaces {
            for space in display.spaces where space.kind == .user {
                if stages.created.contains(space.id) {
                    leftovers.append(space.id)
                } else {
                    number += 1
                    importWorkspaces[space.id] = String(number)
                }
            }
        }
        for space in leftovers {
            number += 1
            importWorkspaces[space] = String(number)
        }
    }
}
