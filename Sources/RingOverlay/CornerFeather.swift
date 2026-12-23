import AppKit
import QuartzCore

struct CornerFeather: Equatable {
    private static let sliceCount = 32

    let corner: RingCorner
    let radius: CGFloat
    let side: CGFloat
    let scale: CGFloat

    var innerRadius: CGFloat { max(0, radius - 3.6) }

    var maskPath: CGPath {
        let cx = corner.verticalEdge == .left ? radius : side - radius
        let cy = corner.horizontalEdge == .top ? radius : side - radius
        let startAngle: CGFloat
        let endAngle: CGFloat
        switch corner {
        case .topLeft:
            startAngle = .pi
            endAngle = 1.5 * .pi
        case .topRight:
            startAngle = 1.5 * .pi
            endAngle = 2 * .pi
        case .bottomRight:
            startAngle = 0
            endAngle = 0.5 * .pi
        case .bottomLeft:
            startAngle = 0.5 * .pi
            endAngle = .pi
        }
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: cx, y: cy), radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        path.addArc(center: CGPoint(x: cx, y: cy), radius: innerRadius, startAngle: endAngle, endAngle: startAngle, clockwise: true)
        path.closeSubpath()
        return path
    }

    var meshTransform: NSObject? {
        guard let makeTransform = Self.makeTransform, let transformClass = Self.transformClass else { return nil }
        var vertices: [Vertex] = []
        var faces: [Face] = []
        let sourceRadius = max(0, radius - 2.6)
        let destOuter = radius + 0.5
        for index in 0...Self.sliceCount {
            let angle = CGFloat(index) / CGFloat(Self.sliceCount) * .pi / 2
            let dx = cos(angle)
            let dy = sin(angle)
            let innerPoint = unitPoint(x: radius - innerRadius * dx, y: radius - innerRadius * dy)
            let sourcePoint = unitPoint(x: radius - sourceRadius * dx, y: radius - sourceRadius * dy)
            let destPoint = unitPoint(x: radius - destOuter * dx, y: radius - destOuter * dy)
            vertices.append(Vertex(from: innerPoint, to: innerPoint))
            vertices.append(Vertex(from: sourcePoint, to: destPoint))
        }
        for index in 0..<Self.sliceCount {
            let base = UInt32(index * 2)
            faces.append(Face(corners: (base, base + 1, base + 3, base + 2)))
        }
        let edgeInset = 0.5 / scale
        let rimDepth = min(1.5, radius * 0.25)
        let pastCurve = radius + 1.5
        if corner.horizontalEdge == .top, rimDepth > edgeInset, pastCurve <= side - 0.5 {
            let startSlice = Self.sliceCount / 3
            let span = CGFloat(Self.sliceCount - startSlice)
            let baseVertex = UInt32(vertices.count)
            for index in startSlice...Self.sliceCount {
                let angle = CGFloat(index) / CGFloat(Self.sliceCount) * .pi / 2
                let t = CGFloat(index - startSlice) / span
                let smooth = t * t * (3 - 2 * t)
                let srcY = rimDepth - smooth * (rimDepth - edgeInset)
                let srcOut = unitPoint(x: pastCurve, y: srcY)
                let srcIn = unitPoint(x: pastCurve, y: rimDepth)
                let dx = cos(angle)
                let dy = sin(angle)
                let dstIn = unitPoint(x: radius - (radius - rimDepth) * dx, y: radius - (radius - rimDepth) * dy)
                let dstEdge = unitPoint(x: radius - radius * dx, y: radius - radius * dy)
                let dstSkirt = unitPoint(x: radius - destOuter * dx, y: radius - destOuter * dy)
                vertices.append(Vertex(from: srcIn, to: dstIn))
                vertices.append(Vertex(from: srcOut, to: dstEdge))
                vertices.append(Vertex(from: srcOut, to: dstSkirt))
            }
            for step in 0..<(Self.sliceCount - startSlice) {
                let col0 = baseVertex + UInt32(step * 3)
                let col1 = col0 + 3
                faces.append(Face(corners: (col0, col0 + 1, col1 + 1, col1)))
                faces.append(Face(corners: (col0 + 1, col0 + 2, col1 + 2, col1 + 1)))
            }
        }
        let speck: CGFloat = 0.005
        for origin in [0, 1 - speck] {
            let base = UInt32(vertices.count)
            for (x, y) in [(0, 0), (speck, 0), (speck, speck), (0, speck)] {
                let point = CGPoint(x: origin + x, y: origin + y)
                vertices.append(Vertex(from: point, to: point))
            }
            faces.append(Face(corners: (base, base + 1, base + 2, base + 3)))
        }
        let transform = makeTransform(transformClass, Self.makeSelector, vertices.count, vertices, faces.count, faces, "none")
        transform?.setValue(0, forKey: "subdivisionSteps")
        return transform
    }

    private func unitPoint(x: CGFloat, y: CGFloat) -> CGPoint {
        let ux = x / side
        let uy = y / side
        return CGPoint(
            x: corner.verticalEdge == .left ? ux : 1 - ux,
            y: corner.horizontalEdge == .top ? uy : 1 - uy
        )
    }

    private struct Vertex {
        var from: CGPoint
        var to: CGPoint
        var depth: CGFloat = 0
    }

    private struct Face {
        var corners: (UInt32, UInt32, UInt32, UInt32)
        var smoothing: (Float, Float, Float, Float) = (0, 0, 0, 0)
    }

    private typealias MakeTransform = @convention(c) (
        AnyClass, Selector, Int, UnsafeRawPointer, Int, UnsafeRawPointer, NSString
    ) -> NSObject?

    private static let transformClass: AnyClass? = NSClassFromString("CAMutableMeshTransform")
    private static let makeSelector = NSSelectorFromString(
        "meshTransformWithVertexCount:vertices:faceCount:faces:depthNormalization:"
    )
    private static let makeTransform: MakeTransform? = {
        guard let transformClass, let method = class_getClassMethod(transformClass, makeSelector) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: MakeTransform.self)
    }()

    static var isSupported: Bool { makeTransform != nil }
}

final class CornerFeatherView: NSView {
    private static let backdropClass = NSClassFromString("CABackdropLayer") as? CALayer.Type
    private let maskLayer = CAShapeLayer()

    static var isSupported: Bool { backdropClass != nil && CornerFeather.isSupported }

    var feather: CornerFeather? {
        didSet {
            guard feather != oldValue else { return }
            isHidden = feather == nil
            guard let feather else {
                layer?.setValue(nil, forKey: "meshTransform")
                layer?.mask = nil
                return
            }
            layer?.rasterizationScale = feather.scale
            layer?.setValue(feather.meshTransform, forKey: "meshTransform")
            maskLayer.frame = CGRect(origin: .zero, size: CGSize(width: feather.side, height: feather.side))
            maskLayer.contentsScale = feather.scale
            maskLayer.path = feather.maskPath
            maskLayer.fillColor = NSColor.black.cgColor
            layer?.mask = maskLayer
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func makeBackingLayer() -> CALayer {
        guard let backdropClass = Self.backdropClass else { return CALayer() }
        let layer = backdropClass.init()
        layer.setValue(1, forKey: "scale")
        layer.setValue(true, forKey: "windowServerAware")
        return layer
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
