import AppKit
import Testing
@testable import RingOverlay

private let normal = TabColors(border: TestColors.blue, background: TestColors.black, text: TestColors.white)
private let focused = TabColors(border: TestColors.green, background: TestColors.blue, text: TestColors.white)

/// A tabbed bar: the tabs split the frame evenly from left to right, with ids 1, 2, 3...
private func tabbedBar(
    _ id: Int,
    _ frame: CGRect,
    window: CGWindowID = 5,
    titles: [String] = ["One", "Two", "Three"],
    colors: [TabColors]? = nil,
    states: [TabState]? = nil,
    stacking: StackingOrder = .above
) -> TitleBarSpec {
    let width = frame.width / CGFloat(titles.count)
    let tabs = titles.enumerated().map { index, title in
        TitleBarTab(
            id: index + 1,
            frame: CGRect(x: frame.minX + CGFloat(index) * width, y: frame.minY, width: width, height: frame.height),
            title: title,
            colors: colors?[index] ?? normal,
            state: states?[index] ?? []
        )
    }
    return TitleBarSpec(id: id, frame: frame, windowNumber: window, stacking: stacking, tabs: tabs)
}

private func moved(_ bar: TitleBarSpec, dx: CGFloat, dy: CGFloat) -> TitleBarSpec {
    var bar = bar
    bar.frame = bar.frame.offsetBy(dx: dx, dy: dy)
    for index in bar.tabs.indices {
        bar.tabs[index].frame = bar.tabs[index].frame.offsetBy(dx: dx, dy: dy)
    }
    return bar
}

@MainActor
private func makeOverlay(levels: [CGWindowID: Int] = [5: 0, 6: 0]) -> (TitleBarOverlay, FakeWindowServer) {
    prepareAppKit()
    let server = FakeWindowServer(levels: levels)
    return (TitleBarOverlay(style: TitleBarStyle(), server: server), server)
}

private let frame1 = CGRect(x: 100, y: 50, width: 300, height: 20)
private let frame2 = CGRect(x: 500, y: 50, width: 200, height: 60)

@MainActor
@Test func textAndColourChangesRedrawOnlyTheAffectedBar() throws {
    let (overlay, server) = makeOverlay()
    defer { overlay.removeAll() }
    var expected = TitleBarOverlay.Statistics()
    overlay.update([tabbedBar(1, frame1), tabbedBar(2, frame2, titles: ["A", "B", "C"])])
    expected.created = 2
    expected.ordered = 2
    #expect(overlay.statistics == expected)
    #expect(overlay.barIDs == [1, 2])

    overlay.update([tabbedBar(1, frame1), tabbedBar(2, frame2, titles: ["A", "B", "C"])], restack: false)
    #expect(overlay.statistics == expected)

    let view1 = try #require(overlay.view(for: 1))
    let view2 = try #require(overlay.view(for: 2))
    let requests1 = view1.redrawRequests
    let requests2 = view2.redrawRequests
    overlay.update([tabbedBar(1, frame1, titles: ["One", "Renamed", "Three"]), tabbedBar(2, frame2, titles: ["A", "B", "C"])], restack: false)
    expected.redrawn += 1
    #expect(overlay.statistics == expected)
    #expect(view1.redrawRequests == requests1 + 1)
    #expect(view2.redrawRequests == requests2)

    overlay.update([tabbedBar(1, frame1, titles: ["One", "Renamed", "Three"]), tabbedBar(2, frame2, titles: ["A", "B", "C"], colors: [focused, normal, normal])], restack: false)
    expected.redrawn += 1
    #expect(overlay.statistics == expected)
    #expect(view1.redrawRequests == requests1 + 1)
    #expect(view2.redrawRequests == requests2 + 1)

    // A change of state alone is not drawn.
    overlay.update([tabbedBar(1, frame1, titles: ["One", "Renamed", "Three"]), tabbedBar(2, frame2, titles: ["A", "B", "C"], colors: [focused, normal, normal], states: [.focused, [], .urgent])], restack: false)
    #expect(overlay.statistics == expected)
    #expect(view2.redrawRequests == requests2 + 1)
    #expect(overlay.spec(for: 2)?.tabs[2].state == .urgent)

    // Moving a bar with its tabs by whole points moves it.
    let bar1 = tabbedBar(1, frame1, titles: ["One", "Renamed", "Three"])
    let bar2 = tabbedBar(2, frame2, titles: ["A", "B", "C"], colors: [focused, normal, normal], states: [.focused, [], .urgent])
    overlay.update([moved(bar1, dx: 30, dy: 7), bar2], restack: false)
    expected.moved += 1
    #expect(overlay.statistics == expected)

    // Resizing redraws.
    overlay.update([moved(bar1, dx: 30, dy: 7), tabbedBar(2, frame2.insetBy(dx: 0, dy: 10), titles: ["A", "B", "C"])], restack: false)
    expected.redrawn += 1
    #expect(overlay.statistics == expected)

    // A bar missing from the set is removed; a new one reuses its panel.
    overlay.update([moved(bar1, dx: 30, dy: 7)], restack: false)
    expected.removed += 1
    #expect(overlay.statistics == expected)
    overlay.update([moved(bar1, dx: 30, dy: 7), tabbedBar(3, frame2)], restack: false)
    expected.created += 1
    expected.ordered += 1
    #expect(overlay.statistics == expected)
    #expect(overlay.panelsAllocated == 2)

    // A new style redraws every bar.
    overlay.style = TitleBarStyle(font: TitleFont(family: "monospace", size: 8))
    expected.redrawn += 2
    #expect(overlay.statistics == expected)
    #expect(server.orders.count == expected.ordered)
}

