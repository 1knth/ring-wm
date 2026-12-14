import AppKit
import Testing
@testable import RingOverlay

private func render(_ piece: CornerPiece, scale: CGFloat = 4) -> TestBitmap {
    let bitmap = TestBitmap(size: piece.size, scale: scale)
    piece.draw(in: bitmap.context)
    return bitmap
}

private func piece(
    _ corner: RingCorner,
    size: CGSize,
    horizontal: CGFloat,
    vertical: CGFloat,
    horizontalColor: OverlayColor = TestColors.red,
    verticalColor: OverlayColor = TestColors.red,
    radius: CGFloat = 0
) -> CornerPiece {
    CornerPiece(
        corner: corner,
        size: size,
        horizontalWidth: horizontal,
        verticalWidth: vertical,
        horizontalColor: horizontalColor,
        verticalColor: verticalColor,
        radius: radius
    )
}

@Test func roundedCornerFillsOnlyTheBandBetweenTheOutlines() {
    // Width 4 around a radius of 10: both outlines are centred on (14, 14), the outer one with
    // radius 14 and the target's own with radius 10.
    let bitmap = render(piece(.topLeft, size: CGSize(width: 14, height: 14), horizontal: 4, vertical: 4, radius: 10))
    let diagonal = { (distance: CGFloat) in CGPoint(x: 14 - distance / 2.squareRoot(), y: 14 - distance / 2.squareRoot()) }
    #expect(bitmap.matches(TestColors.red, atPoint: diagonal(12)))
    #expect(bitmap.isTransparent(atPoint: diagonal(8)))
    #expect(bitmap.isTransparent(atPoint: diagonal(15.5)))
    #expect(bitmap.isTransparent(atPoint: CGPoint(x: 0.3, y: 0.3)))
    // The straight ends of both edges are fully covered up to the tile boundary.
    #expect(bitmap.matches(TestColors.red, atPoint: CGPoint(x: 13.9, y: 1)))
    #expect(bitmap.matches(TestColors.red, atPoint: CGPoint(x: 13.9, y: 3.6)))
    #expect(bitmap.isTransparent(atPoint: CGPoint(x: 13.9, y: 4.6)))
    #expect(bitmap.matches(TestColors.red, atPoint: CGPoint(x: 1, y: 13.9)))
    #expect(bitmap.isTransparent(atPoint: CGPoint(x: 4.6, y: 13.9)))
}

@Test func squareCornerSplitsColoursAlongTheDiagonal() {
    let bitmap = render(piece(.topLeft, size: CGSize(width: 4, height: 4), horizontal: 4, vertical: 4, horizontalColor: TestColors.blue, verticalColor: TestColors.red))
    #expect(bitmap.matches(TestColors.blue, atPoint: CGPoint(x: 3, y: 0.5)))
    #expect(bitmap.matches(TestColors.red, atPoint: CGPoint(x: 0.5, y: 3)))
    // The whole tile is border; no pixel along the dividing line is left translucent, and each
    // is one colour or the other, never a mix.
    for y in stride(from: 0.125, to: 4, by: 0.25) {
        for x in stride(from: 0.125, to: 4, by: 0.25) {
            let point = CGPoint(x: x, y: y)
            #expect(bitmap.matches(TestColors.blue, atPoint: point, tolerance: 0) || bitmap.matches(TestColors.red, atPoint: point, tolerance: 0))
        }
    }
}

@Test func differentlyColouredEdgesDoNotBleedIntoEachOthersOutline() {
    // Along the antialiased outer curve, a top-coloured pixel must not carry any of the left
    // colour: its red channel stays zero wherever the pixel lies on the top side of the line.
    let bitmap = render(piece(.topLeft, size: CGSize(width: 14, height: 14), horizontal: 4, vertical: 4, horizontalColor: TestColors.blue, verticalColor: TestColors.red, radius: 10))
    for y in stride(from: 0.125, to: 14, by: 0.25) {
        for x in stride(from: 0.125, to: 14, by: 0.25) where x > y + 0.5 {
            #expect(bitmap.pixel(atPoint: CGPoint(x: x, y: y)).red == 0)
        }
    }
}

@Test func unequalWidthsSplitTheCornerFromOuterToInnerPoint() {
    // Top 2, left 6: the dividing line runs from (0, 0) to (6, 2).
    let bitmap = render(piece(.topLeft, size: CGSize(width: 6, height: 2), horizontal: 2, vertical: 6, horizontalColor: TestColors.blue, verticalColor: TestColors.red))
    #expect(bitmap.matches(TestColors.blue, atPoint: CGPoint(x: 5, y: 0.5)))
    #expect(bitmap.matches(TestColors.red, atPoint: CGPoint(x: 1, y: 1.5)))
}

