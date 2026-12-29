import AppKit
import Testing
@testable import RingOverlay

private let colors = EdgeColors(top: TestColors.blue, right: TestColors.red, bottom: TestColors.blue, left: TestColors.blue)

private func ring(
    _ window: CGWindowID,
    _ frame: CGRect,
    widths: EdgeWidths = EdgeWidths(all: 3),
    colors: EdgeColors = colors,
    radius: CGFloat = 8,
    stacking: StackingOrder = .below
) -> BorderSpec {
    BorderSpec(windowNumber: window, frame: frame, widths: widths, colors: colors, cornerRadius: radius, stacking: stacking)
}

private let frameA = CGRect(x: 100, y: 100, width: 400, height: 300)
private let frameB = CGRect(x: 600, y: 100, width: 300, height: 300)
private let frameC = CGRect(x: 100, y: 500, width: 800, height: 200)

@MainActor
private func makeOverlay(levels: [CGWindowID: Int] = [1: 0, 2: 0, 3: 0, 4: 0]) -> (BorderOverlay, FakeWindowServer) {
    prepareAppKit()
    let server = FakeWindowServer(levels: levels)
    return (BorderOverlay(server: server), server)
}

@MainActor
@Test func diffingCountsCreatedRedrawnMovedAndRemovedRings() {
    let (overlay, server) = makeOverlay()
    defer { overlay.removeAll() }
    var expected = BorderOverlay.Statistics()

    overlay.update([ring(1, frameA), ring(2, frameB), ring(3, frameC)])
    expected.created = 3
    expected.ordered = 3
    expected.cornersDrawn = 12
    #expect(overlay.statistics == expected)
    #expect(overlay.panelsAllocated == 3)
    #expect(overlay.windowNumbers == [1, 2, 3])

    // The same set again changes nothing and, without restacking, orders nothing.
    overlay.update([ring(1, frameA), ring(2, frameB), ring(3, frameC)], restack: false)
    #expect(overlay.statistics == expected)

    // Restacking re-asserts every ring's order and nothing else.
    overlay.update([ring(1, frameA), ring(2, frameB), ring(3, frameC)])
    expected.ordered += 3
    #expect(overlay.statistics == expected)

    // A target that only moved moves its ring.
    overlay.update([ring(1, frameA.offsetBy(dx: 20, dy: -30)), ring(2, frameB), ring(3, frameC)], restack: false)
    expected.moved += 1
    #expect(overlay.statistics == expected)

    // A resized target redraws its ring but keeps the corner drawings.
    overlay.update([ring(1, frameA.offsetBy(dx: 20, dy: -30)), ring(2, frameB.insetBy(dx: 10, dy: 10)), ring(3, frameC)], restack: false)
    expected.redrawn += 1
    #expect(overlay.statistics == expected)

    // A new colour on one edge redraws the ring and the two corners on that edge.
    var recoloured = colors
    recoloured.right = TestColors.green
    overlay.update([ring(1, frameA.offsetBy(dx: 20, dy: -30)), ring(2, frameB.insetBy(dx: 10, dy: 10)), ring(3, frameC, colors: recoloured)], restack: false)
    expected.redrawn += 1
    expected.cornersDrawn += 2
    #expect(overlay.statistics == expected)

    // New widths redraw every corner; a new radius as well.
    overlay.update([ring(1, frameA.offsetBy(dx: 20, dy: -30), widths: EdgeWidths(all: 5)), ring(2, frameB.insetBy(dx: 10, dy: 10), radius: 12), ring(3, frameC, colors: recoloured)], restack: false)
    expected.redrawn += 2
    expected.cornersDrawn += 8
    #expect(overlay.statistics == expected)

    // A target missing from the set loses its ring.
    overlay.update([ring(1, frameA.offsetBy(dx: 20, dy: -30), widths: EdgeWidths(all: 5)), ring(3, frameC, colors: recoloured)], restack: false)
    expected.removed += 1
    #expect(overlay.statistics == expected)
    #expect(overlay.windowNumbers == [1, 3])

    // A new target reuses the panel that was given up.
    overlay.update([ring(1, frameA.offsetBy(dx: 20, dy: -30), widths: EdgeWidths(all: 5)), ring(3, frameC, colors: recoloured), ring(4, frameB)], restack: false)
    expected.created += 1
    expected.ordered += 1
    expected.cornersDrawn += 4
    #expect(overlay.statistics == expected)
    #expect(overlay.panelsAllocated == 3)
    #expect(server.orders.count == expected.ordered)
}

