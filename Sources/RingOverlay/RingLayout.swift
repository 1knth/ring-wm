import CoreGraphics

/// The four corners of a border ring, clockwise from the top left.
enum RingCorner: Int, CaseIterable {
    case topLeft, topRight, bottomRight, bottomLeft

    /// The top or bottom edge meeting at the corner.
    var horizontalEdge: RingEdge {
        switch self {
        case .topLeft, .topRight: .top
        case .bottomRight, .bottomLeft: .bottom
        }
    }

    /// The left or right edge meeting at the corner.
    var verticalEdge: RingEdge {
        switch self {
        case .topLeft, .bottomLeft: .left
        case .topRight, .bottomRight: .right
        }
    }
}

/// Everything about a ring that determines what its panel shows, in the panel's own coordinates:
/// points, top-left origin, y growing downwards. Two rings with equal layouts and colours look
/// the same wherever they are on screen.
struct RingLayout: Equatable {
    /// The size of the panel, in whole points.
    let panelSize: CGSize
    let outer: CGRect
    /// The widths in whole pixels.
    let widths: EdgeWidths
    /// The radius of the target's outline, limited to half its shorter side.
    let radius: CGFloat
    let roundedRadius: CGFloat
    let innerRadius: CGFloat
    let scale: CGFloat

    func drawnRadius(at corner: RingCorner) -> CGFloat {
        let hasHorizontalEdge = widths[corner.horizontalEdge] > 0
        let hasVerticalEdge = widths[corner.verticalEdge] > 0
        guard hasHorizontalEdge == hasVerticalEdge else { return radius }
        return hasHorizontalEdge ? innerRadius : roundedRadius
    }

    var inner: CGRect {
        CGRect(
            x: outer.minX + widths.left,
            y: outer.minY + widths.top,
            width: outer.width - widths.left - widths.right,
            height: outer.height - widths.top - widths.bottom
        )
    }

    /// The lines that cut the ring into four corner tiles and four straight strips.
    ///
    /// The strips are plain colour and the tiles are small drawings, so that the ring of a large
    /// window costs no more memory than that of a small one and resizing it redraws nothing.
    struct Partition: Equatable {
        /// Where the left corner tiles end and where the right ones begin.
        let left: CGFloat
        let right: CGFloat
        /// Where the top corner tiles end and where the bottom ones begin.
        let top: CGFloat
        let bottom: CGFloat
    }

    /// Each corner tile reaches from the outer corner past the end of the corner's curve; on a
    /// target too small for that, opposite tiles meet in the middle.
    var partition: Partition {
        let inner = self.inner
        let reach = PixelGrid.snapUp(roundedRadius, scale: scale)
        let middleX = inner.minX + PixelGrid.snapDown(inner.width / 2, scale: scale)
        let middleY = inner.minY + PixelGrid.snapDown(inner.height / 2, scale: scale)
        return Partition(
            left: min(inner.minX + reach, middleX),
            right: max(inner.maxX - reach, middleX),
            top: min(inner.minY + reach, middleY),
            bottom: max(inner.maxY - reach, middleY)
        )
    }

    /// The part of the panel holding a corner: both border widths and the curve between them.
    func tileRect(_ corner: RingCorner, _ partition: Partition) -> CGRect {
        switch corner {
        case .topLeft:
            CGRect(x: outer.minX, y: outer.minY, width: partition.left - outer.minX, height: partition.top - outer.minY)
        case .topRight:
            CGRect(x: partition.right, y: outer.minY, width: outer.maxX - partition.right, height: partition.top - outer.minY)
        case .bottomRight:
            CGRect(x: partition.right, y: partition.bottom, width: outer.maxX - partition.right, height: outer.maxY - partition.bottom)
        case .bottomLeft:
            CGRect(x: outer.minX, y: partition.bottom, width: partition.left - outer.minX, height: outer.maxY - partition.bottom)
        }
    }

    /// The straight part of an edge between its two corner tiles.
    func stripRect(_ edge: RingEdge, _ partition: Partition) -> CGRect {
        switch edge {
        case .top:
            CGRect(x: partition.left, y: outer.minY, width: partition.right - partition.left, height: widths.top)
        case .right:
            CGRect(x: outer.maxX - widths.right, y: partition.top, width: widths.right, height: partition.bottom - partition.top)
        case .bottom:
            CGRect(x: partition.left, y: outer.maxY - widths.bottom, width: partition.right - partition.left, height: widths.bottom)
        case .left:
            CGRect(x: outer.minX, y: partition.top, width: widths.left, height: partition.bottom - partition.top)
        }
    }

    /// What the tile of `corner` shows.
    func piece(_ corner: RingCorner, colors: EdgeColors, _ partition: Partition) -> CornerPiece {
        CornerPiece(
            corner: corner,
            size: tileRect(corner, partition).size,
            horizontalWidth: widths[corner.horizontalEdge],
            verticalWidth: widths[corner.verticalEdge],
            horizontalColor: colors[corner.horizontalEdge],
            verticalColor: colors[corner.verticalEdge],
            radius: drawnRadius(at: corner)
        )
    }

