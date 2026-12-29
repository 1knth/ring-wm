import CoreGraphics
import RingPolicy
import Testing
@testable import RingApp

private let glideNoSpaceCapabilities = ServerCapabilities(
    moveToSpace: false,
    createSpace: false,
    destroySpace: false,
    focus: true,
    stages: false
)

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
    h.settle()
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


@Test func delayedShrinkIsNotSupersededByGlideSteps() {
    let h = Harness(config: "default_border pixel 0\n")
    h.wm.loaded.config.animationDuration = 150
    let app = h.desktop.launch("Ghostty")
    let left = h.desktop.open(app, "left")
    let right = h.desktop.open(app, "right")
    h.start()
    h.wait(1)
    h.run("focus left")
    h.run("split v")
    _ = h.desktop.open(app, "left2")
    h.wait(0.5)
    h.run("focus right")
    h.settle()
    #expect(h.desktop.frame(of: right) == rect(720, 0, 720, 900))
    #expect(h.desktop.frame(of: left).height == 450)

    h.desktop.accessibility.answerDelay = 0.04
    h.run("move left")
    h.wait(0.08)
    #expect(h.desktop.frame(of: right).height == 300)
    h.wait(0.6)
    #expect(h.wm.glides.isEmpty)
    #expect(h.desktop.frame(of: right).minX == 0)
    #expect(h.desktop.frame(of: right).height == 300)
    h.expectSound()
}

@Test func workspaceSwitchMidGlideCancelsGlideWithAndWithoutSpaces() {
    for usesSpaces in [true, false] {
        let h = Harness(config: "default_border pixel 0\n")
        if !usesSpaces { h.desktop.capabilities = glideNoSpaceCapabilities }
        h.wm.loaded.config.animationDuration = 150
        let appA = h.desktop.launch("Ghostty")
        let appB = h.desktop.launch("Safari")
        _ = h.desktop.open(appA, "left")
        let right = h.desktop.open(appB, "right")
        h.start()
        h.wait(1)

        h.run("move left")
        h.wait(0.03)
        #expect(!h.wm.glides.isEmpty)
        h.run("workspace 2")
        h.settle()
        #expect(h.wm.glides.isEmpty)
        #expect(h.wm.glideLink == nil)
        let parkedFrame = h.desktop.frame(of: right)
        h.wait(0.25)
        #expect(h.desktop.frame(of: right) == parkedFrame)
    }
}

@Test func switchingToAgentWorkspaceWithoutSpacesDoesNotGlideFromVirtualDisplay() throws {
    let h = Harness(config: "default_border pixel 0\n")
    h.desktop.capabilities = glideNoSpaceCapabilities
    h.desktop.supportsAgentDisplay = true
    h.wm.loaded.config.animationDuration = 150
    let terminal = h.desktop.launch("Ghostty")
    _ = h.desktop.open(terminal, "term")
    h.start()
    h.wait(1)

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let agentWindow = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    #expect(h.run("workspace agent"))
    h.settle()
    #expect(h.wm.glides.isEmpty)
    #expect(h.desktop.frame(of: agentWindow) == rect(0, 0, 1440, 900))
}

@Test func movingAcrossOutputsDoesNotGlide() {
    let displays = [
        FakeDesktop.Display(key: "left", frame: rect(0, 0, 1440, 900), spaces: [SpaceEntry(id: 1, kind: .user)], shown: 1),
        FakeDesktop.Display(key: "right", frame: rect(1440, 0, 1440, 900), spaces: [SpaceEntry(id: 2, kind: .user)], shown: 2),
    ]
    let h = Harness(config: "default_border pixel 0\n", displays: displays)
    h.desktop.capabilities = glideNoSpaceCapabilities
    h.wm.loaded.config.animationDuration = 150
    let app = h.desktop.launch("Ghostty")
    let window = h.desktop.open(app, "main")
    h.start()
    h.wait(1)

    h.run("move container to output right")
    h.settle()
    #expect(h.wm.glides.isEmpty)
    #expect(h.desktop.frame(of: window) == rect(1440, 0, 1440, 900))
}

