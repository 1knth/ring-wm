import AppKit

/// How a tab's title sits in its rect. Marks go on the opposite side, as in i3: after a left or
/// centred title, before a right-aligned one.
public enum TitleAlignment: Hashable, Sendable {
    case left
    case center
    case right
}

/// The colours of one tab, already chosen by the application for the tab's state.
public struct TabColors: Hashable, Sendable {
    /// The 1-point line around the tab.
    public var border: OverlayColor
    public var background: OverlayColor
    public var text: OverlayColor

    public init(border: OverlayColor, background: OverlayColor, text: OverlayColor) {
        self.border = border
        self.background = background
        self.text = text
    }
}

/// The state of a tab. It is carried for accessibility only: the application expresses it
/// through the colours it chooses, so a change of state alone redraws nothing.
public struct TabState: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let focused = TabState(rawValue: 1 << 0)
    public static let urgent = TabState(rawValue: 1 << 1)
}

/// One tab of a title bar: the title of one container.
public struct TitleBarTab: Hashable, Sendable {
    /// A stable identifier the application chooses, reported back by mouse events.
    public var id: Int
    /// The tab's rect in global points, top-left origin; normally within its bar's frame.
    public var frame: CGRect
    public var title: String
    /// Marks shown as `[mark]` next to the title. Marks starting with an underscore are hidden,
    /// as i3 hides them.
    public var marks: [String]
    public var colors: TabColors
    public var alignment: TitleAlignment
    public var state: TabState

    public init(
        id: Int,
        frame: CGRect,
        title: String,
        marks: [String] = [],
        colors: TabColors,
        alignment: TitleAlignment = .left,
        state: TabState = []
    ) {
        self.id = id
        self.frame = frame
        self.title = title
        self.marks = marks
        self.colors = colors
        self.alignment = alignment
        self.state = state
    }
}

/// One title bar: a row of tabs for a tabbed container, a column for a stacked one, or the
/// single title of a window with a normal border. The overlay draws the rects it is given.
public struct TitleBarSpec: Hashable, Sendable {
    /// A stable identifier the application chooses.
    public var id: Int
    /// The bar's rect in global points, top-left origin. Tabs are clipped to it.
    public var frame: CGRect
    /// The window the bar is stacked against. A bar whose window the window server does not
    /// know is kept but not shown.
    public var windowNumber: CGWindowID
    /// Whether the bar sits directly above or below that window.
    public var stacking: StackingOrder
    /// The tabs in drawing order; where they overlap, a later tab is on top.
    public var tabs: [TitleBarTab]
    /// Whether the bar's window is on screen. The bar of one that is not keeps the panel it has, moved and
    /// redrawn but never reordered, and gets none if it has none: its window is on a Space that is out of
    /// sight, and a bar that was put up while it was on screen is there with it.
    public var isOnScreen: Bool

    public init(
        id: Int,
        frame: CGRect,
        windowNumber: CGWindowID,
        stacking: StackingOrder = .above,
        tabs: [TitleBarTab],
        isOnScreen: Bool = true
    ) {
        self.id = id
        self.frame = frame
        self.windowNumber = windowNumber
        self.stacking = stacking
        self.tabs = tabs
        self.isOnScreen = isOnScreen
    }
}

/// The font titles are drawn in.
public struct TitleFont: Hashable, Sendable {
    /// A font family name. `nil`, `"system"`, `"system-ui"`, `"sans"` and `"sans-serif"` mean the
    /// system font, `"monospace"` and `"mono"` the monospaced system font, and `"serif"` the
    /// serif system font. A family that is not installed falls back to the system font.
    public var family: String?
    /// The size in points; anything that is not a positive number means 11.
    public var size: CGFloat

    public init(family: String? = nil, size: CGFloat = 11) {
        self.family = family
        self.size = size
    }

    /// The system font at 11 points.
    public static let system = TitleFont()

    var resolvedSize: CGFloat {
        size.isFinite && size > 0 ? min(size, 256) : 11
    }

