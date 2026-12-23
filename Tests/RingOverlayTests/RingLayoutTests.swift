import CoreGraphics
import Testing
@testable import RingOverlay

private func geometry(
    _ frame: CGRect,
    widths: EdgeWidths = EdgeWidths(all: 3),
    radius: CGFloat = 0,
    scale: CGFloat = 2
) throws -> RingGeometry {
    try #require(RingGeometry(frame: frame, widths: widths, cornerRadius: radius, scale: scale))
}

@Test func panelCoversTargetGrownByWidths() throws {
    let ring = try geometry(CGRect(x: 100, y: 200, width: 300, height: 150))
    #expect(ring.panelFrame == CGRect(x: 97, y: 197, width: 306, height: 156))
    #expect(ring.layout.panelSize == CGSize(width: 306, height: 156))
    #expect(ring.layout.outer == CGRect(x: 0, y: 0, width: 306, height: 156))
    #expect(ring.layout.inner == CGRect(x: 3, y: 3, width: 300, height: 150))
}

@Test func zeroWidthEdgesAddNothingOnTheirSide() throws {
    let ring = try geometry(
        CGRect(x: 100, y: 200, width: 300, height: 150),
        widths: EdgeWidths(top: 0, right: 5, bottom: 0, left: 2)
    )
    #expect(ring.panelFrame == CGRect(x: 98, y: 200, width: 307, height: 150))
    #expect(ring.layout.inner == CGRect(x: 2, y: 0, width: 300, height: 150))
    let partition = ring.layout.partition
    #expect(ring.layout.stripRect(.top, partition).height == 0)
    #expect(ring.layout.stripRect(.bottom, partition).height == 0)
    #expect(ring.layout.stripRect(.right, partition) == CGRect(x: 302, y: 0, width: 5, height: 150))
    #expect(ring.layout.stripRect(.left, partition) == CGRect(x: 0, y: 0, width: 2, height: 150))
}

@Test func singleEdgeRingIsDrawable() throws {
    let ring = try geometry(CGRect(x: 0, y: 0, width: 50, height: 40), widths: EdgeWidths(top: 0, right: 0, bottom: 4, left: 0))
    #expect(ring.panelFrame == CGRect(x: 0, y: 0, width: 50, height: 44))
}

@Test func nothingToDrawGivesNoGeometry() {
    let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
    #expect(RingGeometry(frame: frame, widths: .zero, cornerRadius: 0, scale: 2) == nil)
    #expect(RingGeometry(frame: frame, widths: EdgeWidths(all: -3), cornerRadius: 0, scale: 2) == nil)
    #expect(RingGeometry(frame: frame, widths: EdgeWidths(all: .nan), cornerRadius: 0, scale: 2) == nil)
    #expect(RingGeometry(frame: .zero, widths: EdgeWidths(all: 3), cornerRadius: 0, scale: 2) == nil)
    #expect(RingGeometry(frame: CGRect(x: 0, y: 0, width: -10, height: 10), widths: EdgeWidths(all: 3), cornerRadius: 0, scale: 2) == nil)
    #expect(RingGeometry(frame: CGRect(x: CGFloat.infinity, y: 0, width: 10, height: 10), widths: EdgeWidths(all: 3), cornerRadius: 0, scale: 2) == nil)
}

@Test func fractionalFramesSnapToThePixelGridOfTheirDisplay() throws {
    let atOne = try geometry(CGRect(x: 100.4, y: 200.6, width: 50.2, height: 30), widths: EdgeWidths(all: 1), scale: 1)
    #expect(atOne.layout.inner == CGRect(x: 1, y: 1, width: 51, height: 30))
    #expect(atOne.panelFrame == CGRect(x: 99, y: 200, width: 53, height: 32))

    // On a Retina display a half-point edge is a pixel boundary: the panel takes whole points
    // and the ring sits half a point inside it.
    let atTwo = try geometry(CGRect(x: 100.25, y: 200, width: 50, height: 30), widths: EdgeWidths(all: 1), scale: 2)
    #expect(atTwo.panelFrame == CGRect(x: 99, y: 199, width: 53, height: 32))
    #expect(atTwo.layout.outer == CGRect(x: 0.5, y: 0, width: 52, height: 32))
}

@Test func widthsRoundToWholePixels() throws {
    let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
    #expect(try geometry(frame, widths: EdgeWidths(all: 1.25), scale: 2).layout.widths == EdgeWidths(all: 1.5))
    #expect(try geometry(frame, widths: EdgeWidths(all: 1.25), scale: 1).layout.widths == EdgeWidths(all: 1))
    #expect(try geometry(frame, widths: EdgeWidths(all: 0.1), scale: 2).layout.widths == EdgeWidths(all: 0.5))
}

@Test func radiusIsClampedToHalfTheShorterSide() throws {
    let frame = CGRect(x: 0, y: 0, width: 300, height: 150)
    #expect(try geometry(frame, radius: 10).layout.radius == 10)
    #expect(try geometry(frame, radius: 1e9).layout.radius == 75)
    #expect(try geometry(frame, radius: .infinity).layout.radius == 75)
    #expect(try geometry(frame, radius: -.infinity).layout.radius == 0)
    #expect(try geometry(frame, radius: -4).layout.radius == 0)
    #expect(try geometry(frame, radius: .nan).layout.radius == 0)
}