@MainActor
@Test func barPanelsTakeTheBarFrameInAppKitCoordinates() throws {
    let (overlay, _) = makeOverlay()
    defer { overlay.removeAll() }
    overlay.update([tabbedBar(1, CGRect(x: 100.5, y: 50, width: 300, height: 20))])
    let panel = try #require(overlay.panel(for: 1))
    #expect(panel.frame == CGRect(x: 100, y: 930, width: 301, height: 20))
    let view = try #require(overlay.view(for: 1))
    #expect(view.content.bar == CGRect(x: 0.5, y: 0, width: 300, height: 20))
    #expect(view.content.tabs.map(\.frame.minX) == [0.5, 100.5, 200.5])
}

@MainActor
@Test func fastPathMovesABarWithItsTabs() throws {
    let (overlay, server) = makeOverlay()
    defer { overlay.removeAll() }
    overlay.update([tabbedBar(1, frame1)])
    overlay.resetStatistics()
    server.clearOrders()
    overlay.move(1, to: CGPoint(x: 140, y: 80))
    #expect(overlay.statistics.moved == 1)
    #expect(overlay.statistics.redrawn == 0)
    #expect(server.orders.isEmpty)
    let spec = try #require(overlay.spec(for: 1))
    #expect(spec.frame == CGRect(x: 140, y: 80, width: 300, height: 20))
    #expect(spec.tabs.map(\.frame.minX) == [140, 240, 340])
    #expect(spec.tabs.allSatisfy { $0.frame.minY == 80 })
    #expect(try #require(overlay.view(for: 1)).redrawRequests == 1)
    #expect(try #require(overlay.panel(for: 1)).frame.origin == CGPoint(x: 140, y: 900))

    overlay.move(1, to: CGPoint(x: 140.5, y: 80))
    #expect(overlay.statistics.redrawn == 1)
    overlay.move(99, to: .zero)
    overlay.move(1, to: CGPoint(x: CGFloat.nan, y: 0))
    #expect(overlay.statistics.moved == 1 && overlay.statistics.redrawn == 1)
}