    /// The font to draw with.
    @MainActor
    func resolve() -> NSFont {
        let size = resolvedSize
        let system = NSFont.systemFont(ofSize: size)
        let family = self.family?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch family.lowercased() {
        case "", "system", "system-ui", "sans", "sans-serif":
            return system
        case "monospace", "mono":
            return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        case "serif":
            guard let descriptor = system.fontDescriptor.withDesign(.serif) else { return system }
            return NSFont(descriptor: descriptor, size: size) ?? system
        default:
            return NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size)
                ?? NSFont(name: family, size: size)
                ?? system
        }
    }
}

/// How title bars look apart from their colours.
public struct TitleBarStyle: Hashable, Sendable {
    public var font: TitleFont
    /// The width of the line around each tab, in points.
    public var borderWidth: CGFloat
    /// The space between a tab's border and its text, and between the title and the marks.
    public var horizontalPadding: CGFloat

    public init(font: TitleFont = .system, borderWidth: CGFloat = 1, horizontalPadding: CGFloat = 4) {
        self.font = font
        self.borderWidth = borderWidth
        self.horizontalPadding = horizontalPadding
    }
}

/// A mouse button.
public enum MouseButton: Hashable, Sendable {
    case left
    case middle
    case right
    /// Another button, by AppKit's button number (3 and up).
    case other(Int)

    init(buttonNumber: Int) {
        switch buttonNumber {
        case 0: self = .left
        case 1: self = .right
        case 2: self = .middle
        default: self = .other(buttonNumber)
        }
    }
}

/// One discrete scroll step. `up` is scrolling towards the top of a document, whatever the
/// natural scrolling setting; i3 focuses the previous tab on it.
public enum ScrollDirection: Hashable, Sendable {
    case up
    case down
    case left
    case right
}

/// The stages of dragging a tab.
public enum DragPhase: Hashable, Sendable {
    /// The left button moved further than the drag threshold from where it went down.
    case began
    case changed
    /// The button was released.
    case ended
    /// The drag stopped without a release reaching the overlay.
    case cancelled
}

/// A mouse button went down on a title bar.
public struct TitleBarClick: Equatable, Sendable {
    public var barID: Int
    /// The tab under the mouse; nil between tabs.
    public var tabID: Int?
    public var button: MouseButton
    /// Where, in global points, top-left origin.
    public var location: CGPoint
    /// The modifier keys held, device-independent flags only.
    public var modifiers: NSEvent.ModifierFlags
    public var clickCount: Int

    public init(barID: Int, tabID: Int?, button: MouseButton, location: CGPoint, modifiers: NSEvent.ModifierFlags, clickCount: Int) {
        self.barID = barID
        self.tabID = tabID
        self.button = button
        self.location = location
        self.modifiers = modifiers
        self.clickCount = clickCount
    }
}

/// The scroll wheel or trackpad moved one step over a title bar.
public struct TitleBarScroll: Equatable, Sendable {
    public var barID: Int
    /// The tab under the mouse; nil between tabs.
    public var tabID: Int?
    public var direction: ScrollDirection
    /// Where, in global points, top-left origin.
    public var location: CGPoint
    /// The modifier keys held, device-independent flags only.
    public var modifiers: NSEvent.ModifierFlags

    public init(barID: Int, tabID: Int?, direction: ScrollDirection, location: CGPoint, modifiers: NSEvent.ModifierFlags) {
        self.barID = barID
        self.tabID = tabID
        self.direction = direction
        self.location = location
        self.modifiers = modifiers
    }
}

/// A tab is being dragged with the left button.
public struct TitleBarDrag: Equatable, Sendable {
    /// The bar and tab the drag started on.
    public var barID: Int
    public var tabID: Int?
    /// Where the mouse is, in global points, top-left origin.
    public var location: CGPoint
    public var phase: DragPhase

    public init(barID: Int, tabID: Int?, location: CGPoint, phase: DragPhase) {
        self.barID = barID
        self.tabID = tabID
        self.location = location
        self.phase = phase
    }
}
