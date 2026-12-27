import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

struct AgentCursorPath: Equatable {
    let start: CGPoint
    let control: CGPoint
    let end: CGPoint
    let duration: TimeInterval
    let bounds: CGRect

    static func duration(for distance: CGFloat) -> TimeInterval {
        guard distance >= 2 else { return 0 }
        return min(0.42, max(0.14, 0.14 + 0.00032 * Double(distance)))
    }

    static func initialPosition(for target: CGPoint, in bounds: CGRect) -> CGPoint {
        let offsetX: CGFloat = 58
        let offsetY: CGFloat = 55
        guard bounds.width > 0, bounds.height > 0 else {
            return CGPoint(x: target.x + offsetX, y: target.y + offsetY)
        }
        let dx = target.x + offsetX <= bounds.maxX - 8 ? offsetX : -offsetX
        let dy = target.y + offsetY <= bounds.maxY - 8 ? offsetY : -offsetY
        return clamp(CGPoint(x: target.x + dx, y: target.y + dy), to: bounds)
    }

    static func make(from start: CGPoint, to end: CGPoint, in bounds: CGRect, curveSign: CGFloat = 1) -> AgentCursorPath {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let distance = hypot(dx, dy)
        let duration = Self.duration(for: distance)
        let mid = CGPoint(x: (start.x + end.x) * 0.5, y: (start.y + end.y) * 0.5)
        guard distance >= 2 else {
            return AgentCursorPath(start: start, control: mid, end: end, duration: 0, bounds: bounds)
        }
        let sign: CGFloat = curveSign < 0 ? -1 : 1
        let offset = min(26, distance * 0.08) * sign
        let rawControl = CGPoint(x: mid.x + (-dy / distance) * offset,
                                 y: mid.y + (dx / distance) * offset)
        return AgentCursorPath(start: start, control: clamp(rawControl, to: bounds), end: end, duration: duration, bounds: bounds)
    }

    static func linear(from start: CGPoint, to end: CGPoint, in bounds: CGRect) -> AgentCursorPath {
        let distance = hypot(end.x - start.x, end.y - start.y)
        let mid = CGPoint(x: (start.x + end.x) * 0.5, y: (start.y + end.y) * 0.5)
        return AgentCursorPath(start: start, control: mid, end: end, duration: Self.duration(for: distance), bounds: bounds)
    }

    static func ease(_ t: Double) -> Double {
        if t <= 0 { return 0 }
        if t >= 1 { return 1 }
        let p1x = 0.32
        let p2x = 0.14
        func sampleX(_ u: Double) -> Double {
            let inv = 1 - u
            return 3 * inv * inv * u * p1x + 3 * inv * u * u * p2x + u * u * u
        }
        func sampleDX(_ u: Double) -> Double {
            let inv = 1 - u
            return 3 * inv * inv * p1x + 6 * inv * u * (p2x - p1x) + 3 * u * u * (1 - p2x)
        }
        var low = 0.0
        var high = 1.0
        var u = t
        for _ in 0..<8 {
            let x = sampleX(u) - t
            if abs(x) < 1e-6 { break }
            if x < 0 { low = u } else { high = u }
            let dx = sampleDX(u)
            if dx > 1e-6 {
                let next = u - x / dx
                u = (next > low && next < high) ? next : (low + high) * 0.5
            } else {
                u = (low + high) * 0.5
            }
        }
        return u * u * (3 - 2 * u)
    }

    static func clamp(_ point: CGPoint, to bounds: CGRect) -> CGPoint {
        guard bounds.width > 0, bounds.height > 0 else { return point }
        return CGPoint(x: min(bounds.maxX, max(bounds.minX, point.x)),
                       y: min(bounds.maxY, max(bounds.minY, point.y)))
    }

    func position(at progress: Double) -> CGPoint {
        if progress <= 0 { return start }
        if progress >= 1 { return end }
        let u = CGFloat(Self.ease(progress))
        let inv = 1 - u
        let x = inv * inv * start.x + 2 * inv * u * control.x + u * u * end.x
        let y = inv * inv * start.y + 2 * inv * u * control.y + u * u * end.y
        return Self.clamp(CGPoint(x: x, y: y), to: bounds)
    }
}