@MainActor
@Test func panelFramesAreTheTargetGrownByTheWidthsInAppKitCoordinates() throws {
    let (overlay, _) = makeOverlay()
    defer { overlay.removeAll() }
    overlay.update([
        ring(1, CGRect(x: 100, y: 200, width: 300, height: 150)),
        ring(2, CGRect(x: 600, y: 200, width: 300, height: 150), widths: EdgeWidths(top: 0, right: 4, bottom: 0, left: 1)),
    ])
    // The fake primary screen is 1000 points high.
    #expect(try #require(overlay.panel(for: 1)).frame == CGRect(x: 97, y: 647, width: 306, height: 156))
    #expect(try #require(overlay.panel(for: 2)).frame == CGRect(x: 599, y: 650, width: 305, height: 150))
    let view = try #require(overlay.ringView(for: 2))
    #expect(view.stripFrames[RingEdge.top.rawValue].height == 0)
    #expect(view.stripFrames[RingEdge.right.rawValue] == CGRect(x: 301, y: 8, width: 4, height: 134))
}

@MainActor
@Test func ringsAreOrderedAgainstTheirTargetsAtTheTargetsLevel() throws {
    let (overlay, server) = makeOverlay(levels: [1: 0, 2: 3])
    defer { overlay.removeAll() }
    overlay.update([ring(1, frameA, stacking: .below), ring(2, frameB, stacking: .above)])
    let below = try #require(overlay.panel(for: 1))
    let above = try #require(overlay.panel(for: 2))
    #expect(server.orders.contains(FakeWindowServer.Order(panel: ObjectIdentifier(below), mode: .below, target: 1)))
    #expect(server.orders.contains(FakeWindowServer.Order(panel: ObjectIdentifier(above), mode: .above, target: 2)))
    #expect(below.level == .normal)
    #expect(above.level.rawValue == 3)
    #expect(overlay.isShown(1) && overlay.isShown(2))

    // A target that changed level takes its ring along on the next restack.
    server.levels[1] = 8
    overlay.restack(1)
    #expect(below.level.rawValue == 8)
    #expect(server.orders.last == FakeWindowServer.Order(panel: ObjectIdentifier(below), mode: .below, target: 1))
}

@MainActor
@Test func changingStackingReordersEvenWithoutRestack() throws {
    let (overlay, server) = makeOverlay()
    defer { overlay.removeAll() }
    overlay.update([ring(1, frameA, stacking: .below)])
    server.clearOrders()
    overlay.update([ring(1, frameA, stacking: .above)], restack: false)
    let panel = try #require(overlay.panel(for: 1))
    #expect(server.orders == [FakeWindowServer.Order(panel: ObjectIdentifier(panel), mode: .above, target: 1)])
    #expect(overlay.statistics.redrawn == 0 && overlay.statistics.moved == 0)
}

@MainActor
@Test func ringOfUnknownTargetStaysHiddenUntilTheTargetExists() {
    let (overlay, server) = makeOverlay(levels: [:])
    defer { overlay.removeAll() }
    overlay.update([ring(1, frameA)])
    #expect(!overlay.isShown(1))
    #expect(server.orders.isEmpty)
    #expect(overlay.windowNumbers == [1])
    server.levels[1] = 0
    overlay.update([ring(1, frameA)], restack: false)
    #expect(overlay.isShown(1))
    #expect(server.orders.count == 1)
}

@MainActor
@Test func restackOrdersOnlyTheNamedRing() {
    let (overlay, server) = makeOverlay()
    defer { overlay.removeAll() }
    overlay.update([ring(1, frameA), ring(2, frameB)])
    server.clearOrders()
    overlay.restack(2)
    #expect(server.orders.map(\.target) == [2])
    overlay.restack(99)
    #expect(server.orders.count == 1)
}

