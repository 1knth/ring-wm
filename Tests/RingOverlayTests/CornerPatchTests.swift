import AppKit
import Testing
@testable import RingOverlay

private let frame = CGRect(x: 100, y: 200, width: 300, height: 150)

private func layout(
    _ widths: EdgeWidths,
    radius: CGFloat = 12,
    rounded: CGFloat = 20,
    frame: CGRect = frame
) throws -> RingLayout {
    try #require(RingGeometry(frame: frame, widths: widths, cornerRadius: radius, roundedRadius: rounded, scale: 2)).layout
}

private func isInsideWindow(_ patch: CornerPatch, _ direction: CGVector, distance: CGFloat) -> Bool {
    let x = patch.roundedRadius - distance * direction.dx
    let y = patch.roundedRadius - distance * direction.dy
    guard x > 0, y > 0 else { return false }
    let radius = patch.windowRadius
    return x >= radius || y >= radius || hypot(radius - x, radius - y) <= radius
}

@Test(arguments: [16, 20, 26, 40], [0, 2, 6])
func patchesCoverTheOldCornerWithPixelsFromOutsideTheWindow(rounded: Int, width: Int) throws {
    for radius in [0, 6, 10, 12] {
        let layout = try layout(EdgeWidths(all: CGFloat(width)), radius: CGFloat(radius), rounded: CGFloat(rounded))
        let patch = try #require(layout.patch(.topLeft))
        for slice in patch.slices {
            #expect(!isInsideWindow(patch, slice.direction, distance: slice.mirrorLine))
            guard slice.start < slice.mirrorLine else { continue }
            #expect(!isInsideWindow(patch, slice.direction, distance: slice.source))
            #expect(slice.source * slice.direction.dx <= patch.roundedRadius + patch.margin)
            #expect(slice.source * slice.direction.dy <= patch.roundedRadius + patch.margin)
        }
    }
}

@Test func meshStaysInsideItsLayerAtEveryCorner() throws {
    let layout = try layout(EdgeWidths(all: 2))
    for corner in RingCorner.allCases {
        let mesh = try #require(layout.patch(corner)).mesh
        for point in mesh.vertices.flatMap({ [$0.from, $0.to] }) {
            #expect((-0.001...1.001).contains(point.x) && (-0.001...1.001).contains(point.y))
        }
    }
}

@Test func aWideBorderNeedsNoMirroredBackground() throws {
    let patch = try #require(try layout(EdgeWidths(all: 12)).patch(.topLeft))
    #expect(patch.slices.allSatisfy { $0.start >= $0.mirrorLine })
}

@Test func cornersUnderATitleBarKeepTheWindowsOwnRadius() throws {
    let layout = try layout(EdgeWidths(top: 0, right: 2, bottom: 2, left: 2))
    #expect(layout.patch(.topLeft) == nil && layout.patch(.topRight) == nil)
    #expect(layout.patch(.bottomLeft) != nil && layout.patch(.bottomRight) != nil)
    #expect(layout.drawnRadius(at: .topLeft) == 12)
    #expect(layout.drawnRadius(at: .bottomLeft) == 20)
}

@Test func aWindowRounderThanAskedIsLeftAlone() throws {
    let layout = try layout(EdgeWidths(all: 2), radius: 26, rounded: 20)
    #expect(RingCorner.allCases.allSatisfy { layout.patch($0) == nil })
    #expect(layout.outer.origin == .zero)
    #expect(RingGeometry(frame: frame, widths: .zero, cornerRadius: 26, roundedRadius: 20, scale: 2) == nil)
}

@Test func patchesReachIntoThePanelsMargin() throws {
    let layout = try layout(.zero)
    let panel = CGRect(origin: .zero, size: layout.panelSize)
    #expect(layout.inner.size == frame.size)
    for corner in RingCorner.allCases {
        let patch = try #require(layout.patch(corner))
        #expect(panel.contains(layout.rect(of: patch)))
    }
}

@MainActor
@Test func thisMacCanRoundCorners() throws {
    prepareAppKit()
    #expect(BorderOverlay.canRoundCorners)
    let overlay = BorderOverlay(server: FakeWindowServer(levels: [1: 0]))
    defer { overlay.removeAll() }
    let spec = { (rounded: CGFloat) in
        BorderSpec(windowNumber: 1, frame: frame, widths: .zero, colors: EdgeColors(all: TestColors.blue),
                   cornerRadius: 12, roundedRadius: rounded, stacking: .above)
    }
    overlay.update([spec(20)])
    let view = try #require(overlay.ringView(for: 1))
    #expect(view.visiblePatches.map(\.corner) == RingCorner.allCases)
    overlay.update([spec(12)])
    #expect(overlay.windowNumbers.isEmpty)
}
