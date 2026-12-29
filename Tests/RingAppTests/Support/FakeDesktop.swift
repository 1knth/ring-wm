import CoreGraphics
import RingLang
import RingPolicy
import Foundation
@testable import RingApp

// A Mac desktop in memory: displays with Spaces, apps with windows, a front app, a key window per app, a
// stacking order. It behaves as measured on macOS 15: a window moved to another Space
// keeps its frame and order, an unselected native tab is ordered out and on no Space, a tab that is selected
// shows up on the current Space, a Space can be drawn beside the current one and slid off screen, the Dock
// knows nothing of a Space it did not make, Accessibility answers a turn of the run loop later, and events
// arrive after the fact. `server` and `apps` are what the window manager talks to; the methods on `FakeDesktop` itself are
// the user and the apps doing things.

final class FakeDesktop {
    struct Display {
        var key: String
        var frame: CGRect
        var spaces: [SpaceEntry]
        /// The current Space, as WindowServer has it.
        var shown: UInt64
        /// The Space the Dock went to last, when that is not `shown`: the window manager made another Space
        /// current, which the Dock does not hear of. It is still drawn (measured on macOS 15.7.7).
        var dock: UInt64?
    }

    struct App {
        var pid: Int32
        var name: String
        var bundleID: String
        var startedAt: TimeInterval = 0
        var hidden = false
        /// The app does not answer Accessibility calls.
        var hung = false
        var keyWindow: UInt32?
    }

    struct Window {
        var id: UInt32
        var pid: Int32
        var frame: CGRect
        var space: UInt64
        var allSpaces = false
        var title: String
        var level = 0
        var parentID: UInt32 = 0
        var isDocument = true
        var orderedIn = true
        var isAppHiddenOverride: Bool?
        var changingFullscreen = false
        var minimized = false
        var role = "AXWindow"
        var canBecomeKey = true
        var subrole = "AXStandardWindow"
        var resizable = true
        var movable = true
        var hasCloseButton = true
        var hasFullscreenButton = true
        var modal = false
        var minSize = CGSize.zero
        /// Windows with the same group are tabs of one native tab group.
        var tabGroup: Int?
        var askedAboutByAccessibility = true
        var spaceBeforeFullscreen: UInt64?
    }

    static let finderPID: Int32 = 1
    static let dockPID: Int32 = 2

    let scheduler: VirtualScheduler
    private(set) var displays: [Display]
    private(set) var apps: [Int32: App] = [
        finderPID: App(pid: finderPID, name: "Finder", bundleID: "com.apple.finder"),
        dockPID: App(pid: dockPID, name: "Dock", bundleID: "com.apple.dock"),
    ]
    private(set) var windows: [UInt32: Window] = [:]
    /// Front to back.
    private(set) var order: [UInt32] = []
    private(set) var frontPID: Int32 = finderPID
    /// Apps by most recent activation, for what macOS activates when the front app goes away.
    private var activation: [Int32] = [finderPID]

    /// Spaces drawn besides the current one of their display.
    private(set) var drawn: Set<UInt64> = []
    /// The drawn Spaces in the order they were drawn. A window on every Space is drawn with the last of its
    /// display's, slid away or not; drawing a Space again while it is drawn does not move it to the end
    /// (measured on macOS 15.7.7).
    private(set) var drawOrder: [UInt64] = []
    /// Spaces slid off screen.
    private(set) var away: Set<UInt64> = []
    private(set) var made: Set<UInt64> = []

    /// "When switching to an application, switch to a Space with open windows".
    var autoSwoosh = false
    /// The most Spaces a display can have. Beyond it none is made, as on a Mac with sixteen desktops.
    var spaceLimit: Int?
    /// How long a Space move takes to land. While it is under way the window is on no Space.
    var moveLatency: TimeInterval = 0
    var capabilities = ServerCapabilities()
    /// WindowServer does not answer when asked for the windows, or for the displays' Spaces.
    var windowsUnreadable = false
    var spacesUnreadable = false
    /// Displays that are missing from the list of displays for the moment. Their Spaces still exist.
    var unlistedDisplays: Set<String> = []
    var isLeftMouseDown = false
    /// Whether Mission Control is on screen. Set it directly for a change nothing announces.
    var isMissionControlShowing = false
    var cursor = CGPoint.zero

    /// What the window manager did, in order: "move 3,4 > 9", "frame 3 0,0 500x400", "focus 3", "raise 3"...
    private(set) var log: [String] = []
    /// Things the window manager must never do.
    private(set) var violations: [String] = []

    private var nextWindow: UInt32 = 100
    private var nextSpace: UInt64 = 50
    private var nextPID: Int32 = 500
    private var nextTabGroup = 1

    private(set) lazy var server = FakeWindowServer(desktop: self)
    private(set) lazy var accessibility = FakeAccessibility(desktop: self)

    /// One display with one Space unless told otherwise.
    init(scheduler: VirtualScheduler, displays: [Display]? = nil) {
        self.scheduler = scheduler
        self.displays = displays ?? [Display(key: "A", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                             spaces: [SpaceEntry(id: 1)], shown: 1)]
    }

    /// What agents sent to windows, and the pictures they took.
    fileprivate(set) var posted: [(window: UInt32, input: AgentInput)] = []
    fileprivate(set) var postedTimes: [TimeInterval] = []
    var ignoresAgentActivation = false
    fileprivate(set) var captured: [(window: UInt32, path: String, native: Bool)] = []
    fileprivate(set) var capturedTimes: [TimeInterval] = []
    fileprivate(set) var recordingStoppedTimes: [(window: UInt32, time: TimeInterval)] = []
    fileprivate final class PendingRecordingStart {
        let path: String
        let cursor: Bool
        let onEnded: () -> Void
        var startCompletion: ((String?) -> Void)?
        var cancelled = false
        var stopCompletions: [(String?) -> Void] = []
        var startWork: ScheduledWork?

        init(path: String, cursor: Bool, onEnded: @escaping () -> Void, startCompletion: @escaping (String?) -> Void) {
            self.path = path
            self.cursor = cursor
            self.onEnded = onEnded
            self.startCompletion = startCompletion
        }
    }

    /// The windows being recorded, and the files.
    fileprivate(set) var recording: [UInt32: String] = [:]
    fileprivate(set) var startingRecordings: [UInt32: String] = [:]
    fileprivate var pendingRecordingStarts: [UInt32: PendingRecordingStart] = [:]
    fileprivate(set) var stoppingRecordings: Set<UInt32> = []
    fileprivate var stoppingRecordingCompletions: [UInt32: [(String?) -> Void]] = [:]
    fileprivate(set) var recordingCursor: Set<UInt32> = []
    var recordingStartDelay: TimeInterval = 0.1
    var recordingStopDelay: TimeInterval = 0.1
    var recordingStopErrors: [UInt32: String] = [:]
    fileprivate(set) var terminatedPIDs: [Int32] = []
    var refusesTerminatePIDs: Set<Int32> = []
    fileprivate(set) var signaledTermPIDs: [Int32] = []
    var refusesSigtermPIDs: Set<Int32> = []
    fileprivate(set) var cursorUpdates: [(time: TimeInterval, window: UInt32, update: AgentCursorUpdate)] = []
    fileprivate var recordingEnded: [UInt32: () -> Void] = [:]
    var shouldPost: (UInt32, AgentInput) -> Bool = { _, _ in true }
    /// Whether ring may record the screen.
    var mayCapture = true
    /// The Space each app was told to open its windows on.
    fileprivate(set) var assigned: [Int32: UInt64] = [:]
    /// This macOS has no way to tell an app that: every window opens on the Space its display shows.
    var ignoresAssignments = false
    var announcesNewWindows = true
    var refuseHidePIDs: Set<Int32> = []
    var ignoreHidePIDs: Set<Int32> = []
    var hideDelay: TimeInterval = 0
    var unhideDelay: TimeInterval = 0
    var focusDelay: TimeInterval = 0
    var supportsAgentDisplay = false
    var agentDisplayReady = true
    var agentDisplayNeedsReposition = false
    var agentDisplayRestoreDelay: TimeInterval?
    private(set) var hasPendingVirtualDisplayRestore = false
    private var pendingVirtualDisplayRestoreWork: ScheduledWork?
    private(set) var hasVirtualDisplayHandle = false
    private(set) var agentDisplay: AgentDisplayInfo?
    private(set) var agentDisplayCreateCount = 0
    private(set) var agentDisplayReleaseCount = 0
    private(set) var agentDisplayRepositionCount = 0
    var agentDisplaySize = CGSize(width: 1920, height: 1080)
    private var pendingAgentDisplaySpace: UInt64 = 0