    func feather(_ corner: RingCorner) -> CornerFeather? {
        let target = drawnRadius(at: corner)
        guard target > radius, min(widths[corner.horizontalEdge], widths[corner.verticalEdge]) < 1.5 else { return nil }
        let side = min(target.rounded(.up) + 4, min(inner.width, inner.height))
        guard side >= target else { return nil }
        return CornerFeather(corner: corner, radius: target, side: side, scale: scale)
    }

    func rect(of feather: CornerFeather) -> CGRect {
        CGRect(
            x: feather.corner.verticalEdge == .left ? inner.minX : inner.maxX - feather.side,
            y: feather.corner.horizontalEdge == .top ? inner.minY : inner.maxY - feather.side,
            width: feather.side,
            height: feather.side
        )
    }
}

/// Where a ring's panel goes and what it shows.
struct RingGeometry: Equatable {
    /// The panel's frame in global points, top-left origin, with whole-point edges.
    let panelFrame: CGRect
    let layout: RingLayout

    /// Nil when there is nothing to show.
    init?(frame: CGRect, widths: EdgeWidths, cornerRadius: CGFloat, roundedRadius: CGFloat = 0, scale: CGFloat) {
        guard frame.isPlaceable else { return nil }
        let hasEdge = RingEdge.allCases.contains { widths[$0].isFinite && widths[$0] > 0 }
        guard hasEdge || (CornerFeatherView.isSupported && roundedRadius > cornerRadius) else { return nil }
        let scale = PixelGrid.sanitized(scale)
        let pixel = 1 / scale
        var target: CGRect
        if hasEdge {
            target = PixelGrid.snap(frame, scale: scale)
            target.size.width = max(target.width, pixel)
            target.size.height = max(target.height, pixel)
        } else {
            let minX = (frame.minX + 0.5).rounded(.down)
            let maxX = (frame.maxX + 0.5).rounded(.down)
            let minY = (frame.minY + 0.5).rounded(.down)
            let maxY = (frame.maxY + 0.5).rounded(.down)
            let trim: CGFloat = (maxX - minX) > 6 && (maxY - minY) > 6 ? 2 : 0
            target = CGRect(
                x: minX + trim,
                y: minY + trim,
                width: max(maxX - minX - 2 * trim, pixel),
                height: max(maxY - minY - 2 * trim, pixel)
            )
        }
        let snapped = EdgeWidths(
            top: PixelGrid.snapLength(widths.top, scale: scale),
            right: PixelGrid.snapLength(widths.right, scale: scale),
            bottom: PixelGrid.snapLength(widths.bottom, scale: scale),
            left: PixelGrid.snapLength(widths.left, scale: scale)
        )
        let outer = CGRect(
            x: target.minX - snapped.left,
            y: target.minY - snapped.top,
            width: target.width + snapped.left + snapped.right,
            height: target.height + snapped.top + snapped.bottom
        )
        let limit = min(target.width, target.height) / 2
        let radius = cornerRadius.isNaN ? 0 : min(max(cornerRadius, 0), limit)
        let rounded = min(max(roundedRadius, radius), limit)
        guard hasEdge || rounded > radius else { return nil }
        let thickness = max(snapped.top, snapped.right, snapped.bottom, snapped.left)
        let macOSOutline: CGFloat = 1
        let overlap = rounded > radius && thickness >= 1.5 ? macOSOutline : 0
        func overlapping(_ width: CGFloat) -> CGFloat { width > 0 ? width + overlap : 0 }
        let drawn = EdgeWidths(
            top: overlapping(snapped.top),
            right: overlapping(snapped.right),
            bottom: overlapping(snapped.bottom),
            left: overlapping(snapped.left)
        )
        let panel = PixelGrid.integralOutward(outer)
        // Snapping again after the subtraction makes the local rect depend only on where the
        // ring sits within the panel, never on how far the panel is from the origin.
        let local = PixelGrid.snap(outer.offsetBy(dx: -panel.minX, dy: -panel.minY), scale: scale)
        self.panelFrame = panel
        self.layout = RingLayout(panelSize: panel.size, outer: local, widths: drawn, radius: radius,
                                 roundedRadius: rounded, innerRadius: rounded - overlap, scale: scale)
    }

    init?(spec: BorderSpec, scale: CGFloat) {
        self.init(frame: spec.frame, widths: spec.widths, cornerRadius: spec.cornerRadius,
                  roundedRadius: spec.roundedRadius, scale: scale)
    }
}