@Test func everyCornerIsMirroredOntoItsOwnEdges() {
    let size = CGSize(width: 4, height: 4)
    func corner(_ corner: RingCorner) -> TestBitmap {
        render(piece(corner, size: size, horizontal: 4, vertical: 4, horizontalColor: TestColors.blue, verticalColor: TestColors.red))
    }
    let topRight = corner(.topRight)
    #expect(topRight.matches(TestColors.blue, atPoint: CGPoint(x: 1, y: 0.5)))
    #expect(topRight.matches(TestColors.red, atPoint: CGPoint(x: 3.5, y: 3)))
    let bottomRight = corner(.bottomRight)
    #expect(bottomRight.matches(TestColors.blue, atPoint: CGPoint(x: 1, y: 3.5)))
    #expect(bottomRight.matches(TestColors.red, atPoint: CGPoint(x: 3.5, y: 1)))
    let bottomLeft = corner(.bottomLeft)
    #expect(bottomLeft.matches(TestColors.blue, atPoint: CGPoint(x: 3, y: 3.5)))
    #expect(bottomLeft.matches(TestColors.red, atPoint: CGPoint(x: 0.5, y: 1)))
}

@Test func roundedCornerWithZeroWidthEdgeTapersToNothing() {
    // Top 3, left 0, radius 8: the ring thins from 3 points at the top to nothing at the left.
    let bitmap = render(piece(.topLeft, size: CGSize(width: 8, height: 11), horizontal: 3, vertical: 0, horizontalColor: TestColors.blue, verticalColor: TestColors.red, radius: 8))
    #expect(bitmap.matches(TestColors.blue, atPoint: CGPoint(x: 7.8, y: 1.5)))
    // Where the left edge would be, the ring has thinned to a few thousandths of a point.
    #expect(bitmap.pixel(atPoint: CGPoint(x: 0.1, y: 10.9)).alpha < 8)
    #expect(bitmap.hasInk(in: CGRect(x: 0, y: 0, width: 8, height: 11)))
    // The zero-width edge's colour appears nowhere.
    for y in stride(from: 0.25, to: 11, by: 0.5) {
        for x in stride(from: 0.25, to: 8, by: 0.5) {
            let pixel = bitmap.pixel(atPoint: CGPoint(x: x, y: y))
            #expect(pixel.red == 0)
        }
    }
}

@Test func degenerateAndExtremePiecesDrawWithoutCrashing() {
    let pieces = [
        piece(.topLeft, size: .zero, horizontal: 3, vertical: 3),
        piece(.topRight, size: CGSize(width: 10, height: 10), horizontal: 0, vertical: 0, radius: 5),
        piece(.bottomRight, size: CGSize(width: 10, height: 10), horizontal: 3, vertical: 3, radius: 1e9),
        piece(.bottomLeft, size: CGSize(width: 0.25, height: 4096), horizontal: 0.25, vertical: 4096, radius: 0.1),
        piece(.topLeft, size: CGSize(width: 10, height: 10), horizontal: 3, vertical: 3, radius: .greatestFiniteMagnitude),
    ]
    for piece in pieces {
        let bitmap = TestBitmap(size: CGSize(width: 16, height: 16), scale: 1)
        piece.draw(in: bitmap.context)
    }
    #expect(!pieces[0].isVisible)
    #expect(!pieces[1].isVisible)
    #expect(pieces[2].isVisible)
}

/// Renders a ring panel's view tree the way it is composited: every visible corner tile through
/// its own `draw(_:)` and every visible strip in the colour its `updateLayer()` gives its layer,
/// each at the frame the ring view laid it out at.
@MainActor
private func renderRing(_ spec: BorderSpec, scale: CGFloat = 2) throws -> (TestBitmap, RingGeometry) {
    prepareAppKit()
    let server = FakeWindowServer(levels: [spec.windowNumber: 0])
    let overlay = BorderOverlay(server: server)
    overlay.update([spec])
    let geometry = try #require(overlay.geometry(for: spec.windowNumber))
    let view = try #require(overlay.ringView(for: spec.windowNumber))
    let bitmap = TestBitmap(size: geometry.layout.panelSize, scale: scale)
    let previous = NSGraphicsContext.current
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap.context, flipped: true)
    defer { NSGraphicsContext.current = previous }
    for subview in view.subviews where !subview.isHidden {
        bitmap.context.saveGState()
        bitmap.context.translateBy(x: subview.frame.minX, y: subview.frame.minY)
        if let strip = subview as? StripView {
            strip.updateLayer()
            let color = try #require(strip.layer?.backgroundColor)
            bitmap.context.setFillColor(color)
            bitmap.context.fill(strip.bounds)
        } else {
            subview.draw(subview.bounds)
        }
        bitmap.context.restoreGState()
    }
    overlay.removeAll()
    return (bitmap, geometry)
}