    private func agentDisplayOrigin() -> CGPoint {
        var chosen: CGRect?
        for display in displays where !display.frame.isEmpty {
            if let current = chosen {
                if display.frame.maxX > current.maxX
                    || (display.frame.maxX == current.maxX && display.frame.maxY > current.maxY) {
                    chosen = display.frame
                }
            } else {
                chosen = display.frame
            }
        }
        return chosen.map { CGPoint(x: $0.maxX, y: $0.maxY) } ?? .zero
    }

    fileprivate func ensureAgentDisplay() -> AgentDisplayInfo? {
        if hasVirtualDisplayHandle {
            if agentDisplay == nil, agentDisplayReady, pendingAgentDisplaySpace != 0 {
                agentDisplay = AgentDisplayInfo(displayID: 999, spaceID: pendingAgentDisplaySpace,
                                                frame: CGRect(origin: agentDisplayOrigin(), size: agentDisplaySize))
            }
            return agentDisplay
        }
        guard supportsAgentDisplay else { return nil }
        pendingVirtualDisplayRestoreWork?.cancel()
        pendingVirtualDisplayRestoreWork = nil
        hasPendingVirtualDisplayRestore = false
        hasVirtualDisplayHandle = true
        nextSpace += 1
        pendingAgentDisplaySpace = nextSpace
        agentDisplayCreateCount += 1
        record("create agent display \(pendingAgentDisplaySpace)")
        guard agentDisplayReady else { return nil }
        let info = AgentDisplayInfo(displayID: 999, spaceID: pendingAgentDisplaySpace,
                                    frame: CGRect(origin: agentDisplayOrigin(), size: agentDisplaySize))
        agentDisplay = info
        return info
    }

    func finishAgentDisplayInitialization() {
        agentDisplayReady = true
        guard hasVirtualDisplayHandle, agentDisplay == nil, pendingAgentDisplaySpace != 0 else { return }
        agentDisplay = AgentDisplayInfo(displayID: 999, spaceID: pendingAgentDisplaySpace,
                                        frame: CGRect(origin: agentDisplayOrigin(), size: agentDisplaySize))
    }

    fileprivate func releaseAgentDisplay() {
        agentDisplayNeedsReposition = false
        guard hasVirtualDisplayHandle || agentDisplay != nil else { return }
        hasVirtualDisplayHandle = false
        agentDisplay = nil
        pendingAgentDisplaySpace = 0
        agentDisplayReleaseCount += 1
        record("release agent display")
        if let delay = agentDisplayRestoreDelay {
            pendingVirtualDisplayRestoreWork?.cancel()
            pendingVirtualDisplayRestoreWork = nil
            hasPendingVirtualDisplayRestore = true
            if delay.isFinite {
                pendingVirtualDisplayRestoreWork = scheduler.after(delay) { [weak self] in
                    self?.hasPendingVirtualDisplayRestore = false
                    self?.pendingVirtualDisplayRestoreWork = nil
                }
            }
        }
    }

    fileprivate func repositionAgentDisplay() {
        agentDisplayNeedsReposition = false
        guard hasVirtualDisplayHandle else { return }
        if let existing = agentDisplay {
            agentDisplay = AgentDisplayInfo(displayID: existing.displayID, spaceID: existing.spaceID,
                                            frame: CGRect(origin: agentDisplayOrigin(), size: existing.frame.size))
        }
        agentDisplayRepositionCount += 1
        record("reposition agent display")
    }

    fileprivate func stopRecordings() {
        let pendingStarts = pendingRecordingStarts
        pendingRecordingStarts.removeAll()
        startingRecordings.removeAll()
        for (_, pending) in pendingStarts {
            pending.cancelled = true
            pending.startWork?.cancel()
            pending.startWork = nil
            pending.onEnded()
            let startReply = pending.startCompletion
            pending.startCompletion = nil
            startReply?("recording stopped")
            let stops = pending.stopCompletions
            pending.stopCompletions.removeAll()
            for stop in stops { stop(nil) }
        }
        let stopping = stoppingRecordingCompletions
        stoppingRecordingCompletions.removeAll()
        stoppingRecordings.removeAll()
        for (_, completions) in stopping {
            for completion in completions { completion(nil) }
        }
        let active = recording.keys.sorted()
        guard !active.isEmpty else { return }
        record("stop recordings \(active.map(String.init).joined(separator: ","))")
        for window in active {
            recording.removeValue(forKey: window)
            recordingCursor.remove(window)
            recordingStoppedTimes.append((window, scheduler.now))
            let onEnded = recordingEnded.removeValue(forKey: window)
            onEnded?()
        }
    }

    func setDisplays(_ next: [Display]) {
        displays = next
    }

    func clearLog() { log.removeAll() }
    func endRecordingUnexpectedly(_ window: UInt32) {
        recording[window] = nil
        recordingCursor.remove(window)
        let onEnded = recordingEnded.removeValue(forKey: window)
        onEnded?()
    }
    fileprivate func record(_ entry: String) { log.append(entry) }
    fileprivate func violation(_ entry: String) { violations.append(entry) }

    // MARK: Events

    fileprivate func emit(_ event: ServerEvent) {
        scheduler.soon { [weak self] in self?.server.onEvent?(event) }
    }

    fileprivate func emit(_ event: AppEvent) {
        scheduler.soon { [weak self] in self?.accessibility.onEvent?(event) }
    }

    private func windowsChanged(_ pid: Int32) {
        emit(.windowsChanged)
        emit(.windowsChanged(pid: pid))
    }

    private func focusChanged(_ pid: Int32) {
        emit(.frontAppChanged)
        emit(.focusChanged(pid: pid))
    }

    // MARK: Reading

    func displayIndex(ofSpace space: UInt64) -> Int? {
        displays.firstIndex { $0.spaces.contains { $0.id == space } }
    }

    /// Whether what is on a Space can be seen: the Space is current or drawn, and not slid away.
    func isShown(_ space: UInt64) -> Bool {
        (displays.contains { $0.shown == space || $0.dock == space } || drawn.contains(space)) && !away.contains(space)
    }

    /// Whether a window that is on every Space (a launcher's panel, the desktop's icons) can be seen on a
    /// display: the Space it is drawn with, the one drawn last or else the Dock's, is not slid away.
    func allSpacesWindowsShown(_ display: Int = 0) -> Bool {
        let last = drawOrder.last { displayIndex(ofSpace: $0) == display }
        return isShown(last ?? displays[display].dock ?? displays[display].shown)
    }

