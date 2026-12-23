import AppKit

/// The view itself draws nothing, so a ring costs backing store only for its corner tiles; the
/// strips are layer background colours. Tiles redraw only when what they show changes, and
/// AppKit redraws them at the new backing scale when the panel moves to another display.
final class RingView: NSView {
    private let patches: [CornerPatchView]
    private let tiles: [CornerTileView]
    private let strips: [StripView]

    override init(frame frameRect: NSRect) {
        patches = RingCorner.allCases.map { _ in CornerPatchView() }
        tiles = RingCorner.allCases.map { _ in CornerTileView() }
        strips = RingEdge.allCases.map { _ in StripView() }
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        autoresizesSubviews = false
        for view in patches { addSubview(view) }
        for view in strips { addSubview(view) }
        for view in tiles { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    /// Rings never take the mouse; the panel ignores mouse events as well.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The frames of the strips, for tests.
    var stripFrames: [CGRect] { strips.map(\.frame) }
    var visiblePatches: [CornerPatch] { patches.filter { !$0.isHidden }.compactMap(\.patch) }

    /// Lays the ring out and returns how many corner tiles have to be drawn again.
    @discardableResult
    func apply(_ layout: RingLayout, colors: EdgeColors) -> Int {
        let partition = layout.partition
        var redrawn = 0
        for corner in RingCorner.allCases {
            let patch = layout.patch(corner)
            patches[corner.rawValue].patch = patch
            if let patch { patches[corner.rawValue].frame = layout.rect(of: patch) }
            let tile = tiles[corner.rawValue]
            let piece = layout.piece(corner, colors: colors, partition)
            tile.frame = layout.tileRect(corner, partition)
            tile.isHidden = !piece.isVisible
            if piece.isVisible, tile.piece != piece {
                tile.piece = piece
                redrawn += 1
            }
        }
        for edge in RingEdge.allCases {
            let strip = strips[edge.rawValue]
            let rect = layout.stripRect(edge, partition)
            strip.frame = rect
            strip.isHidden = !(rect.width > 0 && rect.height > 0)
            strip.color = colors[edge]
        }
        return redrawn
    }
}

/// One corner of a ring, drawn from its `CornerPiece`.
final class CornerTileView: NSView {
    var piece: CornerPiece? {
        didSet {
            if piece != oldValue { needsDisplay = true }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // Moving the tile keeps its drawing; only a new piece (or a new backing scale) redraws it.
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let piece, let context = NSGraphicsContext.current?.cgContext else { return }
        piece.draw(in: context)
    }
}

/// A straight run of a ring: a solid colour without any backing store.
final class StripView: NSView {
    var color: OverlayColor = .clear {
        didSet {
            if color != oldValue { needsDisplay = true }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateLayer() {
        layer?.backgroundColor = color.cgColor
    }
}
