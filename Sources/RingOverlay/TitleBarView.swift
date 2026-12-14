import AppKit

/// The content of a title bar panel: draws all of the bar's tabs and forwards mouse events to
/// the overlay that owns it.
final class TitleBarView: NSView {
    /// A tab in the view's own coordinates: points, top-left origin.
    struct Tab: Equatable {
        var id: Int
        var frame: CGRect
        var title: String
        var marks: [String]
        var colors: TabColors
        var alignment: TitleAlignment
        var state: TabState

        init(_ tab: TitleBarTab, offset: CGPoint) {
            id = tab.id
            frame = tab.frame.translated(dx: -offset.x, dy: -offset.y)
            title = tab.title
            marks = tab.marks
            colors = tab.colors
            alignment = tab.alignment
            state = tab.state
        }

        /// Whether two tabs draw the same; the state is not drawn.
        func drawsSame(as other: Tab) -> Bool {
            var other = other
            other.state = state
            return self == other
        }
    }

    /// What the view draws: the bar's rect, to which tabs are clipped, and the tabs.
    struct Content: Equatable {
        var bar: CGRect
        var tabs: [Tab]

        func drawsSame(as other: Content) -> Bool {
            bar == other.bar && tabs.count == other.tabs.count
                && zip(tabs, other.tabs).allSatisfy { $0.drawsSame(as: $1) }
        }
    }

    weak var owner: TitleBarOverlay?
    /// The bar the view currently shows.
    var barID = 0
    private(set) var content = Content(bar: .zero, tabs: [])
    private(set) var font: NSFont
    private(set) var style: TitleBarStyle
    private var accessibilityTabs: [NSAccessibilityElement]?
    /// How many times the view asked to be drawn again because what it shows changed.
    private(set) var redrawRequests = 0

    init(font: NSFont, style: TitleBarStyle) {
        self.font = font
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    /// Sets what the view shows and returns whether it has to be drawn again.
    @discardableResult
    func setContent(_ content: Content) -> Bool {
        let redraw = !content.drawsSame(as: self.content)
        if content != self.content {
            self.content = content
            accessibilityTabs = nil
        }
        if redraw { requestRedraw() }
        return redraw
    }

    /// Marks the whole view for drawing.
    func requestRedraw() {
        redrawRequests += 1
        needsDisplay = true
    }

    /// Sets the font and style and returns whether the view has to be drawn again.
    @discardableResult
    func setAppearance(font: NSFont, style: TitleBarStyle) -> Bool {
        guard font != self.font || style != self.style else { return false }
        self.font = font
        self.style = style
        requestRedraw()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = window?.backingScaleFactor ?? 2
        Self.draw(content, font: font, style: style, scale: scale, in: context)
    }

    /// Draws a bar into a context with a top-left origin, y growing downwards, in points.
    static func draw(_ content: Content, font: NSFont, style: TitleBarStyle, scale: CGFloat, in context: CGContext) {
        guard content.bar.isPlaceable else { return }
        let renderer = TabRenderer(font: font, style: style, scale: scale)
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: content.bar)
        for tab in content.tabs {
            renderer.draw(tab, in: context)
        }
    }

    /// The tab at a point in the view's coordinates; where tabs overlap, the one drawn on top.
    static func tabID(at point: CGPoint, in tabs: [Tab], bar: CGRect) -> Int? {
        guard bar.contains(point) else { return nil }
        return tabs.last { $0.frame.isPlaceable && $0.frame.contains(point) }?.id
    }

    func tabID(at point: CGPoint) -> Int? {
        Self.tabID(at: point, in: content.tabs, bar: content.bar)
    }

    // MARK: - Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        owner?.mouseDown(event, button: .left, in: self)
    }

    override func rightMouseDown(with event: NSEvent) {
        owner?.mouseDown(event, button: .right, in: self)
    }

    override func otherMouseDown(with event: NSEvent) {
        owner?.mouseDown(event, button: MouseButton(buttonNumber: event.buttonNumber), in: self)
    }

    override func scrollWheel(with event: NSEvent) {
        owner?.scrollWheel(event, in: self)
    }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .tabGroup }

    override func accessibilityChildren() -> [Any]? {
        if let accessibilityTabs { return accessibilityTabs }
        let elements = content.tabs.map { tab in
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(.radioButton)
            element.setAccessibilityParent(self)
            element.setAccessibilityFrameInParentSpace(tab.frame)
            let marks = TitleText.marksLabel(tab.marks)
            element.setAccessibilityLabel(marks.isEmpty ? tab.title : "\(tab.title) \(marks)")
            element.setAccessibilityValue(tab.state.contains(.focused) ? 1 : 0)
            if tab.state.contains(.urgent) {
                element.setAccessibilityHelp("Urgent")
            }
            return element
        }
        accessibilityTabs = elements
        return elements
    }
}