@MainActor
@Test func ringViewDrawsEdgesAndLeavesTheInteriorClear() throws {
    let spec = BorderSpec(
        windowNumber: 7,
        frame: CGRect(x: 100, y: 100, width: 200, height: 120),
        widths: EdgeWidths(all: 3),
        colors: EdgeColors(top: TestColors.blue, right: TestColors.red, bottom: TestColors.blue, left: TestColors.blue),
        cornerRadius: 10
    )
    let (bitmap, geometry) = try renderRing(spec)
    let outer = geometry.layout.outer
    #expect(bitmap.matches(TestColors.blue, atPoint: CGPoint(x: outer.midX, y: outer.minY + 1.5)))
    #expect(bitmap.matches(TestColors.blue, atPoint: CGPoint(x: outer.midX, y: outer.maxY - 1.5)))
    #expect(bitmap.matches(TestColors.blue, atPoint: CGPoint(x: outer.minX + 1.5, y: outer.midY)))
    #expect(bitmap.matches(TestColors.red, atPoint: CGPoint(x: outer.maxX - 1.5, y: outer.midY)))
    #expect(!bitmap.hasInk(in: geometry.layout.inner.insetBy(dx: 10, dy: 10)))
    #expect(bitmap.isTransparent(atPoint: CGPoint(x: outer.midX, y: outer.minY + 4)))
    // Corners are drawn: the band at 45 degrees in the top-left corner is coloured.
    let center = CGPoint(x: outer.minX + 13, y: outer.minY + 13)
    let onBand = CGPoint(x: center.x - 11.5 / 2.squareRoot(), y: center.y - 11.5 / 2.squareRoot())
    #expect(bitmap.matches(TestColors.blue, atPoint: onBand))
    #expect(bitmap.isTransparent(atPoint: CGPoint(x: outer.minX + 0.5, y: outer.minY + 0.5)))
}

@MainActor
@Test func extremeSpecsDrawWithoutCrashing() throws {
    prepareAppKit()
    let server = FakeWindowServer(levels: [1: 0, 2: 0, 3: 0, 4: 0, 5: 0, 6: 0])
    let overlay = BorderOverlay(server: server)
    let colors = EdgeColors(all: TestColors.red)
    overlay.update([
        BorderSpec(windowNumber: 1, frame: CGRect(x: 0, y: 0, width: 300, height: 200), widths: EdgeWidths(all: 3), colors: colors, cornerRadius: 1e12),
        BorderSpec(windowNumber: 2, frame: CGRect(x: 0, y: 0, width: 300, height: 200), widths: EdgeWidths(all: 3), colors: colors, cornerRadius: -.infinity),
        BorderSpec(windowNumber: 3, frame: CGRect(x: 0, y: 0, width: 0.01, height: 0.01), widths: EdgeWidths(all: 500), colors: colors, cornerRadius: .nan),
        BorderSpec(windowNumber: 4, frame: CGRect(x: 0, y: 0, width: 300, height: 200), widths: EdgeWidths(top: 1e9, right: 0, bottom: .infinity, left: -1), colors: colors),
        BorderSpec(windowNumber: 5, frame: CGRect(x: 10, y: 10, width: -50, height: 20), widths: EdgeWidths(all: 3), colors: colors),
        BorderSpec(windowNumber: 6, frame: CGRect(x: 10, y: 10, width: 0, height: 0), widths: EdgeWidths(all: 3), colors: colors),
    ])
    #expect(overlay.windowNumbers == [1, 2, 3, 4])
    for window in overlay.windowNumbers {
        let panel = try #require(overlay.panel(for: window))
        panel.contentView?.displayIfNeeded()
        for case let tile as CornerTileView in panel.contentView?.subviews ?? [] {
            if let piece = tile.piece {
                let bitmap = TestBitmap(size: CGSize(width: min(piece.size.width, 64), height: min(piece.size.height, 64)), scale: 1)
                piece.draw(in: bitmap.context)
            }
        }
    }
    #expect(overlay.geometry(for: 4)?.layout.widths == EdgeWidths(top: PixelGrid.maximumLength, right: 0, bottom: 0, left: 0))
    overlay.removeAll()
}
