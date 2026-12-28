import CoreGraphics
import Foundation
import Testing
@testable import RingApp

@Test func cursorPathScalesDurationWithDistance() {
    #expect(AgentCursorPath.duration(for: 0) == 0)
    #expect(AgentCursorPath.duration(for: 1.9) == 0)
    #expect(abs(AgentCursorPath.duration(for: 2) - 0.14064) < 1e-6)
    #expect(abs(AgentCursorPath.duration(for: 250) - 0.22) < 1e-6)
    #expect(AgentCursorPath.duration(for: 2000) == 0.42)
}

@Test func cursorPathHitsExactEndpointsAndCurvesWithinBounds() {
    let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
    let start = CGPoint(x: 100, y: 200)
    let end = CGPoint(x: 500, y: 200)

    let positive = AgentCursorPath.make(from: start, to: end, in: bounds, curveSign: 1)
    let negative = AgentCursorPath.make(from: start, to: end, in: bounds, curveSign: -1)

    #expect(positive.position(at: -0.5) == start)
    #expect(positive.position(at: 0) == start)
    #expect(positive.position(at: 1) == end)
    #expect(positive.position(at: 1.5) == end)

    let midPos = positive.position(at: 0.4)
    let midNeg = negative.position(at: 0.4)
    #expect(midPos.y > start.y)
    #expect(midNeg.y < start.y)
    #expect(abs((midPos.y - start.y) + (midNeg.y - start.y)) < 1e-4)

    let edgeBounds = CGRect(x: 0, y: 0, width: 300, height: 200)
    let nearTop = AgentCursorPath.make(from: CGPoint(x: 10, y: 2), to: CGPoint(x: 290, y: 2), in: edgeBounds, curveSign: -1)
    for step in 0...30 {
        let point = nearTop.position(at: Double(step) / 30.0)
        #expect(point.x >= edgeBounds.minX && point.x <= edgeBounds.maxX)
        #expect(point.y >= edgeBounds.minY && point.y <= edgeBounds.maxY)
    }
}

@Test func cursorEaseIsMonotonicWithSmoothDeceleration() {
    #expect(AgentCursorPath.ease(-0.1) == 0)
    #expect(AgentCursorPath.ease(0) == 0)
    #expect(AgentCursorPath.ease(1) == 1)
    #expect(AgentCursorPath.ease(1.1) == 1)

    var previous = 0.0
    for step in 1...20 {
        let value = AgentCursorPath.ease(Double(step) / 20.0)
        #expect(value > previous)
        previous = value
    }

    #expect(AgentCursorPath.ease(0.5) > 0.5)
    let midGain = AgentCursorPath.ease(0.5) - AgentCursorPath.ease(0.3)
    let endGain = AgentCursorPath.ease(1.0) - AgentCursorPath.ease(0.8)
    #expect(midGain > endGain)
}

@Test func cursorInitialPositionOffsetsSoftlyInsideBounds() {
    let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
    let centerTarget = CGPoint(x: 400, y: 300)
    let initial = AgentCursorPath.initialPosition(for: centerTarget, in: bounds)
    let distance = hypot(initial.x - centerTarget.x, initial.y - centerTarget.y)
    #expect(distance > 70 && distance < 90)
    #expect(bounds.contains(initial))

    let cornerTarget = CGPoint(x: 795, y: 595)
    let cornerInitial = AgentCursorPath.initialPosition(for: cornerTarget, in: bounds)
    #expect(cornerInitial.x >= bounds.minX && cornerInitial.x <= bounds.maxX)
    #expect(cornerInitial.y >= bounds.minY && cornerInitial.y <= bounds.maxY)
    #expect(hypot(cornerInitial.x - cornerTarget.x, cornerInitial.y - cornerTarget.y) > 70)
}