    /// The Dock takes a display to one of its Spaces.
    private func dockGoes(to space: UInt64, display: Int) {
        displays[display].shown = space
        displays[display].dock = nil
    }

    func facts(_ id: UInt32) -> ServerFacts? {
        guard let window = windows[id], let app = apps[window.pid] else { return nil }
        let display = displayIndex(ofSpace: window.space)
        let kind = display.flatMap { index in displays[index].spaces.first { $0.id == window.space }?.kind }
        let isAppHidden = window.isAppHiddenOverride ?? app.hidden
        return ServerFacts(exists: true, pid: window.pid, level: window.level, parentID: window.parentID,
                           isDocument: window.isDocument,
                           isVisible: window.orderedIn && !window.minimized && !isAppHidden,
                           isMinimized: window.minimized, isAppHidden: isAppHidden,
                           isChangingFullscreen: window.changingFullscreen, spaceID: window.space,
                           isOnFullscreenSpace: kind == .fullscreen, frame: window.frame)
    }

    /// The windows a person would see on a display, front to back.
    func onScreen(_ display: Int = 0) -> [UInt32] {
        order.filter { id in
            guard let window = windows[id], let app = apps[window.pid] else { return false }
            return displayIndex(ofSpace: window.space) == display && isShown(window.space)
                && window.orderedIn && !window.minimized && !app.hidden
        }
    }

    func space(of id: UInt32) -> UInt64 { windows[id]?.space ?? 0 }

    func spaces(of id: UInt32) -> [UInt64] {
        guard let window = windows[id] else { return panels[id].map { [$0] } ?? [] }
        guard window.space != 0 else { return [] }
        guard window.allSpaces else { return [window.space] }
        let display = displayIndex(ofSpace: window.space) ?? 0
        let userSpaces = displays[display].spaces.filter { $0.kind == .user }.map(\.id)
        return userSpaces.contains(window.space) ? userSpaces : [window.space] + userSpaces
    }

    // MARK: ring's own windows

    /// The pid the window manager under test was told is its own.
    static let ringPID: Int32 = 4
    /// The Space each of ring's border windows that is up is on.
    private(set) var panels: [UInt32: UInt64] = [:]
    /// How long after a border window comes up AppKit puts it on the current Space, wherever it was sent
    /// meanwhile (2 to 11 ms on macOS 15.7.7).
    var panelSettle: TimeInterval = 0.01
    /// The moves of border windows that WindowServer drops, by how many are still to be dropped.
    var droppedPanelMoves = 0

    /// A border window comes on screen around a frame: on its display's current Space, now and again a moment
    /// later.
    func panelUp(_ id: UInt32, around frame: CGRect) {
        let display = displays.firstIndex { $0.frame.intersects(frame) } ?? 0
        panels[id] = displays[display].shown
        scheduler.after(panelSettle) { [weak self] in
            guard let self, self.panels[id] != nil else { return }
            self.panels[id] = self.displays[display].shown
        }
    }

    func panelDown(_ id: UInt32) { panels[id] = nil }

    /// Puts a border window on a Space behind ring's back.
    func strand(panel id: UInt32, on space: UInt64) { panels[id] = space }
    func frame(of id: UInt32) -> CGRect { windows[id]?.frame ?? .null }

    /// The window that gets the keyboard: the front app's key window.
    var keyWindow: UInt32? { apps[frontPID]?.keyWindow }

    // MARK: Apps

    @discardableResult func launch(_ name: String, bundle: String? = nil) -> Int32 {
        nextPID += 1
        apps[nextPID] = App(pid: nextPID, name: name, bundleID: bundle ?? "com.example.\(name.lowercased())",
                            startedAt: scheduler.now)
        return nextPID
    }

    func reusePID(_ pid: Int32, for name: String) {
        quit(pid)
        apps[pid] = App(pid: pid, name: name, bundleID: "com.example.\(name.lowercased())", startedAt: scheduler.now + 1)
    }

    func receive(_ input: AgentInput, window: UInt32, pid: Int32) {
        posted.append((window, input))
        postedTimes.append(scheduler.now)
        if input == .active(true), !ignoresAgentActivation { apps[pid]?.keyWindow = window }
    }

    func setHung(_ pid: Int32, _ hung: Bool) { apps[pid]?.hung = hung }

    private func activate(_ pid: Int32) {
        // WindowServer notes the app that comes to the front against every display's current Space.
        for display in displays { spaceFront[display.shown] = pid }
        frontPID = pid
        activation.removeAll { $0 == pid }
        activation.insert(pid, at: 0)
    }

    /// The user picks an app with Cmd-Tab or the Dock.
    func switchTo(_ pid: Int32) {
        let wasHidden = apps[pid]?.hidden == true
        if wasHidden { apps[pid]?.hidden = false }
        activate(pid)
        if autoSwoosh, let key = apps[pid]?.keyWindow, let window = windows[key], !isShown(window.space),
           !made.contains(window.space), let display = displayIndex(ofSpace: window.space) {
            dockGoes(to: window.space, display: display)
            emit(.spacesChanged)
        }
        if wasHidden {
            emit(.windowsChanged)
            emit(.appUnhidden(pid: pid))
        }
        focusChanged(pid)
    }

    /// An app activates itself.
    func activatesItself(_ pid: Int32, window: UInt32? = nil) {
        if let window { apps[pid]?.keyWindow = window }
        switchTo(pid)
    }

    func terminate(_ pid: Int32) {
        terminatedPIDs.append(pid)
        record("terminate \(pid)")
        guard !refusesTerminatePIDs.contains(pid) else { return }
        quit(pid)
    }

    func signalTerm(_ pid: Int32) {
        signaledTermPIDs.append(pid)
        record("sigterm \(pid)")
        guard !refusesSigtermPIDs.contains(pid) else { return }
        quit(pid)
    }

    func quit(_ pid: Int32) {
        for id in windows.values.filter({ $0.pid == pid }).map(\.id) { remove(id) }
        apps[pid] = nil
        activation.removeAll { $0 == pid }
        if frontPID == pid { frontPID = activation.first ?? Self.finderPID }
        emit(.windowsChanged)
        focusChanged(frontPID)
    }

    func hide(_ pid: Int32) {
        apps[pid]?.hidden = true
        if frontPID == pid {
            activation.removeAll { $0 == pid }
            activation.append(pid)
            frontPID = activation.first { apps[$0]?.hidden == false } ?? Self.finderPID
        }
        windowsChanged(pid)
        focusChanged(frontPID)
    }

    func unhide(_ pid: Int32) {
        apps[pid]?.hidden = false
        activate(pid)
        emit(.windowsChanged)
        emit(.appUnhidden(pid: pid))
        focusChanged(pid)
    }

    func activateWhileUnhiding(_ pid: Int32, unhideAfter delay: TimeInterval) {
        let savedKey = apps[pid]?.keyWindow
        apps[pid]?.keyWindow = nil
        activate(pid)
        focusChanged(pid)
        scheduler.after(delay) { [weak self] in
            guard let self, self.apps[pid] != nil else { return }
            self.apps[pid]?.hidden = false
            self.apps[pid]?.keyWindow = savedKey
            self.emit(.windowsChanged)
            self.emit(.appUnhidden(pid: pid))
            if self.frontPID == pid { self.focusChanged(pid) }
        }
    }

