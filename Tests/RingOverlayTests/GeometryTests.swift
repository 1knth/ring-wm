import CoreGraphics
import Testing
@testable import RingOverlay

@Test func appKitRectFlipsAgainstPrimaryHeight() {
    let rect = CGRect(x: 10, y: 20, width: 100, height: 50)
    let appKit = OverlayGeometry.appKitRect(fromTopLeft: rect, primaryHeight: 1000)
    #expect(appKit == CGRect(x: 10, y: 930, width: 100, height: 50))
    #expect(OverlayGeometry.topLeftRect(fromAppKit: appKit, primaryHeight: 1000) == rect)
}

@Test func conversionDependsOnlyOnThePrimaryHeight() {
    let rect = CGRect(x: -300, y: 40, width: 80, height: 60)
    #expect(OverlayGeometry.appKitRect(fromTopLeft: rect, primaryHeight: 900).minY == 800)
    #expect(OverlayGeometry.appKitRect(fromTopLeft: rect, primaryHeight: 1440).minY == 1340)
}

@Test func rectOnDisplayAbovePrimaryHasNegativeTopLeftY() {
    // A display placed above the primary one has negative top-left y and AppKit y beyond the
    // primary height.
    let rect = CGRect(x: 0, y: -800, width: 1280, height: 800)
    let appKit = OverlayGeometry.appKitRect(fromTopLeft: rect, primaryHeight: 1000)
    #expect(appKit == CGRect(x: 0, y: 1000, width: 1280, height: 800))
    #expect(OverlayGeometry.topLeftRect(fromAppKit: appKit, primaryHeight: 1000) == rect)
}

@Test func pointsFlipBothWays() {
    let point = CGPoint(x: 15, y: 25)
    let appKit = OverlayGeometry.appKitPoint(fromTopLeft: point, primaryHeight: 1000)
    #expect(appKit == CGPoint(x: 15, y: 975))
    #expect(OverlayGeometry.topLeftPoint(fromAppKit: appKit, primaryHeight: 1000) == point)
}

private let twoDisplays = DisplayLayout(
    primaryHeight: 1000,
    screens: [
        DisplayLayout.Screen(frame: CGRect(x: 0, y: 0, width: 1600, height: 1000), scale: 2),
        DisplayLayout.Screen(frame: CGRect(x: 1600, y: 100, width: 1920, height: 1080), scale: 1),
    ]
)

@Test func scaleComesFromScreenWithLargestPartOfRect() {
    #expect(twoDisplays.scale(for: CGRect(x: 100, y: 100, width: 400, height: 300)) == 2)
    #expect(twoDisplays.scale(for: CGRect(x: 1700, y: 200, width: 400, height: 300)) == 1)
    // Straddling: 100 points on the primary display, 300 on the secondary.
    #expect(twoDisplays.scale(for: CGRect(x: 1500, y: 200, width: 400, height: 300)) == 1)
    #expect(twoDisplays.scale(for: CGRect(x: 1300, y: 200, width: 400, height: 300)) == 2)
}

@Test func scaleOfRectOffAllScreensComesFromNearestScreen() {
    #expect(twoDisplays.scale(for: CGRect(x: 4000, y: 300, width: 100, height: 100)) == 1)
    #expect(twoDisplays.scale(for: CGRect(x: -900, y: 300, width: 100, height: 100)) == 2)
}

@Test func scaleWithoutScreensOrForDegenerateRectsIsSane() {
    #expect(DisplayLayout(primaryHeight: 0, screens: []).scale(for: CGRect(x: 0, y: 0, width: 10, height: 10)) == 1)
    #expect(twoDisplays.scale(for: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10)) == 2)
    #expect(twoDisplays.scale(for: .zero) == 2)
    let broken = DisplayLayout(primaryHeight: 100, screens: [DisplayLayout.Screen(frame: CGRect(x: 0, y: 0, width: 100, height: 100), scale: 0)])
    #expect(broken.scale(for: CGRect(x: 0, y: 0, width: 10, height: 10)) == 1)
}

@Test func pixelLengthsRoundToWholePixelsAndNeverVanish() {
    #expect(PixelGrid.snapLength(0.2, scale: 2) == 0.5)
    #expect(PixelGrid.snapLength(0.2, scale: 1) == 1)
    #expect(PixelGrid.snapLength(1.5, scale: 1) == 2)
    #expect(PixelGrid.snapLength(1.25, scale: 2) == 1.5)
    #expect(PixelGrid.snapLength(3, scale: 2) == 3)
    #expect(PixelGrid.snapLength(0, scale: 2) == 0)
    #expect(PixelGrid.snapLength(-2, scale: 2) == 0)
    #expect(PixelGrid.snapLength(.nan, scale: 2) == 0)
    #expect(PixelGrid.snapLength(.infinity, scale: 2) == 0)
    #expect(PixelGrid.snapLength(1e9, scale: 1) == PixelGrid.maximumLength)
}

@Test func integralOutwardContainsRectWithWholePointEdges() {
    let rect = PixelGrid.integralOutward(CGRect(x: 10.5, y: -3.25, width: 20, height: 10))
    #expect(rect == CGRect(x: 10, y: -4, width: 21, height: 11))
    // Floating-point noise does not grow a rect that is already whole.
    #expect(PixelGrid.integralOutward(CGRect(x: 10.000_000_01, y: 0, width: 19.999_999_98, height: 5)) == CGRect(x: 10, y: 0, width: 20, height: 5))
}

@Test func placeableRectsAreFinitePositiveAndInRange() {
    #expect(CGRect(x: 0, y: 0, width: 1, height: 1).isPlaceable)
    #expect(!CGRect(x: 0, y: 0, width: 0, height: 1).isPlaceable)
    #expect(!CGRect(x: 0, y: 0, width: 10, height: -1).isPlaceable)
    #expect(!CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10).isPlaceable)
    #expect(!CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 10).isPlaceable)
    #expect(!CGRect(x: 5e6, y: 0, width: 10, height: 10).isPlaceable)
    #expect(!CGRect.null.isPlaceable)
}
