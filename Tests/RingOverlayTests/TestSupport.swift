import AppKit
@testable import RingOverlay

/// A window system that puts nothing on screen: it records every stacking request and answers
/// window-level queries from a table the test controls.
@MainActor
final class FakeWindowServer: OverlayWindowServer {
    struct Order: Equatable {
        var panel: ObjectIdentifier
        var mode: NSWindow.OrderingMode
        var target: CGWindowID
    }

    var displays: DisplayLayout
    var displaysChanged: (() -> Void)?
    /// The level of every window the fake window server knows.
    var levels: [CGWindowID: Int]
    struct Placement: Equatable {
        var panel: ObjectIdentifier
        var origin: CGPoint
    }

    private(set) var orders: [Order] = []
    private(set) var placements: [Placement] = []
    private(set) var levelQueries = 0

    init(
        displays: DisplayLayout = DisplayLayout(
            primaryHeight: 1000,
            screens: [DisplayLayout.Screen(frame: CGRect(x: 0, y: 0, width: 1600, height: 1000), scale: 2)]
        ),
        levels: [CGWindowID: Int] = [:]
    ) {
        self.displays = displays
        self.levels = levels
    }

    func windowLevels(_ windows: [CGWindowID]) -> [CGWindowID: Int] {
        levelQueries += 1
        return levels.filter { windows.contains($0.key) }
    }

    func order(_ panel: NSWindow, _ mode: NSWindow.OrderingMode, relativeTo window: CGWindowID) {
        orders.append(Order(panel: ObjectIdentifier(panel), mode: mode, target: window))
    }

    func placeWindow(_ panel: NSWindow, topLeft origin: CGPoint) {
        placements.append(Placement(panel: ObjectIdentifier(panel), origin: origin))
    }

    func clearOrders() {
        orders.removeAll()
        placements.removeAll()
    }

    func changeDisplays(_ layout: DisplayLayout) {
        displays = layout
        displaysChanged?()
    }
}

/// AppKit objects belong on the main thread; every test that makes them runs on the main actor
/// and makes sure the shared application exists first.
@MainActor
func prepareAppKit() {
    precondition(Thread.isMainThread)
    _ = NSApplication.shared
}

/// A premultiplied RGBA bitmap whose user space has a top-left origin, y growing downwards, in
/// points at the given scale, like the views the overlays draw in.
struct TestBitmap {
    let context: CGContext
    let scale: CGFloat
    let pixelWidth: Int
    let pixelHeight: Int

    init(size: CGSize, scale: CGFloat = 2) {
        self.scale = scale
        pixelWidth = max(1, Int((size.width * scale).rounded()))
        pixelHeight = max(1, Int((size.height * scale).rounded()))
        context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: pixelWidth * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.translateBy(x: 0, y: CGFloat(pixelHeight))
        context.scaleBy(x: scale, y: -scale)
    }

    /// The colour of the pixel covering the point (in points, top-left origin), as 0...255
    /// components with premultiplied alpha.
    func pixel(atPoint point: CGPoint) -> (red: Int, green: Int, blue: Int, alpha: Int) {
        let x = min(max(Int((point.x * scale).rounded(.down)), 0), pixelWidth - 1)
        let y = min(max(Int((point.y * scale).rounded(.down)), 0), pixelHeight - 1)
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        let offset = y * context.bytesPerRow + x * 4
        return (Int(data[offset]), Int(data[offset + 1]), Int(data[offset + 2]), Int(data[offset + 3]))
    }

    func isTransparent(atPoint point: CGPoint) -> Bool {
        pixel(atPoint: point).alpha == 0
    }

    /// Whether the pixel at the point is opaque and close to `color`.
    func matches(_ color: OverlayColor, atPoint point: CGPoint, tolerance: Int = 3) -> Bool {
        let pixel = self.pixel(atPoint: point)
        let expected = (
            Int((color.red * 255).rounded()),
            Int((color.green * 255).rounded()),
            Int((color.blue * 255).rounded())
        )
        return pixel.alpha == 255
            && abs(pixel.red - expected.0) <= tolerance
            && abs(pixel.green - expected.1) <= tolerance
            && abs(pixel.blue - expected.2) <= tolerance
    }

    /// Whether any pixel in the rect (points) is not fully transparent.
    func hasInk(in rect: CGRect) -> Bool {
        let minX = max(0, Int((rect.minX * scale).rounded(.down)))
        let maxX = min(pixelWidth, Int((rect.maxX * scale).rounded(.up)))
        let minY = max(0, Int((rect.minY * scale).rounded(.down)))
        let maxY = min(pixelHeight, Int((rect.maxY * scale).rounded(.up)))
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        for y in minY..<max(minY, maxY) {
            for x in minX..<max(minX, maxX) where data[y * context.bytesPerRow + x * 4 + 3] != 0 {
                return true
            }
        }
        return false
    }
}

enum TestColors {
    static let red = OverlayColor(red: 1, green: 0, blue: 0)
    static let green = OverlayColor(red: 0, green: 1, blue: 0)
    static let blue = OverlayColor(red: 0, green: 0, blue: 1)
    static let white = OverlayColor(red: 1, green: 1, blue: 1)
    static let black = OverlayColor(red: 0, green: 0, blue: 0)
}