    fileprivate func setAppHidden(_ hidden: Bool, pid: Int32) -> Bool {
        guard apps[pid] != nil else { return false }
        record(hidden ? "hide app \(pid)" : "unhide app \(pid)")
        if hidden, refuseHidePIDs.contains(pid) { return false }
        if hidden, ignoreHidePIDs.contains(pid) { return true }
        let apply = { [weak self] in
            guard let self, self.apps[pid] != nil else { return }
            self.apps[pid]?.hidden = hidden
            if hidden, self.frontPID == pid {
                self.activation.removeAll { $0 == pid }
                self.activation.append(pid)
                self.frontPID = self.activation.first { self.apps[$0]?.hidden == false } ?? Self.finderPID
                self.focusChanged(self.frontPID)
            }
            self.windowsChanged(pid)
        }
        if hidden, hideDelay > 0 {
            scheduler.after(hideDelay, apply)
            return true
        }
        if !hidden, unhideDelay > 0 {
            scheduler.after(unhideDelay) { [weak self] in
                guard let self, self.apps[pid] != nil else { return }
                self.apps[pid]?.hidden = false
                self.emit(.windowsChanged)
                self.emit(.appUnhidden(pid: pid))
            }
            return true
        }
        guard apps[pid]?.hidden != hidden else { return true }
        apply()
        return true
    }

    // MARK: Windows

    /// An app opens a window on the Space its display shows. It becomes the app's key window and, unless
    /// `inBackground`, the app comes to the front.
    @discardableResult
    func open(_ pid: Int32, _ title: String = "", frame: CGRect = CGRect(x: 100, y: 100, width: 800, height: 600),
              display: Int = 0, inBackground: Bool = false, _ configure: (inout Window) -> Void = { _ in }) -> UInt32 {
        nextWindow += 1
        let space = (ignoresAssignments ? nil : assigned[pid]) ?? displays[display].shown
        var window = Window(id: nextWindow, pid: pid, frame: frame, space: space, title: title)
        configure(&window)
        windows[window.id] = window
        order.insert(window.id, at: 0)
        if window.orderedIn, window.canBecomeKey { apps[pid]?.keyWindow = window.id }
        if !inBackground {
            let wasHidden = apps[pid]?.hidden == true
            if wasHidden { apps[pid]?.hidden = false }
            activate(pid)
            if wasHidden { emit(.appUnhidden(pid: pid)) }
        }
        if window.orderedIn, announcesNewWindows { emit(.windowAppeared(window.id, pid: pid)) }
        windowsChanged(pid)
        if !inBackground { focusChanged(pid) }
        return window.id
    }

    fileprivate func accessibilityFinds(_ id: UInt32) -> Bool {
        guard let window = windows[id] else { return false }
        let onAgentDisplay = agentDisplay.map { $0.spaceID == window.space } ?? false
        guard window.askedAboutByAccessibility || onAgentDisplay || displays.contains(where: { $0.shown == window.space }) else { return false }
        windows[id]?.askedAboutByAccessibility = true
        return true
    }

    private func remove(_ id: UInt32) {
        guard let window = windows.removeValue(forKey: id) else { return }
        order.removeAll { $0 == id }
        guard apps[window.pid]?.keyWindow == id else { return }
        // The app makes its frontmost remaining window on screen key.
        apps[window.pid]?.keyWindow = order.first { other in
            guard let candidate = windows[other] else { return false }
            return candidate.pid == window.pid && candidate.orderedIn && !candidate.minimized && isShown(candidate.space)
        }
    }

    /// The window is closed: by the user, or by its app.
    func close(_ id: UInt32) {
        guard let window = windows[id] else { return }
        if let group = window.tabGroup, window.orderedIn,
           let neighbour = windows.values.first(where: { $0.tabGroup == group && $0.id != id }) {
            // Closing the selected tab shows its neighbour after the tab is gone.
            remove(id)
            windowsChanged(window.pid)
            scheduler.soon { [weak self] in self?.show(tab: neighbour.id, frame: window.frame) }
            return
        }
        remove(id)
        windowsChanged(window.pid)
        emit(.focusChanged(pid: window.pid))
    }

    func setTitle(_ id: UInt32, _ title: String) {
        windows[id]?.title = title
        emit(.titleChanged(id, title: title))
    }

    func minimize(_ id: UInt32, _ minimized: Bool = true, activates: Bool = true, key: Bool = true) {
        guard let window = windows[id] else { return }
        windows[id]?.minimized = minimized
        if minimized, apps[window.pid]?.keyWindow == id {
            apps[window.pid]?.keyWindow = nil
        } else if !minimized {
            if let display = displayIndex(ofSpace: window.space) ?? Optional(0) { windows[id]?.space = displays[display].shown }
            if activates {
                apps[window.pid]?.keyWindow = key ? id : nil
                activate(window.pid)
                order.removeAll { $0 == id }
                order.insert(id, at: 0)
            }
        }
        windowsChanged(window.pid)
        if activates || minimized { focusChanged(frontPID) }
    }

    func minimizeActivating(_ id: UInt32, fallback: UInt32) {
        guard let window = windows[id], let other = windows[fallback] else { return }
        windows[id]?.minimized = true
        if apps[window.pid]?.keyWindow == id { apps[window.pid]?.keyWindow = nil }
        activate(other.pid)
        apps[other.pid]?.keyWindow = fallback
        emit(.focusChanged(pid: other.pid, window: fallback))
    }

    /// An app takes a window off screen without closing it.
    func orderOut(_ id: UInt32) {
        guard let window = windows[id] else { return }
        windows[id]?.orderedIn = false
        if apps[window.pid]?.keyWindow == id { apps[window.pid]?.keyWindow = nil }
        windowsChanged(window.pid)
    }

    func orderIn(_ id: UInt32) {
        guard let window = windows[id] else { return }
        windows[id]?.orderedIn = true
        windowsChanged(window.pid)
    }

    func setWindowOrderedIn(_ id: UInt32, _ orderedIn: Bool) {
        windows[id]?.orderedIn = orderedIn
    }

    func setWindowAppHidden(_ id: UInt32, _ hidden: Bool?) {
        windows[id]?.isAppHiddenOverride = hidden
    }

    func setWindowSpace(_ id: UInt32, _ space: UInt64) {
        windows[id]?.space = space
    }

    /// The user clicks in a window.
    func click(_ id: UInt32) {
        guard let window = windows[id] else { return }
        cursor = CGPoint(x: window.frame.midX, y: window.frame.midY)
        apps[window.pid]?.keyWindow = id
        activate(window.pid)
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
        focusChanged(window.pid)
    }

    /// The window gets a new frame without ring: the user drags it (with `isLeftMouseDown` set) or its app
    /// moves it.
    func setFrame(_ id: UInt32, _ frame: CGRect) {
        guard windows[id] != nil, windows[id]?.frame != frame else { return }
        windows[id]?.frame = frame
        emit(ServerEvent.frameChanged(id))
    }

    // MARK: Native tabs

    /// Opens a new tab in a window's tab group and selects it, as Cmd-T does.
    @discardableResult func newTab(in id: UInt32, _ title: String = "") -> UInt32 {
        guard let window = windows[id] else { return 0 }
        let group = window.tabGroup ?? {
            nextTabGroup += 1
            windows[id]?.tabGroup = nextTabGroup
            return nextTabGroup
        }()
        nextWindow += 1
        var tab = Window(id: nextWindow, pid: window.pid, frame: window.frame, space: 0, title: title)
        tab.tabGroup = group
        tab.orderedIn = false
        windows[tab.id] = tab
        order.insert(tab.id, at: 0)
        selectTab(tab.id)
        return tab.id
    }

    /// Selects a tab: it is shown at the group's frame on the Space on screen, then the tab that was showing
    /// is ordered out. The two steps reach the window manager as separate events.
    func selectTab(_ id: UInt32) {
        guard let tab = windows[id], let group = tab.tabGroup,
              let selected = windows.values.first(where: { $0.tabGroup == group && $0.orderedIn && $0.id != id }) else { return }
        show(tab: id, frame: selected.frame)
        scheduler.soon { [weak self] in
            guard let self, self.windows[selected.id] != nil else { return }
            self.windows[selected.id]?.orderedIn = false
            self.windows[selected.id]?.space = 0
            self.windowsChanged(selected.pid)
        }
    }