@Test func tilesAndStripsMeetWithoutGapsOrOverlap() throws {
    let layout = try geometry(CGRect(x: 10, y: 10, width: 300, height: 150), radius: 10).layout
    let partition = layout.partition
    let tl = layout.tileRect(.topLeft, partition)
    let tr = layout.tileRect(.topRight, partition)
    let br = layout.tileRect(.bottomRight, partition)
    let bl = layout.tileRect(.bottomLeft, partition)
    #expect(tl == CGRect(x: 0, y: 0, width: 13, height: 13))
    #expect(br == CGRect(x: 293, y: 143, width: 13, height: 13))
    let top = layout.stripRect(.top, partition)
    let right = layout.stripRect(.right, partition)
    let bottom = layout.stripRect(.bottom, partition)
    let left = layout.stripRect(.left, partition)
    #expect(top == CGRect(x: 13, y: 0, width: 280, height: 3))
    #expect(tl.maxX == top.minX && top.maxX == tr.minX)
    #expect(tr.maxY == right.minY && right.maxY == br.minY)
    #expect(bl.maxX == bottom.minX && bottom.maxX == br.minX)
    #expect(tl.maxY == left.minY && left.maxY == bl.minY)
    #expect(right.maxX == layout.outer.maxX && bottom.maxY == layout.outer.maxY)
}

@Test func tilesOfTinyTargetsMeetInTheMiddle() throws {
    let layout = try geometry(CGRect(x: 0, y: 0, width: 5, height: 5), radius: 3, scale: 1).layout
    let partition = layout.partition
    #expect(layout.radius == 2.5)
    #expect(layout.tileRect(.topLeft, partition).maxX == layout.tileRect(.topRight, partition).minX)
    #expect(layout.tileRect(.topLeft, partition).maxY == layout.tileRect(.bottomLeft, partition).minY)
    #expect(layout.stripRect(.top, partition).width == 0)
    #expect(layout.stripRect(.left, partition).height == 0)
    let covered = RingCorner.allCases.map { layout.tileRect($0, partition) }.reduce(CGRect.null) { $0.union($1) }
    #expect(covered == layout.outer)
}

@Test func onePixelTargetStillGetsARing() throws {
    let layout = try geometry(CGRect(x: 0, y: 0, width: 0.1, height: 0.1), radius: 50, scale: 2).layout
    #expect(layout.inner.width == 0.5 && layout.inner.height == 0.5)
    #expect(layout.radius == 0.25)
}

@Test func resizingKeepsCornerPieces() throws {
    let colors = EdgeColors(top: TestColors.red, right: TestColors.green, bottom: TestColors.blue, left: TestColors.white)
    let small = try geometry(CGRect(x: 0, y: 0, width: 300, height: 150), radius: 10).layout
    let large = try geometry(CGRect(x: 40, y: 40, width: 900, height: 700), radius: 10).layout
    for corner in RingCorner.allCases {
        #expect(small.piece(corner, colors: colors, small.partition) == large.piece(corner, colors: colors, large.partition))
    }
}

@Test func cornerPiecesTakeTheColoursOfTheirTwoEdges() throws {
    let colors = EdgeColors(top: TestColors.red, right: TestColors.green, bottom: TestColors.blue, left: TestColors.white)
    let layout = try geometry(CGRect(x: 0, y: 0, width: 300, height: 150), widths: EdgeWidths(top: 1, right: 2, bottom: 3, left: 4)).layout
    let bottomRight = layout.piece(.bottomRight, colors: colors, layout.partition)
    #expect(bottomRight.horizontalColor == TestColors.blue && bottomRight.verticalColor == TestColors.green)
    #expect(bottomRight.horizontalWidth == 3 && bottomRight.verticalWidth == 2)
    let topLeft = layout.piece(.topLeft, colors: colors, layout.partition)
    #expect(topLeft.horizontalColor == TestColors.red && topLeft.verticalColor == TestColors.white)
    #expect(topLeft.size == CGSize(width: 4, height: 1))
}

@Test func movingByWholePointsKeepsTheLayout() throws {
    let here = try geometry(CGRect(x: 100, y: 200, width: 300, height: 150), radius: 8)
    let there = try geometry(CGRect(x: -350, y: 20, width: 300, height: 150), radius: 8)
    #expect(here.layout == there.layout)
    #expect(here.panelFrame.origin != there.panelFrame.origin)
}

@Test func movingByHalfAPointOnRetinaChangesTheLayout() throws {
    let here = try geometry(CGRect(x: 100, y: 200, width: 300, height: 150), scale: 2)
    let there = try geometry(CGRect(x: 100.5, y: 200, width: 300, height: 150), scale: 2)
    #expect(here.layout != there.layout)
    #expect(there.layout.outer.minX == 0.5)
}