@MainActor
@Test func barsAreStackedAgainstTheirWindows() throws {
    let (overlay, server) = makeOverlay(levels: [5: 0, 6: 2])
    defer { overlay.removeAll() }
    overlay.update([tabbedBar(1, frame1, window: 5, stacking: .above), tabbedBar(2, frame2, window: 6, stacking: .below)])
    let panel1 = try #require(overlay.panel(for: 1))
    let panel2 = try #require(overlay.panel(for: 2))
    #expect(server.orders.contains(FakeWindowServer.Order(panel: ObjectIdentifier(panel1), mode: .above, target: 5)))
    #expect(server.orders.contains(FakeWindowServer.Order(panel: ObjectIdentifier(panel2), mode: .below, target: 6)))
    #expect(panel2.level.rawValue == 2)

    server.clearOrders()
    overlay.restack(6)
    #expect(server.orders.map(\.target) == [6])

    // Moving a bar to another window restacks it even without restack.
    server.clearOrders()
    overlay.update([tabbedBar(1, frame1, window: 6), tabbedBar(2, frame2, window: 6, stacking: .below)], restack: false)
    #expect(server.orders == [FakeWindowServer.Order(panel: ObjectIdentifier(panel1), mode: .above, target: 6)])
}

@MainActor
@Test func hiddenBarsStayHiddenUntilShown() {
    let (overlay, server) = makeOverlay()
    defer { overlay.removeAll() }
    overlay.update([tabbedBar(1, frame1)])
    overlay.hideAll()
    server.clearOrders()
    overlay.update([tabbedBar(1, frame1), tabbedBar(2, frame2)])
    overlay.restack(5)
    #expect(server.orders.isEmpty)
    #expect(!overlay.isShown(1) && !overlay.isShown(2))
    overlay.showAll()
    #expect(overlay.isShown(1) && overlay.isShown(2))
    #expect(server.orders.count == 2)
}

@MainActor
@Test func restackLeavesTheBarOfAHiddenWindowDown() {
    let (overlay, _) = makeOverlay()
    defer { overlay.removeAll() }
    var spec = tabbedBar(1, frame1)
    overlay.update([spec])
    spec.isOnScreen = false
    overlay.update([spec])
    overlay.hideAll()
    overlay.showAll()
    overlay.restack(5)
    #expect(!overlay.isShown(1))
}

@MainActor
@Test func barsWithUnusableFramesAreAbsent() {
    let (overlay, _) = makeOverlay()
    defer { overlay.removeAll() }
    overlay.update([tabbedBar(1, frame1), tabbedBar(2, frame2)])
    overlay.update([tabbedBar(1, .zero), tabbedBar(2, CGRect(x: 0, y: 0, width: CGFloat.nan, height: 20)), tabbedBar(3, CGRect(x: 0, y: 0, width: 10, height: -1))])
    #expect(overlay.barIDs.isEmpty)
    #expect(overlay.statistics.removed == 2)
    overlay.update([tabbedBar(4, frame1), tabbedBar(4, frame2)])
    #expect(overlay.spec(for: 4)?.frame == frame2)
}

@Test func hitTestingMapsPointsToTabs() {
    let bar = CGRect(x: 0, y: 0, width: 300, height: 20)
    let tabs = tabbedBar(1, bar).tabs.map { TitleBarView.Tab($0, offset: .zero) }
    #expect(TitleBarView.tabID(at: CGPoint(x: 50, y: 10), in: tabs, bar: bar) == 1)
    #expect(TitleBarView.tabID(at: CGPoint(x: 100, y: 10), in: tabs, bar: bar) == 2)
    #expect(TitleBarView.tabID(at: CGPoint(x: 199.9, y: 0), in: tabs, bar: bar) == 2)
    #expect(TitleBarView.tabID(at: CGPoint(x: 299.9, y: 19.9), in: tabs, bar: bar) == 3)
    #expect(TitleBarView.tabID(at: CGPoint(x: 300, y: 10), in: tabs, bar: bar) == nil)
    #expect(TitleBarView.tabID(at: CGPoint(x: -1, y: 10), in: tabs, bar: bar) == nil)
    #expect(TitleBarView.tabID(at: CGPoint(x: 50, y: 20), in: tabs, bar: bar) == nil)
}

