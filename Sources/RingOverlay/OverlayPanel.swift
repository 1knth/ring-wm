import AppKit
import Darwin

/// Where an overlay panel sits relative to the window it decorates.
public enum StackingOrder: Hashable, Sendable {
    /// Directly below the target window, so the target and its shadow cover the overlay.
    case below
    /// Directly above the target window.
    case above

    var orderingMode: NSWindow.OrderingMode {
        switch self {
        case .below: .below
        case .above: .above
        }
    }
}

/// Every entry point of the overlay managers touches AppKit and so belongs on the main thread.
func assertMainThread(_ function: StaticString = #function) {
    precondition(Thread.isMainThread, "RingOverlay: \(function) must be called on the main thread")
}

/// The window all overlays are made of: a borderless, transparent, shadowless panel that never
/// takes focus or activates the application, is never animated, and stays out of the window
/// menu, the window cycle and Mission Control's arrangement.
///
/// Unpinned it joins all Spaces, so that it shows on whichever Space is current; the application
/// hides the overlays whose target is not on screen. Pinned it is on one Space like any window,
/// for an application that keeps it on the Space of its target.
final class OverlayPanel: NSPanel {
    static let roamingBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
    static let pinnedBehavior: NSWindow.CollectionBehavior = [.ignoresCycle, .fullScreenNone]

    var isPinned: Bool {
        get { !collectionBehavior.contains(.canJoinAllSpaces) }
        set {
            guard newValue != isPinned else { return }
            collectionBehavior = newValue ? Self.pinnedBehavior : Self.roamingBehavior
        }
    }

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = Self.roamingBehavior
        isExcludedFromWindowsMenu = true
        ignoresMouseEvents = true
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = false
        isRestorable = false
        level = .normal
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Overlays follow their targets wherever they are, including partly off screen.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// The parts of the window system the managers depend on. The live implementation talks to
/// AppKit and the window server; tests substitute one that puts nothing on screen and records
/// the stacking requests.
@MainActor
protocol OverlayWindowServer: AnyObject {
    /// The current display arrangement.
    var displays: DisplayLayout { get }
    /// Called after `displays` changed: a screen was added or removed, rearranged or rescaled.
    var displaysChanged: (() -> Void)? { get set }
    /// The window levels of the given windows; windows the window server does not know are absent.
    func windowLevels(_ windows: [CGWindowID]) -> [CGWindowID: Int]
    /// Orders a panel directly above or below another window, showing it if it was hidden.
    func order(_ panel: NSWindow, _ mode: NSWindow.OrderingMode, relativeTo window: CGWindowID)
    func placeWindow(_ panel: NSWindow, topLeft origin: CGPoint)
}

extension OverlayWindowServer {
    func placeWindow(_ panel: NSWindow, topLeft origin: CGPoint) {}
}

/// Removes a notification observer when released.
private final class ObserverToken {
    let token: NSObjectProtocol

    init(_ token: NSObjectProtocol) {
        self.token = token
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}

/// The window system itself.
@MainActor
final class LiveWindowServer: OverlayWindowServer {
    private(set) var displays: DisplayLayout
    var displaysChanged: (() -> Void)?
    private var observer: ObserverToken?

    init() {
        displays = Self.currentDisplays()
        let token = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDisplays() }
        }
        observer = ObserverToken(token)
    }

    private func refreshDisplays() {
        let current = Self.currentDisplays()
        guard current != displays else { return }
        displays = current
        displaysChanged?()
    }

    private static func currentDisplays() -> DisplayLayout {
        let screens = NSScreen.screens
        let primaryHeight = screens.first?.frame.height ?? 0
        return DisplayLayout(
            primaryHeight: primaryHeight,
            screens: screens.map { screen in
                DisplayLayout.Screen(
                    frame: OverlayGeometry.topLeftRect(fromAppKit: screen.frame, primaryHeight: primaryHeight),
                    scale: screen.backingScaleFactor
                )
            }
        )
    }

    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias WindowLevelFn = @convention(c) (Int32, UInt32, UnsafeMutablePointer<Int32>) -> CGError
    private typealias MoveWindowFn = @convention(c) (Int32, UInt32, UnsafePointer<CGPoint>) -> CGError

