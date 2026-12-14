import CoreGraphics

/// A colour in the sRGB colour space with straight (not premultiplied) alpha, components 0...1.
public struct OverlayColor: Hashable, Sendable {
    public var red: CGFloat
    public var green: CGFloat
    public var blue: CGFloat
    public var alpha: CGFloat

    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// A colour from `0xRRGGBB`, the form i3 configuration colours take.
    public init(rgb: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: alpha
        )
    }

    public static let clear = OverlayColor(red: 0, green: 0, blue: 0, alpha: 0)

    var cgColor: CGColor {
        CGColor(
            srgbRed: Self.unit(red),
            green: Self.unit(green),
            blue: Self.unit(blue),
            alpha: Self.unit(alpha)
        )
    }

    private static func unit(_ component: CGFloat) -> CGFloat {
        component.isFinite ? min(max(component, 0), 1) : 0
    }
}
