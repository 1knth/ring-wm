import AppKit
import Testing
@testable import RingOverlay

@MainActor
private func expectOverlayPanel(_ panel: NSPanel, ignoresMouse: Bool) {
    #expect(!panel.canBecomeKey)
    #expect(!panel.canBecomeMain)
    #expect(panel.ignoresMouseEvents == ignoresMouse)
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
    expectOverlayPanel(panel, ignoresMouse: true)
    #expect(panel.level.rawValue == 3)
    let view = try #require(panel.contentView)
    #expect(view.hitTest(NSPoint(x: 1, y: 1)) == nil)
}

@MainActor
@Test func titleBarPanelsTakeTheMouseWithoutBecomingKey() throws {
    prepareAppKit()
    let server = FakeWindowServer(levels: [5: 0])
    let overlay = TitleBarOverlay(style: TitleBarStyle(), server: server)
    defer { overlay.removeAll() }
    let colors = TabColors(border: TestColors.blue, background: TestColors.black, text: TestColors.white)
    overlay.update([TitleBarSpec(id: 1, frame: CGRect(x: 10, y: 10, width: 200, height: 20), windowNumber: 5, tabs: [
        TitleBarTab(id: 1, frame: CGRect(x: 10, y: 10, width: 200, height: 20), title: "One", colors: colors),
    ])])
    let panel = try #require(overlay.panel(for: 1))
    expectOverlayPanel(panel, ignoresMouse: false)
    #expect(panel.level == .normal)
    let view = try #require(overlay.view(for: 1))
    #expect(view.acceptsFirstMouse(for: nil))
    #expect(!view.mouseDownCanMoveWindow)
    #expect(panel.contentView === view)
}