@MainActor
@Test func fastPathMovesWithoutRedrawingOrReordering() throws {
    let (overlay, server) = makeOverlay()
    defer { overlay.removeAll() }
    overlay.update([ring(1, frameA)])
    overlay.resetStatistics()
    server.clearOrders()
    let panel = try #require(overlay.panel(for: 1))

    for step in 1...50 {
        overlay.move(1, to: frameA.offsetBy(dx: CGFloat(step), dy: CGFloat(-step)))
    }
    #expect(overlay.statistics.moved == 50)
    #expect(overlay.statistics.redrawn == 0)
    #expect(overlay.statistics.cornersDrawn == 0)
    #expect(server.orders.isEmpty)
    #expect(server.levelQueries == 1)
    // Top-left (147, 47), 306 points high, flipped against the 1000-point primary screen.
    #expect(panel.frame.origin == CGPoint(x: 147, y: 647))
    #expect(overlay.spec(for: 1)?.frame == frameA.offsetBy(dx: 50, dy: -50))

    // A half-point move on a Retina display shifts the ring within its panel: a redraw that
    // keeps the corners.
    overlay.move(1, to: frameA.offsetBy(dx: 50.5, dy: -50))
    #expect(overlay.statistics.redrawn == 1)
    #expect(overlay.statistics.cornersDrawn == 0)
    #expect(server.orders.isEmpty)

    // Moving to where it already is does nothing; unknown windows are ignored.
    overlay.move(1, to: frameA.offsetBy(dx: 50.5, dy: -50))
    overlay.move(42, to: frameA)
    #expect(overlay.statistics.moved == 50 && overlay.statistics.redrawn == 1)

    // A frame with nothing left to show takes the ring down, as an update would.
    overlay.move(1, to: CGRect(x: 0, y: 0, width: 0, height: 10))
    #expect(overlay.windowNumbers.isEmpty)
    #expect(overlay.statistics.removed == 1)
}

@MainActor
@Test func fastPathAcrossDisplaysRedrawsForTheNewScale() throws {
    prepareAppKit()
    let server = FakeWindowServer(
        displays: DisplayLayout(primaryHeight: 1000, screens: [
            DisplayLayout.Screen(frame: CGRect(x: 0, y: 0, width: 1600, height: 1000), scale: 2),
            DisplayLayout.Screen(frame: CGRect(x: 1600, y: 0, width: 1920, height: 1080), scale: 1),
        ]),
        levels: [1: 0]
    )
    let overlay = BorderOverlay(server: server)
    defer { overlay.removeAll() }
    overlay.update([ring(1, frameA, widths: EdgeWidths(all: 1.5))])
    #expect(overlay.geometry(for: 1)?.layout.widths == EdgeWidths(all: 1.5))
    overlay.resetStatistics()
    overlay.move(1, to: frameA.offsetBy(dx: 1700, dy: 0))
    #expect(overlay.geometry(for: 1)?.layout.scale == 1)
    #expect(overlay.geometry(for: 1)?.layout.widths == EdgeWidths(all: 2))
    #expect(overlay.statistics.redrawn == 1)
    #expect(overlay.statistics.cornersDrawn == 4)
}

@MainActor
@Test func hiddenOverlayKeepsRingsCurrentWithoutShowingThem() {
    let (overlay, server) = makeOverlay()
    defer { overlay.removeAll() }
    overlay.update([ring(1, frameA), ring(2, frameB)])
    overlay.hideAll()
    #expect(overlay.isHidden)
    #expect(!overlay.isShown(1) && !overlay.isShown(2))
    server.clearOrders()

    overlay.update([ring(1, frameA.offsetBy(dx: 5, dy: 5)), ring(2, frameB), ring(3, frameC)])
    overlay.restack(1)
    #expect(server.orders.isEmpty)
    #expect(!overlay.isShown(3))
    #expect(overlay.statistics.moved == 1)

    overlay.showAll()
    #expect(!overlay.isHidden)
    #expect(Set(server.orders.map(\.target)) == [1, 2, 3])
    #expect(overlay.isShown(1) && overlay.isShown(2) && overlay.isShown(3))
}