@Test func cursorVisualStatePulsesScaleAndExpandsRipples() {
    var state = AgentCursorVisualState()
    let target = CGPoint(x: 120, y: 80)

    #expect(state.scale(at: 10) == 1)
    #expect(state.activeRipples(at: 10).isEmpty)

    state.apply(.press(target, ripple: true), at: 10.0)
    #expect(state.position == target)
    #expect(state.isPressed)
    #expect(state.scale(at: 10.0) == 1)
    #expect(state.scale(at: 10.015) < 1 && state.scale(at: 10.015) > AgentCursorVisualState.pressedScale)
    #expect(abs(state.scale(at: 10.035) - AgentCursorVisualState.pressedScale) < 1e-6)

    let earlyRipples = state.activeRipples(at: 10.05)
    let lateRipples = state.activeRipples(at: 10.16)
    #expect(earlyRipples.count == 1)
    #expect(lateRipples.count == 1)
    #expect(lateRipples[0].radius > earlyRipples[0].radius)
    #expect(lateRipples[0].opacity < earlyRipples[0].opacity)
    #expect(state.activeRipples(at: 10.22).isEmpty)

    state.apply(.release(target), at: 10.035)
    #expect(!state.isPressed)
    #expect(abs(state.scale(at: 10.035) - AgentCursorVisualState.pressedScale) < 1e-6)
    #expect(state.scale(at: 10.075) > AgentCursorVisualState.pressedScale && state.scale(at: 10.075) < 1)
    #expect(abs(state.scale(at: 10.12) - 1) < 1e-6)
}

@Test func cursorRendererDrawsArrowAndRippleIntoBitmapContext() throws {
    let width = 128
    let height = 128
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    var state = AgentCursorVisualState()
    state.apply(.press(CGPoint(x: 32, y: 32), ripple: true), at: 5.0)

    let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
        guard let context = CGContext(data: raw.baseAddress, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: colorSpace, bitmapInfo: bitmapInfo) else { return false }
        AgentCursorRenderer.draw(in: context,
                                 pixelSize: CGSize(width: width, height: height),
                                 scale: 2,
                                 state: state,
                                 now: 5.03)
        return true
    }

    #expect(drawn)
    let nonZeroBytes = bytes.filter { $0 != 0 }.count
    #expect(nonZeroBytes > 100)
}

@Test func prepareOutputURLRejectsDirectoryWithoutDeletingContents() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ring-recorder-test-\(UUID().uuidString)")
    let sentinel = dir.appendingPathComponent("keep.txt")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data("important".utf8).write(to: sentinel)

    var thrown: Error?
    do {
        try AgentRecorder.prepareOutputURL(dir)
    } catch {
        thrown = error
    }

    let message = try #require(thrown?.localizedDescription)
    #expect(message.contains("is a directory"))
    #expect(FileManager.default.fileExists(atPath: dir.path))
    #expect(try Data(contentsOf: sentinel) == Data("important".utf8))

    try AgentRecorder.prepareOutputURL(sentinel)
    #expect(!FileManager.default.fileExists(atPath: sentinel.path))
}

@Test func cursorRendererMapsIntoShiftedAndScaledContentRect() {
    let width = 256
    let height = 256
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    var state = AgentCursorVisualState()
    state.apply(.move(CGPoint(x: 100, y: 50)), at: 1.0)

    let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
        guard let context = CGContext(data: raw.baseAddress, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: colorSpace, bitmapInfo: bitmapInfo) else { return false }
        AgentCursorRenderer.draw(in: context,
                                 pixelSize: CGSize(width: width, height: height),
                                 contentOrigin: CGPoint(x: 40, y: 60),
                                 scale: 1,
                                 state: state,
                                 now: 1.0)
        return true
    }

    #expect(drawn)
    func hasInkNear(x: Int, y: Int) -> Bool {
        for py in max(0, y - 4)...min(height - 1, y + 18) {
            for px in max(0, x - 4)...min(width - 1, x + 14) {
                let offset = (py * width + px) * 4
                if bytes[offset + 3] != 0 { return true }
            }
        }
        return false
    }

    #expect(hasInkNear(x: 140, y: 110))
    #expect(!hasInkNear(x: 100, y: 50))
    #expect(!hasInkNear(x: 200, y: 100))
}