@Test func hitTestingStackedTabsOverlapsAndGaps() {
    let bar = CGRect(x: 0, y: 0, width: 200, height: 60)
    func tab(_ id: Int, _ frame: CGRect) -> TitleBarView.Tab {
        TitleBarView.Tab(TitleBarTab(id: id, frame: frame, title: "\(id)", colors: normal), offset: .zero)
    }
    let stacked = [tab(1, CGRect(x: 0, y: 0, width: 200, height: 20)), tab(2, CGRect(x: 0, y: 20, width: 200, height: 20)), tab(3, CGRect(x: 0, y: 40, width: 200, height: 20))]
    #expect(TitleBarView.tabID(at: CGPoint(x: 10, y: 25), in: stacked, bar: bar) == 2)
    #expect(TitleBarView.tabID(at: CGPoint(x: 10, y: 59), in: stacked, bar: bar) == 3)
    let overlapping = [tab(1, CGRect(x: 0, y: 0, width: 150, height: 20)), tab(2, CGRect(x: 100, y: 0, width: 100, height: 20))]
    #expect(TitleBarView.tabID(at: CGPoint(x: 120, y: 10), in: overlapping, bar: bar) == 2)
    let degenerate = [tab(1, CGRect(x: 0, y: 0, width: 50, height: 20)), tab(2, CGRect(x: 120, y: 0, width: -60, height: 20)), tab(3, CGRect(x: 0, y: 0, width: CGFloat.nan, height: 20))]
    #expect(TitleBarView.tabID(at: CGPoint(x: 80, y: 10), in: degenerate, bar: bar) == nil)
    #expect(TitleBarView.tabID(at: CGPoint(x: 10, y: 10), in: degenerate, bar: bar) == 1)
}

// MARK: - Mouse

@MainActor
private func mouse(_ type: NSEvent.EventType, at point: CGPoint, clickCount: Int = 1, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(
        with: type,
        location: point,
        modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: 0,
        context: nil,
        eventNumber: 0,
        clickCount: clickCount,
        pressure: 1
    ))
}

@MainActor
@Test func mouseDownReportsBarTabButtonAndGlobalLocation() throws {
    let (overlay, _) = makeOverlay()
    defer { overlay.removeAll() }
    var clicks: [TitleBarClick] = []
    overlay.onClick = { clicks.append($0) }
    overlay.update([tabbedBar(1, frame1)])
    let view = try #require(overlay.view(for: 1))
    // The panel is at AppKit (100, 930); (150, 10) in it is top-left global (250, 60), over the
    // second tab.
    view.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 150, y: 10), clickCount: 2, modifiers: [.command, .capsLock]))
    view.rightMouseDown(with: try mouse(.rightMouseDown, at: CGPoint(x: 20, y: 5)))
    let middle = try #require(CGEvent(mouseEventSource: nil, mouseType: .otherMouseDown, mouseCursorPosition: .zero, mouseButton: .center))
    view.otherMouseDown(with: try #require(NSEvent(cgEvent: middle)))
    try #require(clicks.count == 3)
    #expect(clicks[0] == TitleBarClick(barID: 1, tabID: 2, button: .left, location: CGPoint(x: 250, y: 60), modifiers: [.command, .capsLock], clickCount: 2))
    #expect(clicks[1].button == .right)
    #expect(clicks[1].tabID == 1)
    #expect(clicks[1].location == CGPoint(x: 120, y: 65))
    #expect(clicks[2].button == .middle)
}

