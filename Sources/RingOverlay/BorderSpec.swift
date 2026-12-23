import CoreGraphics

/// The four edges of a border ring, clockwise from the top.
enum RingEdge: Int, CaseIterable {
    case top, right, bottom, left
}

/// Border widths in points, one per edge. An edge of width zero is not drawn.
public struct EdgeWidths: Hashable, Sendable {
    public var top: CGFloat
    public var right: CGFloat
    public var bottom: CGFloat
    public var left: CGFloat

    public init(top: CGFloat, right: CGFloat, bottom: CGFloat, left: CGFloat) {
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
    }

    public init(all width: CGFloat) {
        self.init(top: width, right: width, bottom: width, left: width)
    }

    public static let zero = EdgeWidths(all: 0)

    subscript(edge: RingEdge) -> CGFloat {
        switch edge {
        case .top: top
        case .right: right
        case .bottom: bottom
        case .left: left
        }
    }
}

/// Border colours, one per edge. i3 paints one edge in an indicator colour, so edges can differ;
/// where two colours meet, the corner is divided along the line from its outer to its inner point.
public struct EdgeColors: Hashable, Sendable {
    public var top: OverlayColor
    public var right: OverlayColor
    public var bottom: OverlayColor
    public var left: OverlayColor

    public init(top: OverlayColor, right: OverlayColor, bottom: OverlayColor, left: OverlayColor) {
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
    }

    public init(all color: OverlayColor) {
        self.init(top: color, right: color, bottom: color, left: color)
    }

    subscript(edge: RingEdge) -> OverlayColor {
        switch edge {
        case .top: top
        case .right: right
        case .bottom: bottom
        case .left: left
        }
    }
}

/// The border ring wanted around one window.
public struct BorderSpec: Equatable, Sendable {
    /// The window the ring surrounds and is stacked against, usually another application's.
    /// A ring whose window the window server does not know is kept but not shown.
    public var windowNumber: CGWindowID
    /// The window's frame in global points, top-left origin. The ring lies outside it.
    public var frame: CGRect
    /// Border widths in points, rounded to whole pixels of the display the ring is on.
    public var widths: EdgeWidths
    public var colors: EdgeColors
    public var cornerRadius: CGFloat
    public var roundedRadius: CGFloat
    /// Whether the ring goes directly below or directly above the window.
    public var stacking: StackingOrder
    /// Whether the window is on screen. The ring of one that is not keeps the panel it has, moved and
    /// redrawn but never reordered, and gets none if it has none: its window is on a Space that is out of
    /// sight, and a ring that was put up while it was on screen is there with it.
    public var isOnScreen: Bool

    public init(
        windowNumber: CGWindowID,
        frame: CGRect,
        widths: EdgeWidths,
        colors: EdgeColors,
        cornerRadius: CGFloat = 0,
        roundedRadius: CGFloat = 0,
        stacking: StackingOrder = .below,
        isOnScreen: Bool = true
    ) {
        self.windowNumber = windowNumber
        self.frame = frame
        self.widths = widths
        self.colors = colors
        self.cornerRadius = cornerRadius
        self.roundedRadius = roundedRadius
        self.stacking = stacking
        self.isOnScreen = isOnScreen
    }
}
