import AppKit
import Testing
@testable import RingOverlay

@MainActor
private func expectOverlayPanel(_ panel: NSPanel) {
    #expect(!panel.canBecomeKey)
    #expect(!panel.canBecomeMain)
    #expect(panel.ignoresMouseEvents)
    #expect(panel.styleMask.contains(.nonactivatingPanel))
    #expect(!panel.styleMask.contains(.titled))
    #expect(!panel.styleMask.contains(.resizable))
    #expect(!panel.isOpaque)
    #expect(panel.backgroundColor.alphaComponent == 0)
    #expect(!panel.hasShadow)
    #expect(!panel.hidesOnDeactivate)
    #expect(!panel.isReleasedWhenClosed)
    #expect(panel.animationBehavior == .none)
    #expect(panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]))
    #expect(!panel.collectionBehavior.contains(.managed))
    #expect(panel.isExcludedFromWindowsMenu)
    #expect(panel.sharingType == NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true).sharingType)
    #expect(!panel.isMovableByWindowBackground)
}

@MainActor
@Test func testsRunOnTheMainThread() {
    #expect(Thread.isMainThread)
}

@MainActor
@Test func ringPanelsAreClickThroughNonActivatingOverlays() throws {
    prepareAppKit()
    let server = FakeWindowServer(levels: [5: 3])
    let overlay = BorderOverlay(server: server)
    defer { overlay.removeAll() }
    overlay.update([BorderSpec(windowNumber: 5, frame: CGRect(x: 10, y: 10, width: 100, height: 100), widths: EdgeWidths(all: 2), colors: EdgeColors(all: TestColors.red))])
    let panel = try #require(overlay.panel(for: 5))
    expectOverlayPanel(panel)
    #expect(panel.level.rawValue == 3)
    let view = try #require(panel.contentView)
    #expect(view.hitTest(NSPoint(x: 1, y: 1)) == nil)
}