@MainActor
@Test func leftDragPastTheThresholdReportsPhasesWithGlobalLocations() throws {
    let (overlay, _) = makeOverlay()
    defer { overlay.removeAll() }
    var drags: [TitleBarDrag] = []
    overlay.onDrag = { drags.append($0) }
    overlay.update([tabbedBar(1, frame1)])
    let view = try #require(overlay.view(for: 1))
    view.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 150, y: 10)))
    #expect(overlay.isTrackingDrag)
    // Drag events arrive through a local monitor, in screen coordinates.
    overlay.trackDrag(try mouse(.leftMouseDragged, at: CGPoint(x: 252, y: 940)))
    #expect(drags.isEmpty)
    overlay.trackDrag(try mouse(.leftMouseDragged, at: CGPoint(x: 260, y: 940)))
    overlay.trackDrag(try mouse(.leftMouseDragged, at: CGPoint(x: 300, y: 900)))
    overlay.trackDrag(try mouse(.leftMouseUp, at: CGPoint(x: 300, y: 900)))
    #expect(drags == [
        TitleBarDrag(barID: 1, tabID: 2, location: CGPoint(x: 260, y: 60), phase: .began),
        TitleBarDrag(barID: 1, tabID: 2, location: CGPoint(x: 300, y: 100), phase: .changed),
        TitleBarDrag(barID: 1, tabID: 2, location: CGPoint(x: 300, y: 100), phase: .ended),
    ])
    #expect(!overlay.isTrackingDrag)
    // Events after the release are ignored.
    overlay.trackDrag(try mouse(.leftMouseDragged, at: CGPoint(x: 400, y: 900)))
    #expect(drags.count == 3)
}

@MainActor
@Test func clickWithoutMovementIsNoDrag() throws {
    let (overlay, _) = makeOverlay()
    defer { overlay.removeAll() }
    var drags: [TitleBarDrag] = []
    overlay.onDrag = { drags.append($0) }
    overlay.update([tabbedBar(1, frame1)])
    let view = try #require(overlay.view(for: 1))
    view.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 150, y: 10)))
    overlay.trackDrag(try mouse(.leftMouseDragged, at: CGPoint(x: 251, y: 941)))
    overlay.trackDrag(try mouse(.leftMouseUp, at: CGPoint(x: 251, y: 941)))
    #expect(drags.isEmpty)
    #expect(!overlay.isTrackingDrag)
    view.rightMouseDown(with: try mouse(.rightMouseDown, at: CGPoint(x: 150, y: 10)))
    #expect(!overlay.isTrackingDrag)
}

@MainActor
@Test func dragSurvivesTheBarBeingRemovedAndALostReleaseCancelsIt() throws {
    let (overlay, _) = makeOverlay()
    defer { overlay.removeAll() }
    var drags: [TitleBarDrag] = []
    overlay.onDrag = { drags.append($0) }
    // The application reacts to the click by rebuilding its layout without this bar.
    overlay.onClick = { _ in overlay.update([]) }
    overlay.update([tabbedBar(1, frame1)])
    let view = try #require(overlay.view(for: 1))
    view.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 150, y: 10)))
    #expect(overlay.barIDs.isEmpty)
    overlay.trackDrag(try mouse(.leftMouseDragged, at: CGPoint(x: 280, y: 940)))
    #expect(drags.map(\.phase) == [.began])
    #expect(drags.first?.barID == 1 && drags.first?.tabID == 2)

    // A new button press without a release in between cancels the drag in progress.
    overlay.onClick = nil
    overlay.update([tabbedBar(2, frame1)])
    let other = try #require(overlay.view(for: 2))
    other.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 10, y: 10)))
    #expect(drags.map(\.phase) == [.began, .cancelled])
    #expect(overlay.isTrackingDrag)

    overlay.trackDrag(try mouse(.leftMouseDragged, at: CGPoint(x: 200, y: 940)))
    overlay.removeAll()
    #expect(drags.map(\.phase) == [.began, .cancelled, .began, .cancelled])
    #expect(drags.last?.barID == 2)
    #expect(!overlay.isTrackingDrag)
}