struct ClickRipple: Equatable {
    let point: CGPoint
    let startedAt: TimeInterval
}

struct RenderedRipple: Equatable {
    let point: CGPoint
    let radius: CGFloat
    let opacity: CGFloat
}

struct AgentCursorVisualState: Equatable {
    static let pressedScale: CGFloat = 0.86
    static let pressDownDuration: TimeInterval = 0.035
    static let pressUpDuration: TimeInterval = 0.085
    static let rippleDuration: TimeInterval = 0.22

    var position: CGPoint?
    private(set) var isPressed = false
    private var scaleStart: CGFloat = 1
    private var scaleChangedAt: TimeInterval = 0
    private(set) var ripples: [ClickRipple] = []

    mutating func apply(_ update: AgentCursorUpdate, at now: TimeInterval) {
        ripples.removeAll { now - $0.startedAt >= Self.rippleDuration }
        switch update {
        case .move(let point):
            position = point
        case .press(let point, let ripple):
            position = point
            scaleStart = scale(at: now)
            isPressed = true
            scaleChangedAt = now
            if ripple {
                ripples.append(ClickRipple(point: point, startedAt: now))
            }
        case .release(let point):
            position = point
            scaleStart = scale(at: now)
            isPressed = false
            scaleChangedAt = now
        }
    }

    func scale(at now: TimeInterval) -> CGFloat {
        let target: CGFloat = isPressed ? Self.pressedScale : 1
        let duration = isPressed ? Self.pressDownDuration : Self.pressUpDuration
        let elapsed = now - scaleChangedAt
        if elapsed <= 0 { return scaleStart }
        if elapsed >= duration { return target }
        let t = CGFloat(elapsed / duration)
        let eased = 1 - (1 - t) * (1 - t)
        return scaleStart + (target - scaleStart) * eased
    }

    func activeRipples(at now: TimeInterval) -> [RenderedRipple] {
        ripples.compactMap { ripple in
            let elapsed = now - ripple.startedAt
            guard elapsed >= 0, elapsed < Self.rippleDuration else { return nil }
            let progress = elapsed / Self.rippleDuration
            let eased = 1 - pow(1 - progress, 3)
            let radius = CGFloat(4 + 18 * eased)
            let opacity = CGFloat((1 - progress) * (1 - progress))
            return RenderedRipple(point: ripple.point, radius: radius, opacity: opacity)
        }
    }
}

enum AgentCursorRenderer {
    static func draw(in context: CGContext,
                     pixelSize: CGSize,
                     contentOrigin: CGPoint = .zero,
                     scale: CGFloat,
                     state: AgentCursorVisualState,
                     now: TimeInterval) {
        context.saveGState()
        context.translateBy(x: 0, y: pixelSize.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: contentOrigin.x, y: contentOrigin.y)

        for ripple in state.activeRipples(at: now) {
            let cx = ripple.point.x * scale
            let cy = ripple.point.y * scale
            let r = ripple.radius * scale
            let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
            context.setFillColor(CGColor(red: 0.25, green: 0.55, blue: 1.0, alpha: 0.16 * ripple.opacity))
            context.fillEllipse(in: rect)
            context.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.22 * ripple.opacity))
            context.setLineWidth(3.0 * scale)
            context.strokeEllipse(in: rect)
            context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.82 * ripple.opacity))
            context.setLineWidth(1.5 * scale)
            context.strokeEllipse(in: rect)
        }

        if let point = state.position {
            let pressScale = state.scale(at: now)
            context.translateBy(x: point.x * scale, y: point.y * scale)
            context.scaleBy(x: scale * pressScale, y: scale * pressScale)
            let arrow = arrowPath()
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -1.5 * scale),
                              blur: 2.5 * scale,
                              color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.34))
            context.addPath(arrow)
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.setLineWidth(2.4)
            context.setLineJoin(.round)
            context.setLineCap(.round)
            context.drawPath(using: .fillStroke)
            context.restoreGState()
            context.addPath(arrow)
            context.setFillColor(CGColor(red: 0.05, green: 0.05, blue: 0.05, alpha: 1))
            context.fillPath()
        }

        context.restoreGState()
    }

    private static func arrowPath() -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 0, y: 16.5))
        path.addLine(to: CGPoint(x: 4.2, y: 12.8))
        path.addLine(to: CGPoint(x: 6.9, y: 18.6))
        path.addLine(to: CGPoint(x: 9.3, y: 17.5))
        path.addLine(to: CGPoint(x: 6.7, y: 11.9))
        path.addLine(to: CGPoint(x: 11.8, y: 11.9))
        path.closeSubpath()
        return path
    }
}

