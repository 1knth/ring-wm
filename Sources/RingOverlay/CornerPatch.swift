import AppKit

struct CornerPatch: Equatable {
    static let overshoot: CGFloat = 3
    private static let sliceCount = 32

    let corner: RingCorner
    let windowRadius: CGFloat
    let roundedRadius: CGFloat
    let horizontalWidth: CGFloat
    let verticalWidth: CGFloat
    let scale: CGFloat

    struct Slice: Equatable {
        let direction: CGVector
        let start: CGFloat
        let mirrorLine: CGFloat

        var source: CGFloat { 2 * mirrorLine - start }
    }

    static func margin(roundedRadius: CGFloat) -> CGFloat {
        (roundedRadius * 0.3 + 2 * overshoot).rounded(.up)
    }

    var margin: CGFloat { Self.margin(roundedRadius: roundedRadius) }
    var side: CGFloat { margin + roundedRadius }

    var slices: [Slice] {
        let tuckedUnderRing = min(horizontalWidth, verticalWidth, 1)
        return (0...Self.sliceCount).map { index in
            let direction = direction(slice: index)
            return Slice(
                direction: direction,
                start: ringEdge(along: direction) - tuckedUnderRing,
                mirrorLine: windowEdge(along: direction) + Self.overshoot * (2 * direction.dx * direction.dy).squareRoot()
            )
        }
    }

    private func ringEdge(along direction: CGVector) -> CGFloat {
        1 / hypot(direction.dx / (roundedRadius + verticalWidth), direction.dy / (roundedRadius + horizontalWidth))
    }

    private func windowEdge(along direction: CGVector) -> CGFloat {
        let offset = roundedRadius - windowRadius
        if direction.dy * roundedRadius <= offset * direction.dx { return roundedRadius / direction.dx }
        if direction.dx * roundedRadius <= offset * direction.dy { return roundedRadius / direction.dy }
        let projection = offset * (direction.dx + direction.dy)
        return projection + (projection * projection - 2 * offset * offset + windowRadius * windowRadius).squareRoot()
    }

    var mesh: BackdropMesh {
        var mesh = BackdropMesh()
        addMirroredBackground(to: &mesh)
        addOutline(to: &mesh)
        mesh.captureWholeLayer()
        return mesh
    }

    private func addMirroredBackground(to mesh: inout BackdropMesh) {
        let slices = slices
        for (first, second) in zip(slices, slices.dropFirst())
        where first.start < first.mirrorLine && second.start < second.mirrorLine {
            mesh.addFace([
                vertex(from: point(first.direction, distance: first.source), to: point(first.direction, distance: first.start)),
                vertex(from: point(first.direction, distance: first.mirrorLine), to: point(first.direction, distance: first.mirrorLine)),
                vertex(from: point(second.direction, distance: second.mirrorLine), to: point(second.direction, distance: second.mirrorLine)),
                vertex(from: point(second.direction, distance: second.source), to: point(second.direction, distance: second.start)),
            ])
        }
    }

    private func addOutline(to mesh: inout BackdropMesh) {
        let outside = -1.5 / scale
        let inside = 3 / scale
        for index in 0..<Self.sliceCount {
            let edge = index < Self.sliceCount / 2 ? RingEdge.left : .top
            let first = direction(slice: index)
            let second = direction(slice: index + 1)
            mesh.addFace([
                outlineVertex(depth: outside, copiedFrom: edge, to: first),
                outlineVertex(depth: outside, copiedFrom: edge, to: second),
                outlineVertex(depth: inside, copiedFrom: edge, to: second),
                outlineVertex(depth: inside, copiedFrom: edge, to: first),
            ])
        }
    }

    private func outlineVertex(depth: CGFloat, copiedFrom edge: RingEdge, to direction: CGVector) -> BackdropMesh.Vertex {
        let pastCurve = roundedRadius - 0.5
        let source = edge == .left ? CGPoint(x: depth, y: pastCurve) : CGPoint(x: pastCurve, y: depth)
        return vertex(from: source, to: point(direction, distance: roundedRadius - depth))
    }

    private func direction(slice: Int) -> CGVector {
        let angle = CGFloat(slice) / CGFloat(Self.sliceCount) * .pi / 2
        return CGVector(dx: cos(angle), dy: sin(angle))
    }

    private func point(_ direction: CGVector, distance: CGFloat) -> CGPoint {
        CGPoint(x: roundedRadius - distance * direction.dx, y: roundedRadius - distance * direction.dy)
    }

    private func vertex(from source: CGPoint, to destination: CGPoint) -> BackdropMesh.Vertex {
        BackdropMesh.Vertex(from: unitPoint(source), to: unitPoint(destination))
    }

    private func unitPoint(_ point: CGPoint) -> CGPoint {
        let x = (margin + point.x) / side
        let y = (margin + point.y) / side
        return CGPoint(x: corner.verticalEdge == .left ? x : 1 - x, y: corner.horizontalEdge == .top ? y : 1 - y)
    }
}

struct BackdropMesh {
    struct Vertex {
        var from: CGPoint
        var to: CGPoint
        var depth: CGFloat = 0
    }

    struct Face {
        var corners: (UInt32, UInt32, UInt32, UInt32)
        var smoothing: (Float, Float, Float, Float) = (0, 0, 0, 0)
    }

    private(set) var vertices: [Vertex] = []
    private(set) var faces: [Face] = []

    mutating func addFace(_ corners: [Vertex]) {
        let first = UInt32(vertices.count)
        vertices += corners
        faces.append(Face(corners: (first, first + 1, first + 2, first + 3)))
    }

    mutating func captureWholeLayer() {
        let speck: CGFloat = 0.005
        for origin in [0, 1 - speck] {
            addFace([(0, 0), (speck, 0), (speck, speck), (0, speck)].map { x, y in
                let point = CGPoint(x: origin + x, y: origin + y)
                return Vertex(from: point, to: point)
            })
        }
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

    var transform: NSObject? {
        guard let transformClass = Self.transformClass, let makeTransform = Self.makeTransform else { return nil }
        let transform = makeTransform(transformClass, Self.makeSelector, vertices.count, vertices, faces.count, faces, "none")
        transform?.setValue(0, forKey: "subdivisionSteps")
        return transform
    }
}

final class CornerPatchView: NSView {
    private static let backdropClass = NSClassFromString("CABackdropLayer") as? CALayer.Type

    static var isSupported: Bool { backdropClass != nil && BackdropMesh.isSupported }

    var patch: CornerPatch? {
        didSet {
            guard patch != oldValue else { return }
            isHidden = patch == nil
            layer?.rasterizationScale = patch?.scale ?? 1
            layer?.setValue(patch?.mesh.transform, forKey: "meshTransform")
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
