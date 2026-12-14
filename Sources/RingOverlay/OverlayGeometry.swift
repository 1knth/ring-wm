import CoreGraphics

/// Conversions between the two global coordinate systems the overlay deals with.
///
/// Every geometry input of this package is in global display points with a top-left origin and
/// y growing downwards, the convention of CoreGraphics window bounds and the Accessibility API.
/// AppKit places windows in a coordinate system whose origin is the bottom-left corner of the
/// primary screen (`NSScreen.screens[0]`) with y growing upwards. The two differ by a flip
/// against the height of the primary screen, which these functions take as a parameter.
public enum OverlayGeometry {
    /// The AppKit screen rect for a rect given in top-left global points.
    public static func appKitRect(fromTopLeft rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The top-left global rect for a rect given in AppKit screen coordinates.
    public static func topLeftRect(fromAppKit rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The AppKit screen point for a point given in top-left global points.
    public static func appKitPoint(fromTopLeft point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    /// The top-left global point for a point given in AppKit screen coordinates.
    public static func topLeftPoint(fromAppKit point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }
}

/// The displays as the overlays see them: the height of the primary screen, against which
/// coordinates are flipped, and each screen's frame and backing scale.
struct DisplayLayout: Equatable, Sendable {
    struct Screen: Equatable, Sendable {
        /// The screen's frame in global points, top-left origin.
        var frame: CGRect
        /// Device pixels per point.
        var scale: CGFloat
    }

    var primaryHeight: CGFloat
    var screens: [Screen]

    /// The backing scale of the display a window with `rect` (top-left global points) is shown
    /// on. Like AppKit, which gives a window the backing of the screen holding the largest part
    /// of it, this takes the screen with the largest intersection; a rect on no screen takes the
    /// nearest one. Without any screens the scale is 1.
    func scale(for rect: CGRect) -> CGFloat {
        guard !screens.isEmpty else { return 1 }
        var best: Screen?
        var bestArea: CGFloat = 0
        if rect.isPlaceable {
            for screen in screens {
                let overlap = screen.frame.intersection(rect)
                guard !overlap.isNull else { continue }
                let area = overlap.width * overlap.height
                if area > bestArea {
                    best = screen
                    bestArea = area
                }
            }
        }
        if best == nil {
            let point = rect.origin.x.isFinite && rect.origin.y.isFinite
                ? CGPoint(x: rect.midX.isFinite ? rect.midX : rect.minX, y: rect.midY.isFinite ? rect.midY : rect.minY)
                : .zero
            best = screens.min { $0.frame.distance(to: point) < $1.frame.distance(to: point) }
        }
        return PixelGrid.sanitized(best?.scale ?? 1)
    }
}

/// Rounding to the device pixel grid of a display with a given backing scale.
///
/// Screen origins are whole points, so rounding a global coordinate to a multiple of `1 / scale`
/// lands it on a pixel boundary of the display it is shown on.
enum PixelGrid {
    /// Lengths are clamped to this many points; nothing an overlay draws is wider.
    static let maximumLength: CGFloat = 4096

    static func sanitized(_ scale: CGFloat) -> CGFloat {
        scale.isFinite && scale > 0 ? scale : 1
    }

    /// The nearest pixel boundary; halves round towards positive infinity so that the result does
    /// not depend on which side of zero the coordinate is.
    static func snap(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        (value * scale + 0.5).rounded(.down) / scale
    }

    /// The nearest pixel boundary at or above `value`, tolerating floating-point noise.
    static func snapUp(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        (value * scale - 0.001).rounded(.up) / scale
    }

    /// The nearest pixel boundary at or below `value`, tolerating floating-point noise.
    static func snapDown(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        (value * scale + 0.001).rounded(.down) / scale
    }

    /// A thickness in whole pixels: zero for anything that is not a positive number, otherwise at
    /// least one pixel so that a thin line never rounds away.
    static func snapLength(_ length: CGFloat, scale: CGFloat) -> CGFloat {
        guard length.isFinite, length > 0 else { return 0 }
        return max(1, (min(length, maximumLength) * scale + 0.5).rounded(.down)) / scale
    }

    /// The rect with each edge moved to the nearest pixel boundary. Edges shared by two rects
    /// stay shared.
    static func snap(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let minX = snap(rect.minX, scale: scale)
        let minY = snap(rect.minY, scale: scale)
        let maxX = snap(rect.maxX, scale: scale)
        let maxY = snap(rect.maxY, scale: scale)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// The smallest rect with whole-point edges that contains `rect`. AppKit rounds window frames
    /// to whole points, so panels take this frame and place their content inside it.
    static func integralOutward(_ rect: CGRect) -> CGRect {
        let minX = snapDown(rect.minX, scale: 1)
        let minY = snapDown(rect.minY, scale: 1)
        let maxX = snapUp(rect.maxX, scale: 1)
        let maxY = snapUp(rect.maxY, scale: 1)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

extension CGRect {
    /// Finite, of positive size, and within a range no display arrangement comes near.
    var isPlaceable: Bool {
        let limit: CGFloat = 1_000_000
        return origin.x.isFinite && origin.y.isFinite && size.width.isFinite && size.height.isFinite
            && size.width > 0 && size.height > 0
            && abs(origin.x) <= limit && abs(origin.y) <= limit
            && size.width <= limit && size.height <= limit
    }

    /// The rect moved by an offset. Unlike `offsetBy(dx:dy:)` it does not standardize the rect,
    /// so a rect of negative size keeps it and is still skipped as degenerate.
    func translated(dx: CGFloat, dy: CGFloat) -> CGRect {
        CGRect(origin: CGPoint(x: origin.x + dx, y: origin.y + dy), size: size)
    }

    /// The distance from the rect to a point; zero inside it.
    func distance(to point: CGPoint) -> CGFloat {
        let dx = Swift.max(minX - point.x, 0, point.x - maxX)
        let dy = Swift.max(minY - point.y, 0, point.y - maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}