    private func show(tab id: UInt32, frame: CGRect) {
        guard let tab = windows[id] else { return }
        let display = displays.firstIndex { $0.frame.intersects(frame) } ?? 0
        windows[id]?.orderedIn = true
        windows[id]?.frame = frame
        windows[id]?.space = displays[display].shown
        apps[tab.pid]?.keyWindow = id
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
        windowsChanged(tab.pid)
        emit(.focusChanged(pid: tab.pid))
    }

    // MARK: Spaces

    @discardableResult func addSpace(display: Int = 0, kind: SpaceKind = .user) -> UInt64 {
        nextSpace += 1
        displays[display].spaces.append(SpaceEntry(id: nextSpace, kind: kind))
        emit(.spacesChanged)
        return nextSpace
    }

    /// The user goes to another Space of a display.
    func show(space: UInt64) {
        guard let display = displayIndex(ofSpace: space) else { return }
        dockGoes(to: space, display: display)
        emit(.spacesChanged)
    }

    func restartDock() {
        record("restart dock")
        apps[Self.dockPID]?.startedAt = scheduler.now
        for display in displays.indices { displays[display].dock = nil }
    }

    /// The user removes a Space in Mission Control: its windows go to the Space the display shows.
    func removeSpace(_ space: UInt64) {
        guard let display = displayIndex(ofSpace: space), displays[display].spaces.count > 1 else { return }
        displays[display].spaces.removeAll { $0.id == space }
        if displays[display].dock == space { displays[display].dock = displays[display].spaces.first { !made.contains($0.id) }?.id }
        if displays[display].shown == space { dockGoes(to: displays[display].spaces[0].id, display: display) }
        for id in windows.keys where windows[id]?.space == space { windows[id]?.space = displays[display].shown }
        for id in panels.keys where panels[id] == space { panels[id] = displays[display].shown }
        emit(.spacesChanged)
        emit(.windowsChanged)
    }

    static let fullscreenStep: TimeInterval = 0.015
    static let fullscreenAnimation: TimeInterval = 0.4
    var refusesFullscreen = false

    private func beginFullscreenChange(_ id: UInt32) {
        guard let window = windows[id] else { return }
        windows[id]?.orderedIn = false
        windows[id]?.changingFullscreen = true
        windowsChanged(window.pid)
    }

    private func endFullscreenChange(_ id: UInt32, frame: CGRect) {
        guard let window = windows[id] else { return }
        windows[id]?.orderedIn = true
        windows[id]?.changingFullscreen = false
        setFrame(id, frame)
        windowsChanged(window.pid)
    }

    func enterNativeFullscreen(_ id: UInt32) {
        guard let window = windows[id], let display = displayIndex(ofSpace: window.space) else { return }
        beginFullscreenChange(id)
        setFrame(id, displays[display].frame)
        scheduler.after(Self.fullscreenStep) { [weak self] in
            guard let self, let asking = self.windows[id] else { return }
            let dock = self.displays[display].dock ?? self.displays[display].shown
            guard !self.refusesFullscreen, asking.space == dock, self.displays[display].shown == dock, !self.made.contains(dock) else {
                self.record("fullscreen refused \(id)")
                self.endFullscreenChange(id, frame: window.frame)
                return
            }
            let fullscreen = self.addSpace(display: display, kind: .fullscreen)
            self.windows[id]?.spaceBeforeFullscreen = dock
            self.windows[id]?.space = fullscreen
            self.windowsChanged(window.pid)
            self.finishFullscreenChange(id, display: display, dockGoesTo: fullscreen, frame: self.displays[display].frame)
        }
    }

    func exitNativeFullscreen(_ id: UInt32, restoredFrame: CGRect) {
        guard let window = windows[id], let display = displayIndex(ofSpace: window.space),
              let before = window.spaceBeforeFullscreen else { return }
        let desktop = displayIndex(ofSpace: before) == display ? before : displays[display].spaces[0].id
        beginFullscreenChange(id)
        scheduler.after(Self.fullscreenStep) { [weak self] in
            guard let self else { return }
            self.windows[id]?.space = desktop
            self.windows[id]?.spaceBeforeFullscreen = nil
            self.windowsChanged(window.pid)
            self.finishFullscreenChange(id, display: display, dockGoesTo: desktop, removing: window.space, frame: restoredFrame)
        }
    }

    private func finishFullscreenChange(_ id: UInt32, display: Int, dockGoesTo space: UInt64, removing gone: UInt64? = nil,
                                        frame: CGRect) {
        scheduler.after(Self.fullscreenAnimation) { [weak self] in
            guard let self else { return }
            self.dockGoes(to: space, display: display)
            self.displays[display].spaces.removeAll { $0.id == gone }
            self.emit(.spacesChanged)
            self.scheduler.after(Self.fullscreenStep) { [weak self] in self?.endFullscreenChange(id, frame: frame) }
        }
    }

    func setMissionControl(_ showing: Bool) {
        isMissionControlShowing = showing
        emit(.missionControlChanged)
    }

    // MARK: What the window manager asks for

    fileprivate func moveWindows(_ ids: [UInt32], to space: UInt64) -> Bool {
        guard capabilities.moveToSpace else { return false }
        guard displayIndex(ofSpace: space) != nil || agentDisplay?.spaceID == space else {
            violation("move to a Space that does not exist: \(space)")
            return true
        }
        record("move \(ids.map(String.init).joined(separator: ",")) > \(space)")
        for id in ids where facts(id)?.isOnFullscreenSpace == true { violation("took window \(id) off its full-screen Space") }
        let land = { [weak self] in
            guard let self else { return }
            for id in ids where self.windows[id] != nil { self.windows[id]?.space = space }
            for id in ids where self.panels[id] != nil {
                if self.droppedPanelMoves > 0 {
                    self.droppedPanelMoves -= 1
                } else {
                    self.panels[id] = space
                }
            }
            self.emit(.windowsChanged)
        }
        if moveLatency > 0 {
            for id in ids where windows[id] != nil { windows[id]?.space = 0 }
            scheduler.after(moveLatency, land)
        } else {
            land()
        }
        return true
    }

    fileprivate func createSpace(display key: String) -> UInt64? {
        guard capabilities.createSpace, let display = displays.firstIndex(where: { $0.key == key }) else { return nil }
        if let spaceLimit, displays[display].spaces.count >= spaceLimit { return nil }
        nextSpace += 1
        displays[display].spaces.append(SpaceEntry(id: nextSpace, uuid: "space \(nextSpace)"))
        made.insert(nextSpace)
        record("create space \(nextSpace)")
        emit(.spacesChanged)
        return nextSpace
    }

    fileprivate func setStage(_ space: UInt64, away isAway: Bool) {
        guard capabilities.stages else { return violation("slid a Space on a macOS that cannot") }
        guard displayIndex(ofSpace: space) != nil else { return violation("slid a Space that does not exist: \(space)") }
        record("stage \(space) \(isAway ? "away" : "on")")
        if isAway { away.insert(space) } else { away.remove(space) }
    }

    fileprivate func draw(_ spaces: [UInt64]) {
        guard capabilities.stages else { return violation("drew a Space on a macOS that cannot") }
        record("show \(spaces.map(String.init).joined(separator: ","))")
        for space in spaces where !drawn.contains(space) { drawOrder.append(space) }
        drawn.formUnion(spaces)
    }