@MainActor
@Test func removeAllTakesEverythingDownAndClosesThePanels() {
    let (overlay, _) = makeOverlay()
    overlay.update([ring(1, frameA), ring(2, frameB)])
    overlay.removeAll()
    #expect(overlay.windowNumbers.isEmpty)
    #expect(overlay.statistics.removed == 2)
    // The spare panels were closed, so a new ring needs a new panel.
    overlay.update([ring(3, frameC)])
    #expect(overlay.panelsAllocated == 3)
    overlay.removeAll()
}

@MainActor
@Test func duplicateAndEmptySpecsFollowTheDocumentedRules() {
    let (overlay, _) = makeOverlay()
    defer { overlay.removeAll() }
    overlay.update([ring(1, frameA), ring(1, frameB)])
    #expect(overlay.spec(for: 1)?.frame == frameB)
    #expect(overlay.statistics.created == 1)

    // A ring without width has nothing to show and counts as absent.
    overlay.update([ring(1, frameB, widths: .zero), ring(2, .zero)])
    #expect(overlay.windowNumbers.isEmpty)
    #expect(overlay.statistics.removed == 1)
}

@MainActor
@Test func displayChangesReplaceAndRedrawRings() throws {
    let (overlay, server) = makeOverlay()
    defer { overlay.removeAll() }
    overlay.update([ring(1, frameA), ring(2, frameB, widths: EdgeWidths(all: 1.5))])
    overlay.resetStatistics()
    let panel = try #require(overlay.panel(for: 1))
    #expect(panel.frame.minY == 597)

    // A taller primary screen moves every panel in AppKit coordinates.
    server.changeDisplays(DisplayLayout(primaryHeight: 1200, screens: [DisplayLayout.Screen(frame: CGRect(x: 0, y: 0, width: 1600, height: 1200), scale: 2)]))
    #expect(panel.frame.minY == 797)
    #expect(overlay.statistics.moved == 2)
    #expect(overlay.statistics.redrawn == 0)

    // A display that drops to 1x rounds 1.5-point widths to 2 and redraws that ring.
    server.changeDisplays(DisplayLayout(primaryHeight: 1200, screens: [DisplayLayout.Screen(frame: CGRect(x: 0, y: 0, width: 1600, height: 1200), scale: 1)]))
    #expect(overlay.statistics.redrawn == 2)
    #expect(overlay.geometry(for: 2)?.layout.widths == EdgeWidths(all: 2))
}


@MainActor
@Test func reusedHiddenAndSyncedPanelsReapplyWindowServerOriginAndNotify() throws {
    let (overlay, server) = makeOverlay()
    defer { overlay.removeAll() }
    var notifications = 0
    overlay.onPanelsChanged = { notifications += 1 }

    overlay.update([ring(1, frameA)])
    let panel1 = try #require(overlay.panel(for: 1))
    let origin1 = try #require(overlay.geometry(for: 1)).panelFrame.origin
    #expect(server.placements.last == FakeWindowServer.Placement(panel: ObjectIdentifier(panel1), origin: origin1))
    #expect(notifications == 1)

    server.clearOrders()
    overlay.syncOrigins(for: [1])
    #expect(server.placements == [FakeWindowServer.Placement(panel: ObjectIdentifier(panel1), origin: origin1)])

    server.clearOrders()
    overlay.hideAll()
    overlay.showAll()
    #expect(server.placements.last == FakeWindowServer.Placement(panel: ObjectIdentifier(panel1), origin: origin1))
    #expect(notifications == 3)

    server.clearOrders()
    overlay.update([])
    overlay.update([ring(2, frameA)])
    let panel2 = try #require(overlay.panel(for: 2))
    #expect(panel2 === panel1)
    #expect(server.placements.last == FakeWindowServer.Placement(panel: ObjectIdentifier(panel2), origin: origin1))

    let beforeMove = notifications
    overlay.move(2, to: frameB)
    server.clearOrders()
    overlay.restack(2)
    #expect(server.placements.isEmpty)
    server.changeDisplays(server.displays)
    #expect(notifications == beforeMove + 3)
    overlay.move(2, to: .zero)
    #expect(notifications == beforeMove + 4)
}