struct AgentFrameClock: Equatable {
    static let timescale: Int32 = 60

    private(set) var startTime: CFTimeInterval?
    private(set) var lastWrittenFrameIndex: Int64 = -1

    var hasWrittenFrames: Bool { lastWrittenFrameIndex >= 0 }

    func nextFrameIndex(at now: CFTimeInterval) -> Int64 {
        guard let startTime else { return 0 }
        let target = Int64(((now - startTime) * Double(Self.timescale)).rounded())
        return max(lastWrittenFrameIndex + 1, target)
    }

    mutating func recordFrame(_ index: Int64, at now: CFTimeInterval) {
        if startTime == nil { startTime = now }
        lastWrittenFrameIndex = index
    }
}

final class AgentRecorder: NSObject, SCStreamDelegate, SCStreamOutput {
    private enum State {
        case starting
        case running
        case stopping
        case finished
    }

    private struct CapturedFrame {
        enum Content {
            case pixelBuffer(CVPixelBuffer)
            case cgImage(CGImage)
        }

        let content: Content
        let contentOrigin: CGPoint
        let pixelScale: CGFloat
    }

    private struct SetupError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    let showsCursor: Bool
    let closed = DispatchSemaphore(value: 0)

    private let queue = DispatchQueue(label: "com.knth.ring.agent-recorder", qos: .userInitiated)
    private let outputURL: URL
    private let width: Int
    private let height: Int
    private let scale: CGFloat
    private let colorSpace: CGColorSpace
    private let filter: SCContentFilter
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor

    private var stream: SCStream?
    private var state: State = .starting
    private var streamStarted = false
    private var startCaptureInFlight = false
    private var pendingStopAfterStartCapture: (() -> Void)?
    private var latestFrame: CapturedFrame?
    private var cursorState = AgentCursorVisualState()
    private var frameClock = AgentFrameClock()
    private var frameTimer: DispatchSourceTimer?
    private var fallbackTimer: DispatchSourceTimer?
    private var startCompletion: ((String?) -> Void)?
    private var stopCompletions: [(String?) -> Void] = []
    private var onEnded: ((String?) -> Void)?

    init(filter: SCContentFilter, outputURL: URL, cursor: Bool, onEnded: @escaping (String?) -> Void) throws {
        self.showsCursor = cursor
        self.outputURL = outputURL
        self.filter = filter
        self.onEnded = onEnded
        self.scale = max(CGFloat(filter.pointPixelScale), 1)
        self.width = max(2, Int((filter.contentRect.width * self.scale).rounded()) & ~1)
        self.height = max(2, Int((filter.contentRect.height * self.scale).rounded()) & ~1)
        self.colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        try Self.prepareOutputURL(outputURL)

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        let pixels = Double(self.width * self.height)
        let bitRate = Int(min(16_000_000, max(10_000_000, pixels * 3.5)))
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: self.width,
            AVVideoHeightKey: self.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoExpectedSourceFrameRateKey: 60,
                AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = true
        let bufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: self.width,
            kCVPixelBufferHeightKey as String: self.height,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                           sourcePixelBufferAttributes: bufferAttributes)
        guard writer.canAdd(input) else {
            throw SetupError(message: "cannot add video input for \(outputURL.path)")
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw SetupError(message: writer.error?.localizedDescription ?? "cannot write \(outputURL.path)")
        }
        writer.startSession(atSourceTime: .zero)

