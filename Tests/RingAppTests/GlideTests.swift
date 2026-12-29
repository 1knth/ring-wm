import CoreGraphics
import Testing
@testable import RingApp

private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: width, height: height)
}

private func sideBySide(duration: Int = 150, border: Int = 0) -> (Harness, left: UInt32, right: UInt32) {
    let h = Harness(config: "default_border pixel \(border)\n")
    h.wm.loaded.config.animationDuration = duration
    let app = h.desktop.launch("Ghostty")
    let left = h.desktop.open(app, "left")
    let right = h.desktop.open(app, "right")
    h.start()
    h.wait(1)
    return (h, left, right)
}

@Test func swappedWindowsGlideMonotonicallyWithNoOvershootAndLandOnTheirTiles() {
    let (h, left, right) = sideBySide()
    #expect(h.desktop.frame(of: right) == rect(720, 0, 720, 900))
    h.run("move left")
    var positions: [CGFloat] = [h.desktop.frame(of: right).minX]
    for _ in 0..<20 {
        h.wait(1.0 / 60)
        positions.append(h.desktop.frame(of: right).minX)
    }
    #expect(positions == positions.sorted(by: >))
    #expect(positions.allSatisfy { $0 >= 0 && $0 <= 720 })
    #expect(Set(positions).count >= 8)
    #expect(h.desktop.frame(of: right) == rect(0, 0, 720, 900))
    #expect(h.desktop.frame(of: left) == rect(720, 0, 720, 900))
    #expect(h.wm.glides.isEmpty)
    #expect(h.wm.glideLink == nil)
    h.expectSound()
}

@Test func withoutADurationOrWithReducedMotionWindowsJump() {
    for (duration, reducesMotion) in [(0, false), (150, true)] {
        let (h, _, right) = sideBySide(duration: duration)
        h.wm.reducesMotion = { reducesMotion }
        h.run("move left")
        #expect(h.desktop.frame(of: right) == rect(0, 0, 720, 900))
    }
}

@Test func pureResizesAndSplitFlipsSnapWithoutGliding() {
    let (h, left, right) = sideBySide()
    h.run("move down")
    h.settle()
    #expect(h.wm.glides.isEmpty)
    #expect(h.desktop.frame(of: left) == rect(0, 0, 1440, 450))
    #expect(h.desktop.frame(of: right) == rect(0, 450, 1440, 450))

    h.desktop.close(left)
    h.settle()
    #expect(h.wm.glides.isEmpty)
    #expect(h.desktop.frame(of: right) == rect(0, 0, 1440, 900))
}

@Test func midFlightReversalPreservesMomentumWithoutSnapping() {
    let (h, _, right) = sideBySide()
    h.run("move left")
    h.wait(0.05)
    let turningPoint = h.desktop.frame(of: right).minX
    #expect(turningPoint > 0 && turningPoint < 720)
    let velocityBefore = h.wm.glides[right]?.x.velocity ?? 0
    #expect(velocityBefore < 0)
    h.run("move right")
    let velocityAfter = h.wm.glides[right]?.x.velocity ?? 0
    #expect(velocityAfter == velocityBefore)
    h.wait(0.35)
    #expect(h.desktop.frame(of: right) == rect(720, 0, 720, 900))
    h.expectSound()
}

@Test func glidingWindowKeepsItsBorderVisibleAndLandsAligned() {
    let (h, _, right) = sideBySide(border: 2)
    #expect(h.overlays.borders.contains { $0.window == right })
    h.run("move left")
    #expect(h.overlays.borders.contains { $0.window == right })
    h.wait(0.35)
    #expect(h.overlays.borders.first { $0.window == right }?.frame == h.desktop.frame(of: right))
}

@Test func droppedTiledWindowGlidesIntoItsTile() {
    let (h, _, right) = sideBySide()
    h.input.onAction?(.dragBegan(.move, at: CGPoint(x: 900, y: 200)))
    h.input.onAction?(.dragMoved(.move, to: CGPoint(x: 500, y: 300)))
    h.input.onAction?(.dragEnded(.move, at: CGPoint(x: 500, y: 300)))
    h.settle()
    #expect(!h.wm.glides.isEmpty)
    h.wait(0.05)
    let mid = h.desktop.frame(of: right)
    #expect(mid.minX > 0 && mid.minX < 720)
    h.wait(0.35)
    #expect(h.wm.glides.isEmpty)
    h.expectSound()
}

@Test func switchingWorkspacesDoesNotGlide() {
    let (h, left, right) = sideBySide()
    h.run("workspace 2")
    h.run("workspace 1")
    #expect(h.wm.glides.isEmpty)
    #expect(h.desktop.frame(of: left) == rect(0, 0, 720, 900))
    #expect(h.desktop.frame(of: right) == rect(720, 0, 720, 900))
}

@Test func missionControlDuringAGlideStillLeavesTheWindowOnItsTile() {
    let (h, _, right) = sideBySide()
    h.run("move left")
    h.wait(0.03)
    h.wm.isMissionControlActive = true
    h.wait(0.05)
    #expect(h.wm.glides.isEmpty)
    h.wm.isMissionControlActive = false
    h.wm.scheduleCommit()
    h.wait(0.35)
    #expect(h.desktop.frame(of: right) == rect(0, 0, 720, 900))
}

@Test func leavingDuringAGlidePutsTheWindowOnItsTile() {
    let (h, _, right) = sideBySide()
    h.run("move left")
    h.wait(0.03)
    var left = false
    h.wm.release { left = true }
    h.wait(2)
    #expect(left)
    #expect(h.desktop.frame(of: right) == rect(0, 0, 720, 900))
}

@Test func focusingOverlappingWindowRestacksBorderAfterRaiseAndReorder() {
    let h = Harness(config: "default_border pixel 3\n")
    h.wm.loaded.config.animationDuration = 150
    let appA = h.desktop.launch("Spotify")
    let appB = h.desktop.launch("Zen")
    _ = h.desktop.open(appA, "left") { $0.minSize = CGSize(width: 900, height: 400) }
    let right = h.desktop.open(appB, "right")
    h.start()
    h.wait(1)
    h.run("focus left")
    h.wait(0.1)
    let beforeCount = h.overlays.restackedWindows.count
    h.run("focus right")
    h.settle()
    #expect(h.overlays.restackedWindows.dropFirst(beforeCount).filter { $0 == right }.count >= 2)
    let afterFocus = h.overlays.restackedWindows.count
    h.wm.server.onEvent?(.windowReordered(right))
    #expect(h.overlays.restackedWindows.dropFirst(afterFocus).contains(right))
}