@MainActor
@Test func wheelEventsReportScrollSteps() throws {
    let (overlay, _) = makeOverlay()
    defer { overlay.removeAll() }
    var scrolls: [TitleBarScroll] = []
    overlay.onScroll = { scrolls.append($0) }
    overlay.update([tabbedBar(1, frame1)])
    let view = try #require(overlay.view(for: 1))
    let up = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
    let down = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -2, wheel2: 0, wheel3: 0))
    view.scrollWheel(with: try #require(NSEvent(cgEvent: up)))
    view.scrollWheel(with: try #require(NSEvent(cgEvent: down)))
    #expect(scrolls.map(\.direction) == [.up, .down])
    #expect(scrolls.allSatisfy { $0.barID == 1 })
}

@MainActor
@Test func precisePixelScrollingIsCoalescedIntoSteps() throws {
    let (overlay, _) = makeOverlay()
    defer { overlay.removeAll() }
    var scrolls: [TitleBarScroll] = []
    overlay.onScroll = { scrolls.append($0) }
    overlay.update([tabbedBar(1, frame1)])
    let view = try #require(overlay.view(for: 1))
    for _ in 0..<4 {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -10, wheel2: 0, wheel3: 0))
        view.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
    }
    #expect(scrolls.map(\.direction) == [.down])
}

// MARK: - Drawing

@MainActor
@Test func tabsDrawBorderBackgroundAndTextAndSkipDegenerateRects() {
    prepareAppKit()
    let tabs = [
        TitleBarTab(id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 20), title: "Hello", colors: normal),
        TitleBarTab(id: 2, frame: CGRect(x: 100, y: 0, width: 0, height: 20), title: "Zero", colors: focused),
        TitleBarTab(id: 3, frame: CGRect(x: 180, y: 0, width: -50, height: 20), title: "Negative", colors: focused),
        TitleBarTab(id: 4, frame: CGRect(x: 120, y: 0, width: CGFloat.nan, height: 20), title: "NaN", colors: focused),
        TitleBarTab(id: 5, frame: CGRect(x: 120, y: 0, width: CGFloat.infinity, height: 20), title: "Infinite", colors: focused),
        TitleBarTab(id: 6, frame: CGRect(x: 120, y: 0, width: 60, height: 0), title: "Flat", colors: focused),
        TitleBarTab(id: 7, frame: CGRect(x: 250, y: 0, width: 100, height: 20), title: "Clipped at the bar's edge", colors: focused),
        TitleBarTab(id: 8, frame: CGRect(x: 200, y: 0, width: 1.5, height: 20), title: "Thinner than its border and padding", colors: normal),
    ]
    let content = TitleBarView.Content(bar: CGRect(x: 0, y: 0, width: 300, height: 20), tabs: tabs.map { TitleBarView.Tab($0, offset: .zero) })
    let bitmap = TestBitmap(size: CGSize(width: 360, height: 24), scale: 2)
    TitleBarView.draw(content, font: NSFont.systemFont(ofSize: 11), style: TitleBarStyle(), scale: 2, in: bitmap.context)

    #expect(bitmap.matches(TestColors.blue, atPoint: CGPoint(x: 0.25, y: 10)))
    #expect(bitmap.matches(TestColors.blue, atPoint: CGPoint(x: 50, y: 0.25)))
    #expect(bitmap.matches(TestColors.blue, atPoint: CGPoint(x: 99.75, y: 10)))
    #expect(bitmap.matches(TestColors.black, atPoint: CGPoint(x: 98, y: 3)))
    // White text inside the first tab's text area.
    var textPixels = 0
    for x in stride(from: 5.25, to: 60, by: 0.5) {
        for y in stride(from: 4.25, to: 16, by: 0.5) where bitmap.pixel(atPoint: CGPoint(x: x, y: y)).red > 128 {
            textPixels += 1
        }
    }
    #expect(textPixels > 20)
    // Degenerate tabs drew nothing; the last tab is clipped to the bar.
    #expect(!bitmap.hasInk(in: CGRect(x: 100.5, y: 0, width: 99, height: 20)))
    #expect(bitmap.matches(TestColors.green, atPoint: CGPoint(x: 250.25, y: 10)))
    #expect(!bitmap.hasInk(in: CGRect(x: 300, y: 0, width: 60, height: 24)))
    #expect(!bitmap.hasInk(in: CGRect(x: 0, y: 20, width: 360, height: 4)))
    // A tab thinner than its border is just border.
    #expect(bitmap.matches(TestColors.blue, atPoint: CGPoint(x: 200.75, y: 10)))
}