@Test func frameClockReflectsElapsedWallClockTimeAndStaysStrictlyMonotonic() {
    var clock = AgentFrameClock()
    #expect(!clock.hasWrittenFrames)
    #expect(clock.startTime == nil)
    #expect(clock.lastWrittenFrameIndex == -1)

    let first = clock.nextFrameIndex(at: 100.0)
    #expect(first == 0)
    #expect(!clock.hasWrittenFrames)

    clock.recordFrame(first, at: 100.0)
    #expect(clock.hasWrittenFrames)
    #expect(clock.startTime == 100.0)
    #expect(clock.lastWrittenFrameIndex == 0)

    let second = clock.nextFrameIndex(at: 100.0 + 1.0 / 60.0)
    #expect(second == 1)
    clock.recordFrame(second, at: 100.0 + 1.0 / 60.0)

    let afterDrop = clock.nextFrameIndex(at: 100.0 + 0.1)
    #expect(afterDrop == 6)
    clock.recordFrame(afterDrop, at: 100.0 + 0.1)

    let afterHalfSecond = clock.nextFrameIndex(at: 100.0 + 0.5)
    #expect(afterHalfSecond == 30)
    clock.recordFrame(afterHalfSecond, at: 100.0 + 0.5)

    let earlyJitter = clock.nextFrameIndex(at: 100.0 + 0.505)
    #expect(earlyJitter == 31)
    clock.recordFrame(earlyJitter, at: 100.0 + 0.505)

    let sameInstant = clock.nextFrameIndex(at: 100.0 + 0.505)
    #expect(sameInstant == 32)
    clock.recordFrame(sameInstant, at: 100.0 + 0.505)
}

@Test func recordingStartCompletionRunsWhenOnEndedDropsSlotFirstAndDoesNotLeak() {
    let server = SkyLightServer(scheduler: VirtualScheduler())
    weak var weakSlot: RecordingSlot?
    var endedCount = 0
    var startProblems: [String?] = []
    var onEnded: ((String?) -> Void)?
    var startCompletion: ((String?) -> Void)?

    do {
        let slot = RecordingSlot(showsCursor: true) { startProblems.append($0) }
        weakSlot = slot
        server.startRecording(42, slot: slot, onEnded: { endedCount += 1 }) { ended, started in
            onEnded = ended
            startCompletion = started
        }
    }

    #expect(server.isRecording(42))
    #expect(weakSlot != nil)

    do {
        let ended = onEnded
        onEnded = nil
        let startReply = startCompletion
        startCompletion = nil

        ended?("recording stopped")
        #expect(endedCount == 1)
        #expect(!server.isRecording(42))
        #expect(weakSlot != nil)

        startReply?("recording stopped")
    }

    #expect(startProblems == ["recording stopped"])
    #expect(weakSlot == nil)

    var successEndedCount = 0
    var successStartProblems: [String?] = []
    weak var weakRunningSlot: RecordingSlot?

    do {
        let slot = RecordingSlot(showsCursor: true) { successStartProblems.append($0) }
        weakRunningSlot = slot
        server.startRecording(43, slot: slot, onEnded: { successEndedCount += 1 }) { ended, started in
            onEnded = ended
            startCompletion = started
        }
    }

    do {
        let startReply = startCompletion
        startCompletion = nil
        startReply?(nil)
    }

    #expect(successStartProblems == [nil])
    #expect(server.isRecording(43))
    #expect(server.isRecordingWithCursor(43))
    #expect(weakRunningSlot != nil)

    do {
        let ended = onEnded
        onEnded = nil
        ended?(nil)
    }

    #expect(successEndedCount == 1)
    #expect(!server.isRecording(43))
    #expect(weakRunningSlot == nil)
}