    fileprivate func undraw(_ spaces: [UInt64]) {
        guard capabilities.stages else { return violation("hid a Space on a macOS that cannot") }
        record("hide \(spaces.map(String.init).joined(separator: ","))")
        drawn.subtract(spaces)
        drawOrder.removeAll(where: spaces.contains)
    }

    /// The app WindowServer has in front on each Space.
    private(set) var spaceFront: [UInt64: Int32] = [:]

    fileprivate func setFront(_ pid: Int32, space: UInt64) {
        guard capabilities.stages else { return violation("set a Space's front app on a macOS that cannot") }
        spaceFront[space] = pid
    }

    fileprivate func setCurrent(_ space: UInt64, display key: String) {
        guard capabilities.stages else { return violation("set the current Space on a macOS that cannot") }
        guard let display = displays.firstIndex(where: { $0.key == key }),
              displays[display].spaces.contains(where: { $0.id == space }) else {
            return violation("made a Space current that is not on display \(key): \(space)")
        }
        record("current \(space)")
        guard displays[display].shown != space else { return }
        if displays[display].dock == space {
            displays[display].dock = nil
        } else if displays[display].dock == nil {
            displays[display].dock = displays[display].shown
        }
        displays[display].shown = space
        emit(.spacesChanged)
        // WindowServer brings the Space's front app forward, as measured on macOS 15.7.7: the one it has
        // noted for the Space if that app has a window there, else the owner of the frontmost window there.
        func hasWindow(_ pid: Int32) -> Bool {
            windows.values.contains { $0.pid == pid && $0.space == space && $0.orderedIn && !$0.minimized }
        }
        let top = order.first { windows[$0]?.space == space && windows[$0]?.orderedIn == true }.flatMap { windows[$0]?.pid }
        let noted = spaceFront[space].flatMap { hasWindow($0) || $0 == Self.finderPID ? $0 : nil }
        if let pid = noted ?? top, apps[pid] != nil, pid != frontPID {
            activate(pid)
            focusChanged(pid)
        }
    }

    fileprivate func destroySpace(_ space: UInt64) -> Bool {
        guard capabilities.destroySpace, let display = displayIndex(ofSpace: space) else { return false }
        if displays[display].shown == space {
            violation("destroyed the Space on screen")
            return false
        }
        record("destroy space \(space)")
        drawn.remove(space)
        drawOrder.removeAll { $0 == space }
        away.remove(space)
        made.remove(space)
        displays[display].spaces.removeAll { $0.id == space }
        for id in windows.keys where windows[id]?.space == space { windows[id]?.space = displays[display].shown }
        for id in panels.keys where panels[id] == space { panels[id] = displays[display].shown }
        emit(.spacesChanged)
        return true
    }

    fileprivate func focus(_ id: UInt32, pid: Int32, raise: Bool) {
        guard let window = windows[id], window.pid == pid else {
            violation("focused a window that does not exist: \(id)")
            return
        }
        if !isShown(window.space) { violation("focused window \(id), which is not on screen") }
        if window.changingFullscreen { violation("focused window \(id) while macOS changes its full screen") }
        record(raise ? "focus+raise \(id)" : "focus \(id)")
        let apply = { [weak self] in
            guard let self, self.windows[id] != nil else { return }
            self.apps[pid]?.keyWindow = id
            self.activate(pid)
            if raise {
                self.order.removeAll { $0 == id }
                self.order.insert(id, at: 0)
            }
            self.focusChanged(pid)
        }
        if focusDelay > 0 {
            scheduler.after(focusDelay, apply)
        } else {
            apply()
        }
    }

    fileprivate func focusDesktop() {
        record("focus desktop")
        apps[Self.finderPID]?.keyWindow = nil
        activate(Self.finderPID)
        focusChanged(Self.finderPID)
    }

    fileprivate func raise(_ id: UInt32) {
        guard windows[id] != nil else { return }
        record("raise \(id)")
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
    }

    fileprivate func write(frame: CGRect, to id: UInt32) -> CGRect? {
        guard var window = windows[id] else { return nil }
        if window.changingFullscreen { violation("moved window \(id) while macOS changes its full screen") }
        var actual = frame
        if window.resizable {
            actual.size.width = max(frame.width, window.minSize.width)
            actual.size.height = max(frame.height, window.minSize.height)
        } else {
            actual.size = window.frame.size
        }
        if !window.movable { actual.origin = window.frame.origin }
        record("frame \(id) \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))")
        if window.frame != actual {
            window.frame = actual
            windows[id] = window
            emit(ServerEvent.frameChanged(id))
        }
        return actual
    }

    fileprivate func pressCloseButton(_ id: UInt32) -> Bool {
        guard let window = windows[id], window.hasCloseButton else { return false }
        record("close \(id)")
        close(id)
        return true
    }
}

// MARK: - The ports

final class FakeWindowServer: WindowServer {
    private unowned let desktop: FakeDesktop
    var onEvent: ((ServerEvent) -> Void)?

    init(desktop: FakeDesktop) { self.desktop = desktop }

    var capabilities: ServerCapabilities { desktop.capabilities }
    var agentDisplay: AgentDisplayInfo? { desktop.agentDisplay }
    var hasAgentDisplayHandle: Bool { desktop.hasVirtualDisplayHandle }
    var agentDisplayNeedsReposition: Bool { desktop.agentDisplayNeedsReposition }
    var hasPendingVirtualDisplayRestore: Bool { desktop.hasPendingVirtualDisplayRestore }

    func ensureAgentDisplay() -> AgentDisplayInfo? { desktop.ensureAgentDisplay() }
    func releaseAgentDisplay() { desktop.releaseAgentDisplay() }
    func repositionAgentDisplay() { desktop.repositionAgentDisplay() }

    func displaySpaces() -> [DisplaySpaces]? {
        guard !desktop.spacesUnreadable else { return nil }
        return desktop.displays.filter { !desktop.unlistedDisplays.contains($0.key) }
            .map { DisplaySpaces(display: $0.key, shown: $0.shown, spaces: $0.spaces) }
    }

    func spaceExists(_ space: UInt64) -> Bool {
        desktop.displayIndex(ofSpace: space) != nil || desktop.agentDisplay?.spaceID == space
    }

    func windows(known: Set<UInt32>) -> [UInt32: ServerFacts]? {
        guard !desktop.windowsUnreadable else { return nil }
        var all: [UInt32: ServerFacts] = [:]
        for (id, window) in desktop.windows where window.space != 0 || known.contains(id) { all[id] = desktop.facts(id) }
        for (id, space) in desktop.panels { all[id] = ServerFacts(pid: FakeDesktop.ringPID, spaceID: space, frame: .zero) }
        return all
    }

    func facts(_ window: UInt32) -> ServerFacts? { desktop.facts(window) }
    func spaces(of window: UInt32) -> [UInt64] { desktop.spaces(of: window) }

    func windows(of pid: Int32) -> [UInt32: ServerFacts] {
        var shown: [UInt32: ServerFacts] = [:]
        for (id, window) in desktop.windows where window.pid == pid && window.space != 0 {
            if let facts = desktop.facts(id), facts.isVisible { shown[id] = facts }
        }
        return shown
    }