@Test func titlebarDragDuringGlideCancelsGlideAndFollowsPointer() {
    let (h, _, right) = sideBySide(border: 2)
    h.run("move left")
    h.wait(0.03)
    #expect(h.wm.glides[right] != nil)
    let current = h.desktop.frame(of: right)
    let pressPoint = CGPoint(x: current.midX, y: current.minY + 10)
    h.desktop.isLeftMouseDown = true
    h.desktop.cursor = pressPoint
    h.wm.checkHold(pressedAt: pressPoint)

    let dragged = rect(current.minX + 80, 120, current.width, current.height)
    h.desktop.setFrame(right, dragged)
    h.settle()
    #expect(h.wm.glides[right] == nil)
    #expect(h.wm.records[right]?.isDragged == true)
    #expect(h.overlays.followed[right] == dragged)

    h.desktop.isLeftMouseDown = false
    h.wm.checkHold(releasedAt: CGPoint(x: dragged.midX, y: dragged.minY + 10))
    h.wait(0.4)
    #expect(h.wm.glides.isEmpty)
    h.expectSound()
}

@Test func pausingForPermissionCancelsActiveGlides() {
    let (h, _, _) = sideBySide()
    h.run("move left")
    h.wait(0.03)
    #expect(!h.wm.glides.isEmpty)
    h.wm.isPausedForPermission = true
    #expect(h.wm.glides.isEmpty)
    #expect(h.wm.glideLink == nil)
}

@Test func staleLandingWriteDoesNotKillNewGlideAfterRapidReversal() {
    let (h, _, right) = sideBySide()
    h.desktop.accessibility.frameCallbackDelay = 0.15
    h.run("move left")
    for _ in 0..<40 where h.wm.glides[right]?.isLanding != true {
        h.wait(1.0 / 60)
    }
    #expect(h.wm.glides[right]?.isLanding == true)

    h.run("move right")
    h.wait(0.02)
    h.run("move left")
    let activeGeneration = h.wm.glides[right]?.generation
    #expect(activeGeneration != nil)
    #expect(h.wm.glides[right]?.isLanding == false)

    h.wait(0.14)
    #expect(h.wm.glides[right]?.generation == activeGeneration)

    h.wait(0.5)
    #expect(h.wm.glides.isEmpty)
    #expect(h.desktop.frame(of: right) == rect(0, 0, 720, 900))
    h.expectSound()
}


@Test func joinCommandMergesWindowsInWindowManagerAndGlides() {
    let h = Harness(config: "default_border pixel 0\n")
    h.wm.loaded.config.animationDuration = 150
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    let c = h.desktop.open(app, "c")
    h.start()
    h.wait(1)
    h.run("focus left")
    h.run("join left")
    h.wait(0.45)
    #expect(h.wm.glides.isEmpty)
    #expect(h.desktop.frame(of: a) == rect(0, 0, 720, 450))
    #expect(h.desktop.frame(of: b) == rect(0, 450, 720, 450))
    #expect(h.desktop.frame(of: c) == rect(720, 0, 720, 900))
    h.expectSound()
}


@Test func fullscreenChangeMidGlideClearsFrameLedgerInFlight() {
    let (h, _, right) = sideBySide()
    h.run("move left")
    h.wait(0.03)
    #expect(h.wm.glides[right] != nil)
    h.desktop.enterNativeFullscreen(right)
    h.wm.scheduleCommit()
    h.settle()
    #expect(h.wm.glides[right] == nil)
    #expect(h.wm.ledger.sighted(right, at: rect(999, 999, 100, 100)) == .foreign)
}

@Test func clickWithDelayedGlideEchoDoesNotFalselyStartDrag() {
    let (h, _, right) = sideBySide()
    h.run("move left")
    h.wait(0.02)
    let earlyOrigin = h.desktop.frame(of: right)
    h.wait(0.08)
    #expect(h.wm.glides[right] != nil)
    let current = h.desktop.frame(of: right)
    let clickPoint = CGPoint(x: current.midX, y: current.midY)
    h.desktop.isLeftMouseDown = true
    h.desktop.cursor = clickPoint
    h.wm.checkHold(pressedAt: clickPoint)

    h.desktop.setFrame(right, earlyOrigin)
    h.settle()
    #expect(h.wm.glides[right] != nil)
    #expect(h.wm.records[right]?.isDragged == false)

    h.desktop.isLeftMouseDown = false
    h.wm.checkHold(releasedAt: clickPoint)
    h.wait(0.35)
    #expect(h.wm.glides.isEmpty)
    #expect(h.desktop.frame(of: right) == rect(0, 0, 720, 900))
}