/// The drawing in one corner tile of a ring: the curve between the horizontal edge (top or
/// bottom) and the vertical edge (left or right) meeting there.
///
/// Where the two edges have different colours, the corner is
/// divided along the line from its outer to its inner corner point, as CSS borders are.
///
/// A piece depends only on these values, not on the size of the ring, so resizing a ring keeps
/// its corner drawings and only moves them.
struct CornerPiece: Equatable {
    let corner: RingCorner
    /// The tile's size in points.
    let size: CGSize
    let horizontalWidth: CGFloat
    let verticalWidth: CGFloat
    let horizontalColor: OverlayColor
    let verticalColor: OverlayColor
    let radius: CGFloat

    var isVisible: Bool {
        size.width > 0 && size.height > 0 && (horizontalWidth > 0 || verticalWidth > 0)
    }

    /// Draws the piece into a context whose user space has the tile's top-left corner at the
    /// origin, points as units and y growing downwards.
    func draw(in context: CGContext) {
        guard isVisible else { return }
        let width = size.width
        let height = size.height
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: CGRect(origin: .zero, size: size))
        // Mirror every corner onto the top-left one, so that a single shape describes all four.
        switch corner {
        case .topLeft:
            break
        case .topRight:
            context.translateBy(x: width, y: 0)
            context.scaleBy(x: -1, y: 1)
        case .bottomRight:
            context.translateBy(x: width, y: height)
            context.scaleBy(x: -1, y: -1)
        case .bottomLeft:
            context.translateBy(x: 0, y: height)
            context.scaleBy(x: 1, y: -1)
        }
        let ring = ringPath()
        guard horizontalColor != verticalColor else {
            fill(ring, with: verticalColor, in: context)
            return
        }
        // Every pixel takes exactly one of the two colours. The dividing line is clipped without
        // antialiasing, so that neither colour shows through the other's antialiased outline
        // and the line itself leaves no translucent seam; the ring's outlines stay antialiased.
        let wedge = horizontalWedge()
        let far = self.far
        context.saveGState()
        context.setShouldAntialias(false)
        context.addRect(CGRect(x: -far, y: -far, width: 3 * far, height: 3 * far))
        context.addPath(wedge)
        context.clip(using: .evenOdd)
        context.setShouldAntialias(true)
        fill(ring, with: verticalColor, in: context)
        context.restoreGState()
        context.saveGState()
        context.setShouldAntialias(false)
        context.addPath(wedge)
        context.clip()
        context.setShouldAntialias(true)
        fill(ring, with: horizontalColor, in: context)
        context.restoreGState()
    }

    private func fill(_ ring: CGPath, with color: OverlayColor, in context: CGContext) {
        context.setFillColor(color.cgColor)
        context.addPath(ring)
        context.fillPath(using: .evenOdd)
    }

    /// Beyond the tile in both directions, so that clipping to the tile is what bounds the shapes.
    private var far: CGFloat {
        max(size.width, size.height, radius + verticalWidth, radius + horizontalWidth) + 1
    }

    func ringPath() -> CGPath {
        let path = CGMutablePath()
        let far = self.far
        let outerRadii = radius > 0
            ? CGSize(width: radius + verticalWidth, height: radius + horizontalWidth)
            : .zero
        Self.addRect(path, CGRect(x: 0, y: 0, width: far, height: far), roundedBy: outerRadii)
        Self.addRect(
            path,
            CGRect(x: verticalWidth, y: horizontalWidth, width: far - verticalWidth, height: far - horizontalWidth),
            roundedBy: CGSize(width: radius, height: radius)
        )
        return path
    }

    /// The side of the dividing line through the outer corner `(0, 0)` and the inner corner
    /// `(verticalWidth, horizontalWidth)` towards the horizontal edge.
    func horizontalWedge() -> CGPath {
        let path = CGMutablePath()
        let far = self.far
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: far, y: 0))
        if verticalWidth >= horizontalWidth {
            path.addLine(to: CGPoint(x: far, y: far * horizontalWidth / verticalWidth))
        } else {
            path.addLine(to: CGPoint(x: far, y: far))
            path.addLine(to: CGPoint(x: far * verticalWidth / horizontalWidth, y: far))
        }
        path.closeSubpath()
        return path
    }

    /// A rect whose top-left corner is rounded by a quarter ellipse with the given radii.
    private static func addRect(_ path: CGMutablePath, _ rect: CGRect, roundedBy radii: CGSize) {
        // The control point distance for a cubic Bézier closest to a quarter circle.
        let kappa: CGFloat = 0.552_284_749_8
        let rx = min(max(radii.width, 0), rect.width)
        let ry = min(max(radii.height, 0), rect.height)
        if rx > 0, ry > 0 {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + ry))
            path.addCurve(
                to: CGPoint(x: rect.minX + rx, y: rect.minY),
                control1: CGPoint(x: rect.minX, y: rect.minY + ry * (1 - kappa)),
                control2: CGPoint(x: rect.minX + rx * (1 - kappa), y: rect.minY)
            )
        } else {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
    }
}