    func assign(_ pid: Int32, toSpace space: UInt64) { desktop.assigned[pid] = space == 0 ? nil : space }
    private(set) var watched: Set<UInt32> = []
    func watch(_ windows: Set<UInt32>) { watched = windows }
    func cornerRadius(_ window: UInt32) -> CGFloat? { 10 }
    func move(_ windows: [UInt32], toSpace space: UInt64) -> Bool { desktop.moveWindows(windows, to: space) }
    func createSpace(forDisplay key: String) -> UInt64? { desktop.createSpace(display: key) }
    func destroySpace(_ space: UInt64) -> Bool { desktop.destroySpace(space) }
    func setStage(_ space: UInt64, away: Bool) { desktop.setStage(space, away: away) }
    func show(_ spaces: [UInt64]) { desktop.draw(spaces) }
    func hide(_ spaces: [UInt64]) { desktop.undraw(spaces) }
    func setCurrentSpace(_ space: UInt64, forDisplay key: String) { desktop.setCurrent(space, display: key) }
    func setFrontApp(_ pid: Int32, ofSpace space: UInt64) { desktop.setFront(pid, space: space) }
    func frontPID() -> Int32 { desktop.frontPID }
    func focus(_ window: UInt32, pid: Int32, raise: Bool, previous: UInt32?) { desktop.focus(window, pid: pid, raise: raise) }
    func focusDesktop(ofScreen frame: CGRect) { desktop.focusDesktop() }
    func desktopPID() -> Int32 { FakeDesktop.finderPID }
    func dockPID() -> Int32? { FakeDesktop.dockPID }
    func restartDock() { desktop.restartDock() }

    func window(at point: CGPoint) -> UInt32? {
        desktop.displays.indices.flatMap { desktop.onScreen($0) }.first { desktop.frame(of: $0).contains(point) }
    }

    func post(_ input: AgentInput, to window: UInt32, pid: Int32) -> Bool {
        if desktop.windows[window]?.pid != pid { desktop.violation("input for window \(window) sent to pid \(pid)") }
        guard desktop.shouldPost(window, input) else { return false }
        desktop.receive(input, window: window, pid: pid)
        return true
    }

    func capture(_ window: UInt32, to path: String, native: Bool, completion: @escaping (String?) -> Void) {
        guard desktop.mayCapture else { return completion("ring may not record the screen") }
        desktop.captured.append((window, path, native))
        desktop.capturedTimes.append(desktop.scheduler.now)
        // The picture takes a moment, as the real one does.
        desktop.scheduler.after(0.1) { completion(nil) }
    }

    func record(_ window: UInt32, to path: String, cursor: Bool, onEnded: @escaping () -> Void, completion: @escaping (String?) -> Void) {
        guard desktop.mayCapture else { return completion("ring may not record the screen") }
        guard desktop.recording[window] == nil,
              desktop.pendingRecordingStarts[window] == nil,
              !desktop.stoppingRecordings.contains(window) else {
            return completion("window \(window) is already being recorded")
        }
        let pending = FakeDesktop.PendingRecordingStart(
            path: path,
            cursor: cursor,
            onEnded: onEnded,
            startCompletion: completion
        )
        desktop.startingRecordings[window] = path
        desktop.pendingRecordingStarts[window] = pending
        pending.startWork = desktop.scheduler.after(desktop.recordingStartDelay) { [weak desktop, weak pending] in
            guard let desktop, let pending, desktop.pendingRecordingStarts[window] === pending else { return }
            desktop.pendingRecordingStarts[window] = nil
            desktop.startingRecordings[window] = nil
            guard !pending.cancelled else { return }
            desktop.recording[window] = pending.path
            if pending.cursor { desktop.recordingCursor.insert(window) }
            desktop.recordingEnded[window] = pending.onEnded
            let startReply = pending.startCompletion
            pending.startCompletion = nil
            startReply?(nil)
        }
    }

    func stopRecording(_ window: UInt32, completion: @escaping (String?) -> Void) {
        if let pending = desktop.pendingRecordingStarts[window] {
            pending.stopCompletions.append(completion)
            guard !pending.cancelled else { return }
            pending.cancelled = true
            pending.startWork?.cancel()
            pending.startWork = nil
            desktop.stoppingRecordings.insert(window)
            desktop.recordingStoppedTimes.append((window, desktop.scheduler.now))
            desktop.scheduler.after(desktop.recordingStopDelay) { [weak desktop, weak pending] in
                guard let desktop, let pending, desktop.pendingRecordingStarts[window] === pending else { return }
                desktop.pendingRecordingStarts[window] = nil
                desktop.startingRecordings[window] = nil
                desktop.stoppingRecordings.remove(window)
                let error = desktop.recordingStopErrors.removeValue(forKey: window)
                pending.onEnded()
                let startReply = pending.startCompletion
                pending.startCompletion = nil
                startReply?("recording stopped")
                let stops = pending.stopCompletions
                pending.stopCompletions.removeAll()
                for reply in stops { reply(error) }
            }
            return
        }
        if desktop.stoppingRecordings.contains(window) {
            desktop.stoppingRecordingCompletions[window, default: []].append(completion)
            return
        }
        guard desktop.recording.removeValue(forKey: window) != nil else {
            return completion("window \(window) is not being recorded")
        }
        desktop.recordingCursor.remove(window)
        desktop.recordingStoppedTimes.append((window, desktop.scheduler.now))
        desktop.stoppingRecordings.insert(window)
        desktop.stoppingRecordingCompletions[window, default: []].append(completion)
        let onEnded = desktop.recordingEnded.removeValue(forKey: window)
        desktop.scheduler.after(desktop.recordingStopDelay) { [weak desktop] in
            guard let desktop else { return }
            desktop.stoppingRecordings.remove(window)
            let completions = desktop.stoppingRecordingCompletions.removeValue(forKey: window) ?? []
            let error = desktop.recordingStopErrors.removeValue(forKey: window)
            onEnded?()
            for reply in completions { reply(error) }
        }
    }

    func stopRecordings() {
        desktop.stopRecordings()
    }

    func isRecording(_ window: UInt32) -> Bool {
        desktop.recording[window] != nil
            || desktop.startingRecordings[window] != nil
            || desktop.stoppingRecordings.contains(window)
    }

    func isRecordingWithCursor(_ window: UInt32) -> Bool {
        desktop.recordingCursor.contains(window)
    }

    var hasActiveRecordings: Bool {
        !desktop.recording.isEmpty
            || !desktop.startingRecordings.isEmpty
            || !desktop.stoppingRecordings.isEmpty
    }

    func updateRecordingCursor(_ update: AgentCursorUpdate, for window: UInt32) {
        desktop.cursorUpdates.append((desktop.scheduler.now, window, update))
    }

    var cursor: CGPoint { desktop.cursor }
    func warpCursor(to point: CGPoint) { desktop.cursor = point }
    var isLeftMouseDown: Bool { desktop.isLeftMouseDown }
    var isMissionControlShowing: Bool { desktop.isMissionControlShowing }
}

final class FakeAccessibility: Accessibility {
    private unowned let desktop: FakeDesktop
    var onEvent: ((AppEvent) -> Void)?
    var isTrusted = true
    private(set) var tracked: Set<Int32> = []
    /// How long an app that does not answer keeps a caller waiting.
    static let timeout: TimeInterval = 1

    init(desktop: FakeDesktop) { self.desktop = desktop }

    func track(pid: Int32) { tracked.insert(pid) }
    func untrack(pid: Int32) { tracked.remove(pid) }

    /// How long an app takes to answer. Zero answers on the next turn of the run loop.
    var answerDelay: TimeInterval = 0
    var frameCallbackDelay: TimeInterval = 0
    var setFrameOverride: ((UInt32, CGRect) -> CGRect?)?
    var dropFocusedWindowForPIDs: Set<Int32> = []
    private var pendingWrites: [UInt32: ScheduledWork] = [:]