        self.writer = writer
        self.input = input
        self.adaptor = adaptor
        super.init()
    }

    static func prepareOutputURL(_ outputURL: URL) throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: outputURL.path, isDirectory: &isDir) else { return }
        if isDir.boolValue {
            throw SetupError(message: "\(outputURL.path) is a directory")
        }
        try FileManager.default.removeItem(at: outputURL)
    }

    func start(completion: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion("recording stopped") }
                return
            }
            guard self.state == .starting else {
                DispatchQueue.main.async { completion("recording stopped") }
                return
            }
            self.startCompletion = completion
            let configuration = self.streamConfiguration()
            let stream = SCStream(filter: self.filter, configuration: configuration, delegate: self)
            do {
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue)
            } catch {
                self.finishOnQueue(error: error.localizedDescription)
                return
            }
            self.stream = stream
            self.startCaptureInFlight = true
            stream.startCapture { [weak self] error in
                guard let self else {
                    if error == nil { stream.stopCapture { _ in } }
                    return
                }
                self.queue.async {
                    self.startCaptureInFlight = false
                    if let error {
                        if let pending = self.pendingStopAfterStartCapture {
                            self.pendingStopAfterStartCapture = nil
                            pending()
                        } else {
                            self.finishOnQueue(error: error.localizedDescription)
                        }
                        return
                    }
                    guard self.state == .starting else {
                        stream.stopCapture { _ in
                            self.queue.async {
                                let pending = self.pendingStopAfterStartCapture
                                self.pendingStopAfterStartCapture = nil
                                pending?()
                            }
                        }
                        return
                    }
                    self.streamStarted = true
                    if self.latestFrame != nil {
                        self.beginWritingLoopOnQueue()
                    } else {
                        self.armFirstFrameFallbackOnQueue()
                    }
                }
            }
        }
    }

    func updateCursor(_ update: AgentCursorUpdate) {
        guard showsCursor else { return }
        let now = ProcessInfo.processInfo.systemUptime
        queue.async { [weak self] in
            self?.cursorState.apply(update, at: now)
        }
    }

    func stop(completion: @escaping (String?) -> Void) {
        queue.async {
            switch self.state {
            case .running:
                self.stopCompletions.append(completion)
                self.finishOnQueue(error: nil)
            case .starting:
                self.stopCompletions.append(completion)
                self.finishOnQueue(error: "recording stopped", clearStopError: true)
            case .stopping:
                self.stopCompletions.append(completion)
            case .finished:
                DispatchQueue.main.async { completion("window is not being recorded") }
            }
        }
    }

    func stopForShutdown() {
        queue.async {
            let starting = self.state == .starting
            self.finishOnQueue(error: starting ? "recording stopped" : nil, clearStopError: starting)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard state == .starting || state == .running else { return }
        guard type == .screen, CMSampleBufferIsValid(sampleBuffer) else { return }
        let attachment = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
        if let rawStatus = attachment?[.status] as? Int,
           let status = SCFrameStatus(rawValue: rawStatus),
           status != .complete {
            return
        }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var contentOrigin = CGPoint.zero
        var pixelScale = scale
        if let attachment {
            let displayScale = (attachment[.scaleFactor] as? NSNumber)
                .map { CGFloat($0.doubleValue) }
                .flatMap { $0 > 0 ? $0 : nil } ?? scale
            let contentScale = (attachment[.contentScale] as? NSNumber)
                .map { CGFloat($0.doubleValue) }
                .flatMap { $0 > 0 ? $0 : nil } ?? 1
            pixelScale = contentScale * displayScale
            if let dict = attachment[.contentRect] as? NSDictionary,
               let contentRect = CGRect(dictionaryRepresentation: dict as CFDictionary),
               contentRect.width > 0, contentRect.height > 0 {
                contentOrigin = CGPoint(x: contentRect.origin.x * displayScale,
                                        y: contentRect.origin.y * displayScale)
            }
        }
        latestFrame = CapturedFrame(content: .pixelBuffer(pixelBuffer),
                                    contentOrigin: contentOrigin,
                                    pixelScale: pixelScale)
        if state == .starting && streamStarted {
            beginWritingLoopOnQueue()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [weak self] in
            self?.finishOnQueue(error: error.localizedDescription)
        }
    }

    private func streamConfiguration() -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.queueDepth = 8
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        configuration.ignoreGlobalClipSingleWindow = true
        return configuration
    }

    private func armFirstFrameFallbackOnQueue() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self, self.state == .starting else { return }
            self.fallbackTimer?.cancel()
            self.fallbackTimer = nil
            if self.latestFrame != nil {
                self.beginWritingLoopOnQueue()
                return
            }
            let configuration = self.streamConfiguration()
            SCScreenshotManager.captureImage(contentFilter: self.filter, configuration: configuration) { [weak self] image, error in
                guard let self else { return }
                self.queue.async {
                    guard self.state == .starting else { return }
                    if self.latestFrame == nil {
                        guard let image else {
                            self.finishOnQueue(error: error?.localizedDescription ?? "window could not be captured")
                            return
                        }
                        self.latestFrame = CapturedFrame(content: .cgImage(image),
                                                         contentOrigin: .zero,
                                                         pixelScale: self.scale)
                    }
                    self.beginWritingLoopOnQueue()
                }
            }
        }
        fallbackTimer = timer
        timer.resume()
    }

    private func beginWritingLoopOnQueue() {
        guard state == .starting else { return }
        fallbackTimer?.cancel()
        fallbackTimer = nil
        state = .running
        writeFrameOnQueue()
        guard state == .running else { return }

        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        let interval = DispatchTimeInterval.nanoseconds(16_666_667)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .nanoseconds(1_000_000))
        timer.setEventHandler { [weak self] in
            self?.writeFrameOnQueue()
        }
        frameTimer = timer
        timer.resume()

        let reply = startCompletion
        startCompletion = nil
        if let reply {
            DispatchQueue.main.async { reply(nil) }
        }
    }

    private func writeFrameOnQueue() {
        guard state == .running, let frame = latestFrame else { return }
        if writer.status == .failed {
            finishOnQueue(error: writer.error?.localizedDescription ?? "recording failed")
            return
        }
        guard input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else { return }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
              let destination = buffer else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard copyFrame(frame, into: destination, now: now) else { return }
        let nextIndex = frameClock.nextFrameIndex(at: now)
        let presentationTime = CMTime(value: nextIndex, timescale: AgentFrameClock.timescale)
        if adaptor.append(destination, withPresentationTime: presentationTime) {
            frameClock.recordFrame(nextIndex, at: now)
        } else if writer.status == .failed {
            finishOnQueue(error: writer.error?.localizedDescription ?? "recording failed")
        }
    }

    private func copyFrame(_ frame: CapturedFrame, into destination: CVPixelBuffer, now: CFTimeInterval) -> Bool {
        CVPixelBufferLockBaseAddress(destination, [])
        defer { CVPixelBufferUnlockBaseAddress(destination, []) }
        guard let dstBase = CVPixelBufferGetBaseAddress(destination) else { return false }
        let dstBytesPerRow = CVPixelBufferGetBytesPerRow(destination)
        let dstWidth = CVPixelBufferGetWidth(destination)
        let dstHeight = CVPixelBufferGetHeight(destination)
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        func makeContext(_ base: UnsafeMutableRawPointer, _ w: Int, _ h: Int, _ bpr: Int) -> CGContext? {
            CGContext(data: base, width: w, height: h, bitsPerComponent: 8,
                      bytesPerRow: bpr, space: colorSpace, bitmapInfo: bitmapInfo)
        }
        let dstRect = CGRect(x: 0, y: 0, width: dstWidth, height: dstHeight)
        var drawOrigin = frame.contentOrigin
        var drawScale = frame.pixelScale

        switch frame.content {
        case .pixelBuffer(let source):
            CVPixelBufferLockBaseAddress(source, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
            guard let srcBase = CVPixelBufferGetBaseAddress(source) else { return false }
            let srcWidth = CVPixelBufferGetWidth(source)
            let srcHeight = CVPixelBufferGetHeight(source)
            let srcBytesPerRow = CVPixelBufferGetBytesPerRow(source)
            if srcWidth == dstWidth && srcHeight == dstHeight
                && CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA {
                if srcBytesPerRow == dstBytesPerRow {
                    memcpy(dstBase, srcBase, dstBytesPerRow * dstHeight)
                } else {
                    let rowBytes = min(srcBytesPerRow, dstBytesPerRow)
                    for row in 0..<dstHeight {
                        memcpy(dstBase.advanced(by: row * dstBytesPerRow),
                               srcBase.advanced(by: row * srcBytesPerRow),
                               rowBytes)
                    }
                }
            } else {
                guard let image = makeContext(srcBase, srcWidth, srcHeight, srcBytesPerRow)?.makeImage(),
                      let dstContext = makeContext(dstBase, dstWidth, dstHeight, dstBytesPerRow) else {
                    return false
                }
                dstContext.clear(dstRect)
                dstContext.draw(image, in: dstRect)
                if srcWidth > 0, srcHeight > 0 {
                    let sx = CGFloat(dstWidth) / CGFloat(srcWidth)
                    let sy = CGFloat(dstHeight) / CGFloat(srcHeight)
                    drawOrigin = CGPoint(x: drawOrigin.x * sx, y: drawOrigin.y * sy)
                    drawScale *= min(sx, sy)
                }
            }
        case .cgImage(let image):
            guard let dstContext = makeContext(dstBase, dstWidth, dstHeight, dstBytesPerRow) else { return false }
            dstContext.clear(dstRect)
            dstContext.draw(image, in: dstRect)
        }

        if showsCursor, cursorState.position != nil || !cursorState.ripples.isEmpty,
           let dstContext = makeContext(dstBase, dstWidth, dstHeight, dstBytesPerRow) {
            AgentCursorRenderer.draw(in: dstContext,
                                     pixelSize: CGSize(width: dstWidth, height: dstHeight),
                                     contentOrigin: drawOrigin,
                                     scale: drawScale,
                                     state: cursorState,
                                     now: now)
        }
        return true
    }

    private func finishOnQueue(error: String?, clearStopError: Bool = false) {
        guard state != .stopping && state != .finished else { return }
        state = .stopping
        frameTimer?.cancel()
        frameTimer = nil
        fallbackTimer?.cancel()
        fallbackTimer = nil
        let activeStream = stream
        stream = nil

        let finalizeWriter = {
            if !self.frameClock.hasWrittenFrames {
                self.writer.cancelWriting()
                try? FileManager.default.removeItem(at: self.outputURL)
                let finalError = error ?? (!self.stopCompletions.isEmpty ? "no frames were recorded" : nil)
                self.completeFinishOnQueue(error: finalError, stopError: clearStopError ? nil : finalError)
                return
            }
            guard self.writer.status == .writing else {
                let writerError = self.writer.status == .failed ? self.writer.error?.localizedDescription : nil
                let finalError = error ?? writerError
                self.completeFinishOnQueue(error: finalError, stopError: clearStopError ? nil : finalError)
                return
            }
            self.input.markAsFinished()
            self.writer.finishWriting {
                self.queue.async {
                    let writerError = self.writer.status == .failed ? self.writer.error?.localizedDescription : nil
                    let finalError = error ?? writerError
                    self.completeFinishOnQueue(error: finalError, stopError: clearStopError ? nil : finalError)
                }
            }
        }

        if startCaptureInFlight {
            pendingStopAfterStartCapture = finalizeWriter
        } else if let activeStream, streamStarted {
            activeStream.stopCapture { _ in
                self.queue.async(execute: finalizeWriter)
            }
        } else {
            finalizeWriter()
        }
    }

    private func completeFinishOnQueue(error: String?, stopError: String?) {
        guard state != .finished else { return }
        state = .finished
        latestFrame = nil
        let startReply = startCompletion
        startCompletion = nil
        let stopReplies = stopCompletions
        stopCompletions.removeAll()
        let ended = onEnded
        onEnded = nil
        closed.signal()
        DispatchQueue.main.async {
            ended?(error)
            startReply?(error)
            for reply in stopReplies { reply(stopError) }
        }
    }
}
