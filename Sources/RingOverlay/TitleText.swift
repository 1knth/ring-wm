import AppKit
import CoreText

/// Fitting titles and marks into tabs. Everything here is pure; widths come from a measuring
/// function so that the rules can be tested without fonts.
enum TitleText {
    static let ellipsis = "\u{2026}"

    /// The marks as i3 shows them, `[a][b]`, leaving out marks that start with an underscore.
    static func marksLabel(_ marks: [String]) -> String {
        marks
            .filter { !$0.isEmpty && !$0.hasPrefix("_") }
            .map { "[\(singleLine($0))]" }
            .joined()
    }

    /// The text with line breaks, tabs and other control characters replaced by spaces, so that
    /// it draws on one line.
    static func singleLine(_ text: String) -> String {
        guard text.contains(where: breaksLine) else { return text }
        return String(text.map { breaksLine($0) ? " " : $0 })
    }

    private static func breaksLine(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: true
            default: false
            }
        }
    }

    /// The text cut at the end to fit `width`, with an ellipsis after the longest prefix of whole
    /// characters that fits; the text itself when it fits, and empty when not even the ellipsis
    /// fits.
    static func truncate(_ text: String, toWidth width: CGFloat, measure: (String) -> CGFloat) -> String {
        guard width > 0, !text.isEmpty else { return "" }
        if measure(text) <= width { return text }
        let characters = Array(text)
        var low = 0
        var high = characters.count - 1
        var best = ""
        while low <= high {
            let middle = (low + high) / 2
            let prefix = String(characters[0..<middle])
            let candidate = String(prefix.reversed().drop(while: \.isWhitespace).reversed()) + ellipsis
            if measure(candidate) <= width {
                best = candidate
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        return best
    }

    /// One run of text placed in a tab, `x` measured from the start of the text area.
    struct Run: Equatable {
        var text: String
        var x: CGFloat
        var width: CGFloat
    }

    /// Where a tab's title and marks go within a text area of `width` points.
    struct Layout: Equatable {
        var title: Run?
        var marks: Run?
    }

    /// Lays out a tab's text like i3: the marks sit at the side opposite the title's alignment and
    /// are kept whole while they fit; the title takes the rest of the width, separated from the
    /// marks by `gap`, and is truncated first.
    static func layout(
        title: String,
        marks: [String],
        alignment: TitleAlignment,
        width: CGFloat,
        gap: CGFloat,
        measure: (String) -> CGFloat
    ) -> Layout {
        guard width.isFinite, width > 0 else { return Layout() }
        let gap = gap.isFinite ? max(gap, 0) : 0
        var layout = Layout()
        var titleStart: CGFloat = 0
        var titleEnd = width
        let label = marksLabel(marks)
        if !label.isEmpty {
            let text = truncate(label, toWidth: width, measure: measure)
            if !text.isEmpty {
                let marksWidth = min(measure(text), width)
                if alignment == .right {
                    layout.marks = Run(text: text, x: 0, width: marksWidth)
                    titleStart = marksWidth + gap
                } else {
                    layout.marks = Run(text: text, x: width - marksWidth, width: marksWidth)
                    titleEnd = width - marksWidth - gap
                }
            }
        }
        let space = titleEnd - titleStart
        let titleText = truncate(singleLine(title), toWidth: space, measure: measure)
        if !titleText.isEmpty {
            let titleWidth = min(measure(titleText), space)
            let x = switch alignment {
            case .left: titleStart
            case .center: titleStart + (space - titleWidth) / 2
            case .right: titleEnd - titleWidth
            }
            layout.title = Run(text: titleText, x: x, width: titleWidth)
        }
        return layout
    }
}

/// Draws tabs: flat rectangles with a border line, a background and a vertically centred title.
struct TabRenderer {
    let font: NSFont
    let style: TitleBarStyle
    /// Device pixels per point, for keeping edges and baselines on the pixel grid.
    let scale: CGFloat

    init(font: NSFont, style: TitleBarStyle, scale: CGFloat) {
        self.font = font
        self.style = style
        self.scale = PixelGrid.sanitized(scale)
    }

    /// The typographic width of `text` in the renderer's font.
    func measure(_ text: String) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return CGFloat(CTLineGetTypographicBounds(line(text), nil, nil, nil))
    }

    private func line(_ text: String) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    /// Draws one tab into a context whose user space has a top-left origin, y growing downwards
    /// and points as units. Tabs with an empty, negative or non-finite rect are skipped.
    func draw(_ tab: TitleBarView.Tab, in context: CGContext) {
        guard tab.frame.isPlaceable else { return }
        let rect = PixelGrid.snap(tab.frame, scale: scale)
        guard rect.width > 0, rect.height > 0 else { return }
        context.setFillColor(tab.colors.border.cgColor)
        context.fill(rect)
        let border = PixelGrid.snapLength(style.borderWidth, scale: scale)
        let inner = rect.insetBy(dx: border, dy: border)
        guard inner.width > 0, inner.height > 0 else { return }
        context.setFillColor(tab.colors.background.cgColor)
        context.fill(inner)
        let padding = style.horizontalPadding.isFinite ? max(style.horizontalPadding, 0) : 0
        let textArea = inner.insetBy(dx: padding, dy: 0)
        guard textArea.width > 0 else { return }
        let layout = TitleText.layout(
            title: tab.title,
            marks: tab.marks,
            alignment: tab.alignment,
            width: textArea.width,
            gap: padding,
            measure: measure
        )
        guard layout.title != nil || layout.marks != nil else { return }
        let ascent = CTFontGetAscent(font as CTFont)
        let descent = CTFontGetDescent(font as CTFont)
        let baseline = PixelGrid.snap(inner.midY + (ascent - descent) / 2, scale: scale)
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: inner)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.setFillColor(tab.colors.text.cgColor)
        for run in [layout.title, layout.marks].compactMap({ $0 }) {
            context.textPosition = CGPoint(x: PixelGrid.snap(textArea.minX + run.x, scale: scale), y: baseline)
            CTLineDraw(line(run.text), context)
        }
    }
}