    private static let slsMainConnection: MainConnectionFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SLSMainConnectionID") else { return nil }
        return unsafeBitCast(sym, to: MainConnectionFn.self)
    }()

    private static let slsGetWindowLevel: WindowLevelFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SLSGetWindowLevel") else { return nil }
        return unsafeBitCast(sym, to: WindowLevelFn.self)
    }()

    private static let slsMoveWindow: MoveWindowFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SLSMoveWindow") else { return nil }
        return unsafeBitCast(sym, to: MoveWindowFn.self)
    }()

    func windowLevels(_ windows: [CGWindowID]) -> [CGWindowID: Int] {
        guard !windows.isEmpty else { return [:] }
        if let getMain = Self.slsMainConnection, let getLevel = Self.slsGetWindowLevel {
            let cid = getMain()
            if cid != 0 {
                var levels: [CGWindowID: Int] = [:]
                levels.reserveCapacity(windows.count)
                for wid in windows where wid != kCGNullWindowID {
                    var level: Int32 = 0
                    if getLevel(cid, wid, &level) == .success {
                        levels[wid] = Int(level)
                    }
                }
                return levels
            }
        }
        let filtered = windows.filter { $0 != kCGNullWindowID }
        guard !filtered.isEmpty else { return [:] }
        var values: [UnsafeRawPointer?] = filtered.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let array = CFArrayCreate(kCFAllocatorDefault, &values, values.count, nil),
              let descriptions = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]]
        else { return [:] }
        var levels: [CGWindowID: Int] = [:]
        for description in descriptions {
            guard let number = description[kCGWindowNumber as String] as? Int,
                  let level = description[kCGWindowLayer as String] as? Int,
                  let window = CGWindowID(exactly: number)
            else { continue }
            levels[window] = level
        }
        return levels
    }

    func order(_ panel: NSWindow, _ mode: NSWindow.OrderingMode, relativeTo window: CGWindowID) {
        panel.order(mode, relativeTo: Int(window))
    }

    func placeWindow(_ panel: NSWindow, topLeft origin: CGPoint) {
        guard let getMain = Self.slsMainConnection, let move = Self.slsMoveWindow,
              let wid = CGWindowID(exactly: panel.windowNumber), wid != 0 else { return }
        let cid = getMain()
        guard cid != 0 else { return }
        var point = origin
        _ = move(cid, wid, &point)
    }
}

/// One overlay panel, its content view, and the window it is stacked against.
@MainActor
final class OverlaySlot<Content: NSView> {
    let panel: OverlayPanel
    let content: Content
    var target: CGWindowID
    var stacking: StackingOrder
    /// Whether the panel was ordered in and has not been hidden since.
    var isShown = false
    /// The frame last given to the panel, in AppKit coordinates.
    var appKitFrame: CGRect?
    var topLeftOrigin: CGPoint?

    init(panel: OverlayPanel, content: Content, target: CGWindowID, stacking: StackingOrder) {
        self.panel = panel
        self.content = content
        self.target = target
        self.stacking = stacking
    }
}

/// Allocates, reuses, places, stacks and hides the panels of one overlay manager.
///
/// Putting a new window on screen costs milliseconds while showing an existing one costs
/// microseconds, and a workspace switch replaces every overlay at once, so panels that are no
/// longer needed are kept hidden for reuse instead of being closed.
@MainActor
final class OverlayPanels<Content: NSView> {
    let server: OverlayWindowServer
    private let spareLimit: Int
    private let makeContent: () -> Content
    private var spares: [OverlaySlot<Content>] = []
    /// How many panels were ever allocated, as opposed to reused.
    private(set) var allocations = 0
    /// Whether panels are on one Space each rather than on all of them. Applies to every panel handed out
    /// from now on; the manager sets it on the ones it holds.
    var pinsToSpaces = false {
        didSet {
            for slot in spares { slot.panel.isPinned = pinsToSpaces }
        }
    }
    /// Panels put on screen since `takeFresh()` was last called.
    private var fresh: [NSWindow] = []

