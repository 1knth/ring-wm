import AppKit
import RingPrivate
import Testing

// Helpers for tests that run against the live WindowServer session. Every window a test looks at is one this
// process made; nothing here touches another app's windows, switches a Space or changes a setting.

/// The Spaces of every display: what a test must leave as it found it.
struct DesktopSnapshot: Equatable, CustomStringConvertible {
    struct Display: Equatable {
        var identifier: String
        var currentSpaceID: UInt64
        var spaces: [UInt64]
        var types: [RNSpaceType]
    }

    var displays: [Display]

    static func now() -> DesktopSnapshot {
        var list = RNDisplayList()
        guard rn_copy_displays(&list) == .success else { return DesktopSnapshot(displays: []) }
        defer { rn_display_list_free(&list) }
        return DesktopSnapshot(displays: displayEntries(of: list).map { display in
            let spaces = spaceEntries(of: display)
            return Display(
                identifier: String(cString: display.identifier),
                currentSpaceID: display.currentSpaceID,
                spaces: spaces.map(\.spaceID),
                types: spaces.map(\.type)
            )
        })
    }

    var description: String {
        displays.map { "\($0.identifier) current \($0.currentSpaceID) spaces \($0.spaces)" }.joined(separator: "; ")
    }
}

func displayEntries(of list: RNDisplayList) -> [RNDisplay] {
    guard let displays = list.displays else { return [] }
    return Array(UnsafeBufferPointer(start: displays, count: list.count))
}

func spaceEntries(of display: RNDisplay) -> [RNSpace] {
    Array(UnsafeBufferPointer(start: display.spaces, count: display.spaceCount))
}

/// Takes the ids out of a list and frees it.
func take(_ list: inout RNWindowIDList) -> [UInt32] {
    defer { rn_window_id_list_free(&list) }
    guard let ids = list.ids else { return [] }
    return Array(UnsafeBufferPointer(start: ids, count: list.count))
}

func spaceWindows(_ spaceIDs: [UInt64], owner: pid_t = getpid(), options: RNWindowListOptions = []) -> [UInt32] {
    var list = RNWindowIDList()
    guard rn_copy_space_windows(spaceIDs, spaceIDs.count, owner, options, &list) == .success else { return [] }
    return take(&list)
}

/// The display the test windows go on: the first managed display, which holds the main display's Spaces.
func mainDisplay() -> DesktopSnapshot.Display? {
    DesktopSnapshot.now().displays.first
}

/// Runs the main run loop, where SkyLight delivers notifications and AppKit finishes window work.
@MainActor func pump(_ seconds: Double) {
    CFRunLoopRunInMode(.defaultMode, seconds, false)
}

/// Pumps until the condition holds or the timeout passes; returns whether it held.
@MainActor func pump(until condition: () -> Bool, timeout: Double) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() >= deadline { return false }
        pump(0.01)
    }
    return true
}

/// A small titled window of this process, shown without activating the app (so the user's key window keeps
/// focus). `frame` is in global top-left coordinates, like everything SkyLight reports.
@MainActor final class TestWindow {
    let window: NSWindow

    init(frame: CGRect, level: NSWindow.Level = .normal) {
        TestWindow.setUpAppKit()
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let cocoaFrame = NSRect(x: frame.minX, y: screenHeight - frame.maxY, width: frame.width, height: frame.height)
        window = NSWindow(
            contentRect: cocoaFrame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.setFrame(cocoaFrame, display: false)
        window.title = "RingPrivateTests"
        window.isReleasedWhenClosed = false
        window.level = level
        window.animationBehavior = .none
        window.orderFrontRegardless()
    }

    var id: UInt32 { UInt32(window.windowNumber) }

    func close() {
        window.orderOut(nil)
        window.close()
    }

    private static var launched = false

    /// AppKit as an accessory app (no Dock icon, never activated). finishLaunching starts AppKit's
    /// Accessibility server, without which this process answers no Accessibility messages.
    static func setUpAppKit() {
        guard !launched else { return }
        launched = true
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
    }

    /// A spot on the main display's lower right, away from where other test hosts put their windows.
    static func spot(width: CGFloat = 220, height: CGFloat = 150, offset: CGFloat = 0) -> CGRect {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        return CGRect(x: bounds.maxX - width - 80 - offset, y: bounds.maxY - height - 120 - offset, width: width, height: height)
    }
}

func approximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 1) -> Bool {
    abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
        && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
}

/// Events the notify callback received, read and written on the main thread only.
nonisolated(unsafe) var receivedEvents: [RNEvent] = []
nonisolated(unsafe) var eventsOffMainThread = 0

let recordEvent: RNEventCallback = { event, _ in
    if pthread_main_np() == 0 { eventsOffMainThread += 1 }
    receivedEvents.append(event.pointee)
}