    /// Answers a turn of the run loop later, or with nothing after the timeout when the app is hung.
    private func ask<T>(_ pid: Int32, _ completion: @escaping (T?) -> Void, _ answer: @escaping () -> T?) {
        if desktop.apps[pid]?.hung == true {
            desktop.scheduler.after(Self.timeout) { completion(nil) }
        } else if answerDelay > 0 {
            desktop.scheduler.after(answerDelay) { completion(answer()) }
        } else {
            desktop.scheduler.soon { completion(answer()) }
        }
    }

    func describe(_ window: UInt32, pid: Int32, completion: @escaping (WindowDescription?) -> Void) {
        ask(pid, completion) { [desktop] in
            guard let found = desktop.windows[window], found.pid == pid,
                  desktop.accessibilityFinds(window) else { return nil }
            let facts = AccessibilityFacts(role: found.role, subrole: found.subrole, title: found.title,
                                           isResizable: found.resizable, isMovable: found.movable,
                                           hasCloseButton: found.hasCloseButton,
                                           hasFullscreenButton: found.hasFullscreenButton, isModal: found.modal)
            return WindowDescription(facts: facts, frame: found.frame)
        }
    }

    func isTabbed(_ window: UInt32, pid: Int32, completion: @escaping (Bool) -> Void) {
        ask(pid, { completion($0 ?? false) }) { [desktop] in
            guard let group = desktop.windows[window]?.tabGroup else { return false }
            return desktop.windows.values.filter { $0.tabGroup == group }.count > 1
        }
    }

    func focusedWindow(pid: Int32, completion: @escaping (UInt32?) -> Void) {
        if dropFocusedWindowForPIDs.contains(pid) { return }
        ask(pid, completion) { [desktop] in desktop.apps[pid]?.keyWindow }
    }

    private func enqueueWrite(_ window: UInt32, pid: Int32, perform: @escaping () -> CGRect?,
                              completion: @escaping (CGRect?) -> Void) {
        pendingWrites[window]?.cancel()
        let work = ScheduledWork()
        pendingWrites[window] = work
        let deliver: (CGRect?) -> Void = { [desktop] actual in
            if self.frameCallbackDelay > 0, desktop.apps[pid]?.hung != true {
                desktop.scheduler.after(self.frameCallbackDelay) { completion(actual) }
            } else {
                completion(actual)
            }
        }
        let finish: () -> Void = {
            guard !work.isCancelled else { return }
            if self.pendingWrites[window] === work { self.pendingWrites[window] = nil }
            deliver(perform())
        }
        if desktop.apps[pid]?.hung == true {
            desktop.scheduler.after(Self.timeout) {
                guard !work.isCancelled else { return }
                if self.pendingWrites[window] === work { self.pendingWrites[window] = nil }
                completion(nil)
            }
        } else if answerDelay > 0 {
            desktop.scheduler.after(answerDelay, finish)
        } else {
            desktop.scheduler.soon(finish)
        }
    }

    func setFrame(_ window: UInt32, pid: Int32, to frame: CGRect, completion: @escaping (CGRect?) -> Void) {
        let perform: () -> CGRect? = { [desktop] in
            if let override = self.setFrameOverride {
                return override(window, frame)
            }
            return desktop.write(frame: frame, to: window)
        }
        enqueueWrite(window, pid: pid, perform: perform, completion: completion)
    }

    func glide(_ window: UInt32, pid: Int32, to origin: CGPoint) {
        enqueueWrite(window, pid: pid, perform: { [desktop] in
            guard let size = desktop.windows[window]?.frame.size else { return nil }
            return desktop.write(frame: CGRect(origin: origin, size: size), to: window)
        }, completion: { _ in })
    }

    func raise(_ window: UInt32, pid: Int32, completion: (() -> Void)?) {
        desktop.raise(window)
        if let completion { desktop.scheduler.soon(completion) }
    }

    func close(_ window: UInt32, pid: Int32, completion: @escaping (Bool) -> Void) {
        ask(pid, { completion($0 ?? false) }) { [desktop] in desktop.pressCloseButton(window) }
    }

    func setMinimized(_ window: UInt32, pid: Int32, _ minimized: Bool) { desktop.minimize(window, minimized) }

    func setNativeFullscreen(_ window: UInt32, pid: Int32, _ fullscreen: Bool) {
        if fullscreen { desktop.enterNativeFullscreen(window) }
    }

    @discardableResult
    func setHidden(_ hidden: Bool, for pid: Int32) -> Bool {
        desktop.setAppHidden(hidden, pid: pid)
    }

    func forget(_ window: UInt32, pid: Int32) {}
}

final class FakeOverlays: Overlays {
    private(set) var borders: [BorderDrawing] = []
    private(set) var isHidden = false
    private(set) var followed: [UInt32: CGRect] = [:]
    var pinsToSpaces = false
    weak var desktop: FakeDesktop?
    static let borderOffset: UInt32 = 10_000
    var windows: [OverlayWindow] {
        borders.filter { $0.isOnScreen || up.contains($0.window) }
            .map { OverlayWindow(id: $0.window + Self.borderOffset, target: $0.window) }
    }
    private var up: Set<UInt32> = []
    private var fresh: [UInt32] = []
    func takeFreshWindows() -> [UInt32] {
        defer { fresh = [] }
        return fresh.map { $0 + Self.borderOffset }
    }

    private(set) var restacks = 0

    func show(borders: [BorderDrawing], restack: Bool) {
        if restack { restacks += 1 }
        self.borders = borders
        for gone in up.subtracting(borders.map(\.window)) { desktop?.panelDown(gone + Self.borderOffset) }
        up.formIntersection(borders.map(\.window))
        for border in borders where border.isOnScreen && up.insert(border.window).inserted {
            fresh.append(border.window)
            desktop?.panelUp(border.window + Self.borderOffset, around: border.frame)
        }
    }

    func follow(_ window: UInt32, to frame: CGRect) { followed[window] = frame }
    private(set) var restackedWindows: [UInt32] = []
    func restack(_ window: UInt32) { restackedWindows.append(window) }
    func setHidden(_ hidden: Bool) { isHidden = hidden }
}

/// Bindings without an event tap: the test fires them by key description.
final class FakeInput: Input {
    var onAction: ((InputAction) -> Void)?
    var areaAt: ((CGPoint) -> PointerArea?)?
    var claimsDrag: ((DragKind, CGPoint) -> Bool)?
    private(set) var config = Config()
    private(set) var mode = BindingMode.defaultName
    var reportsPointerMoves = false
    var userActedRecently = false
    var isSecureInput = false
    var isSuspended = false
    var allowedPointerRects: [CGRect] = []
    /// When a mouse button last went down, on the scheduler's clock.
    var lastMouseDown: TimeInterval?

    func mousePressed(since time: TimeInterval) -> Bool {
        lastMouseDown.map { $0 > time } ?? false
    }

    func load(_ config: Config) -> [String] {
        self.config = config
        if !config.modes.contains(where: { $0.name == mode }) { mode = BindingMode.defaultName }
        return []
    }

    func setMode(_ name: String) -> Bool {
        guard config.modes.contains(where: { $0.name == name }) else { return false }
        mode = name
        return true
    }

    /// Presses a bound key of the current mode, written as in the config after variables: "Mod1+Shift+h".
    /// False when the current mode has no such binding.
    @discardableResult func press(_ keys: String) -> Bool {
        guard let bindings = config.modes.first(where: { $0.name == mode })?.bindings,
              let binding = bindings.first(where: { $0.keyDescription.caseInsensitiveCompare(keys) == .orderedSame }) else { return false }
        userActedRecently = true
        onAction?(.binding(binding))
        return true
    }
}