    /// The window numbers of the panels that were put on screen since the last call. A panel comes up on the
    /// Space that is current at that moment, wherever it was before.
    func takeFresh() -> [CGWindowID] {
        defer { fresh.removeAll() }
        return fresh.compactMap { CGWindowID(exactly: $0.windowNumber) }.filter { $0 != 0 }
    }

    init(
        server: OverlayWindowServer,
        spareLimit: Int = 16,
        makeContent: @escaping () -> Content
    ) {
        self.server = server
        self.spareLimit = spareLimit
        self.makeContent = makeContent
    }

    /// A hidden panel for `target`, reused when one is spare.
    func take(target: CGWindowID, stacking: StackingOrder) -> OverlaySlot<Content> {
        if let slot = spares.popLast() {
            slot.target = target
            slot.stacking = stacking
            slot.appKitFrame = nil
            slot.topLeftOrigin = nil
            return slot
        }
        let panel = OverlayPanel()
        panel.isPinned = pinsToSpaces
        let content = makeContent()
        panel.contentView = content
        allocations += 1
        return OverlaySlot(panel: panel, content: content, target: target, stacking: stacking)
    }

    /// Hides a panel and keeps it for reuse, or closes it when enough are spare already.
    func give(_ slot: OverlaySlot<Content>) {
        hide(slot)
        if spares.count < spareLimit {
            spares.append(slot)
        } else {
            slot.panel.close()
        }
    }

    /// Closes the spare panels.
    func drain() {
        for slot in spares { slot.panel.close() }
        spares.removeAll()
    }

    func hide(_ slot: OverlaySlot<Content>) {
        slot.panel.orderOut(nil)
        slot.isShown = false
    }

    /// Gives the panel `frame` (top-left global points); returns whether it changed.
    @discardableResult
    func place(_ slot: OverlaySlot<Content>, topLeft frame: CGRect) -> Bool {
        slot.topLeftOrigin = frame.origin
        let rect = OverlayGeometry.appKitRect(fromTopLeft: frame, primaryHeight: server.displays.primaryHeight)
        guard rect != slot.appKitFrame else { return false }
        if let current = slot.appKitFrame, current.size == rect.size {
            slot.panel.setFrameOrigin(rect.origin)
        } else {
            slot.panel.setFrame(rect, display: false)
        }
        slot.appKitFrame = rect
        return true
    }

    func syncOrigin(_ slot: OverlaySlot<Content>) {
        guard let origin = slot.topLeftOrigin else { return }
        server.placeWindow(slot.panel, topLeft: origin)
    }

    /// Gives each panel its target's window level and orders it directly above or below the
    /// target, showing it. A panel whose target the window server does not know is hidden, since
    /// there is nothing to stack it against. Returns how many panels were ordered.
    @discardableResult
    func stack(_ slots: [OverlaySlot<Content>]) -> Int {
        guard !slots.isEmpty else { return 0 }
        let levels = server.windowLevels(slots.map(\.target))
        var ordered = 0
        for slot in slots {
            guard let level = levels[slot.target] else {
                hide(slot)
                continue
            }
            if slot.panel.level.rawValue != level {
                slot.panel.level = NSWindow.Level(rawValue: level)
            }
            if !slot.isShown, let origin = slot.topLeftOrigin {
                server.placeWindow(slot.panel, topLeft: origin)
            }
            server.order(slot.panel, slot.stacking.orderingMode, relativeTo: slot.target)
            if !slot.isShown { fresh.append(slot.panel) }
            slot.isShown = true
            ordered += 1
        }
        return ordered
    }
}