@MainActor
@Test func longTitlesStayInsideTheirTab() {
    prepareAppKit()
    let tab = TitleBarTab(id: 1, frame: CGRect(x: 0, y: 0, width: 60, height: 20), title: String(repeating: "Wide title ", count: 20), marks: ["mark"], colors: normal)
    let content = TitleBarView.Content(bar: CGRect(x: 0, y: 0, width: 200, height: 20), tabs: [TitleBarView.Tab(tab, offset: .zero)])
    let bitmap = TestBitmap(size: CGSize(width: 200, height: 20), scale: 2)
    TitleBarView.draw(content, font: NSFont.systemFont(ofSize: 11), style: TitleBarStyle(), scale: 2, in: bitmap.context)
    #expect(!bitmap.hasInk(in: CGRect(x: 60, y: 0, width: 140, height: 20)))
}

@MainActor
@Test func barsWithDegenerateContentDrawWithoutCrashing() {
    prepareAppKit()
    let bitmap = TestBitmap(size: CGSize(width: 50, height: 50), scale: 1)
    let tab = TitleBarView.Tab(TitleBarTab(id: 1, frame: CGRect(x: 0, y: 0, width: 50, height: 50), title: "x\n\ty", colors: normal), offset: .zero)
    for bar in [CGRect.zero, CGRect(x: 0, y: 0, width: -10, height: 10), CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10), CGRect(x: 0, y: 0, width: 50, height: 50)] {
        TitleBarView.draw(TitleBarView.Content(bar: bar, tabs: [tab]), font: NSFont.systemFont(ofSize: 11), style: TitleBarStyle(font: .system, borderWidth: .nan, horizontalPadding: -.infinity), scale: .nan, in: bitmap.context)
    }
    TitleBarView.draw(TitleBarView.Content(bar: CGRect(x: 0, y: 0, width: 50, height: 50), tabs: [tab]), font: NSFont.systemFont(ofSize: 11), style: TitleBarStyle(borderWidth: 1e9, horizontalPadding: 1e9), scale: 2, in: bitmap.context)
    #expect(bitmap.hasInk(in: CGRect(x: 0, y: 0, width: 50, height: 50)))
}

@MainActor
@Test func tabsAreExposedToAccessibility() throws {
    let (overlay, _) = makeOverlay()
    defer { overlay.removeAll() }
    var bar = tabbedBar(1, frame1, states: [.focused, [], .urgent])
    bar.tabs[1].marks = ["m", "_hidden"]
    overlay.update([bar])
    let view = try #require(overlay.view(for: 1))
    #expect(view.accessibilityRole() == .tabGroup)
    let children = try #require(view.accessibilityChildren() as? [NSAccessibilityElement])
    #expect(children.count == 3)
    #expect(children.map { $0.accessibilityLabel() } == ["One", "Two [m]", "Three"])
    #expect(children[0].accessibilityValue() as? Int == 1)
    #expect(children[1].accessibilityValue() as? Int == 0)
    #expect(children[2].accessibilityHelp() == "Urgent")
}