@Test func borderlessRoundedCornersTrimOutlineAndUseInteriorFeathers() throws {
    let frame = CGRect(x: 100, y: 200, width: 300, height: 150)
    let ring = try #require(RingGeometry(frame: frame, widths: .zero, cornerRadius: 12, roundedRadius: 20, scale: 2))
    #expect(ring.panelFrame == frame.insetBy(dx: 2, dy: 2))
    #expect(ring.layout.inner == CGRect(origin: .zero, size: frame.insetBy(dx: 2, dy: 2).size))
    for corner in RingCorner.allCases {
        let feather = try #require(ring.layout.feather(corner))
        #expect(feather.radius == 20)
        #expect(ring.layout.inner.contains(ring.layout.rect(of: feather)))
        #expect(feather.meshTransform != nil)
    }

    let fractional = try #require(RingGeometry(frame: CGRect(x: 100.5, y: 200.5, width: 300, height: 150),
                                               widths: .zero, cornerRadius: 12, roundedRadius: 20, scale: 2))
    #expect(fractional.panelFrame == CGRect(x: 103, y: 203, width: 296, height: 146))
}

@Test func cornerFeathersSkipWideBordersAndTitleBarCorners() throws {
    let frame = CGRect(x: 100, y: 200, width: 300, height: 150)
    let wide = try #require(RingGeometry(frame: frame, widths: EdgeWidths(all: 2), cornerRadius: 12, roundedRadius: 20, scale: 2))
    for corner in RingCorner.allCases {
        #expect(wide.layout.feather(corner) == nil)
    }

    let thin = try #require(RingGeometry(frame: frame, widths: EdgeWidths(all: 1), cornerRadius: 12, roundedRadius: 20, scale: 2))
    for corner in RingCorner.allCases {
        let feather = try #require(thin.layout.feather(corner))
        #expect(thin.layout.inner.contains(thin.layout.rect(of: feather)))
    }

    let underBar = try #require(RingGeometry(frame: frame, widths: EdgeWidths(top: 0, right: 1, bottom: 1, left: 1),
                                             cornerRadius: 12, roundedRadius: 20, scale: 2))
    #expect(underBar.layout.feather(.topLeft) == nil)
    #expect(underBar.layout.feather(.topRight) == nil)
    #expect(underBar.layout.feather(.bottomLeft) != nil)
    #expect(underBar.layout.feather(.bottomRight) != nil)
}

@Test func aRoundedBorderCoversTheOutlineMacOSDrawsInsideTheWindow() throws {
    let frame = CGRect(x: 100, y: 200, width: 300, height: 150)
    let border = EdgeWidths(all: 6)
    let ring = try #require(RingGeometry(frame: frame, widths: border, cornerRadius: 12, roundedRadius: 18, scale: 2))
    #expect(ring.panelFrame == frame.insetBy(dx: -6, dy: -6))
    #expect(ring.layout.inner == CGRect(x: 7, y: 7, width: 298, height: 148))
    #expect(ring.layout.outer == CGRect(x: 0, y: 0, width: 312, height: 162))
    for corner in RingCorner.allCases {
        let piece = ring.layout.piece(corner, colors: EdgeColors(all: TestColors.red), ring.layout.partition)
        #expect(piece.radius == 17)
        #expect(piece.radius + piece.verticalWidth == 18 + border.left)
    }

    let square = try #require(RingGeometry(frame: frame, widths: border, cornerRadius: 12, scale: 2))
    #expect(square.layout.inner == CGRect(x: 6, y: 6, width: 300, height: 150))
    let thin = try #require(RingGeometry(frame: frame, widths: EdgeWidths(all: 1), cornerRadius: 12, roundedRadius: 18, scale: 2))
    #expect(thin.layout.inner == CGRect(x: 1, y: 1, width: 300, height: 150))
}

@Test func aRoundedBorderLeavesTheEdgesItDoesNotDrawAlone() throws {
    let ring = try #require(RingGeometry(frame: CGRect(x: 100, y: 200, width: 300, height: 150),
                                         widths: EdgeWidths(top: 0, right: 6, bottom: 6, left: 0),
                                         cornerRadius: 12, roundedRadius: 18, scale: 2))
    #expect(ring.layout.inner == CGRect(x: 0, y: 0, width: 299, height: 149))
    #expect(ring.layout.feather(.topLeft)?.radius == 18)
    #expect(ring.layout.drawnRadius(at: .bottomRight) == 17)
    #expect(ring.layout.drawnRadius(at: .topRight) == 12)
}

@Test func borderlessGeometryRequiresLargerRoundedRadius() {
    let frame = CGRect(x: 100, y: 200, width: 300, height: 150)
    #expect(RingGeometry(frame: frame, widths: .zero, cornerRadius: 12, roundedRadius: 12, scale: 2) == nil)
    #expect(RingGeometry(frame: frame, widths: .zero, cornerRadius: 12, roundedRadius: 8, scale: 2) == nil)
    #expect(RingGeometry(frame: CGRect(x: 0, y: 0, width: 10, height: 10), widths: .zero,
                         cornerRadius: 12, roundedRadius: 20, scale: 2) == nil)
}
