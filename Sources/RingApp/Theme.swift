import CoreGraphics
import RingModel
import RingRender

struct ThemeColors: Equatable {
    var indicator: RGBA
    var childBorder: RGBA
}

struct Theme: Equatable {
    var focused = ThemeColors(indicator: .hex(0x2e9ef4), childBorder: .hex(0x285577))
    var focusedInactive = ThemeColors(indicator: .hex(0x484e50), childBorder: .hex(0x5f676a))
    var unfocused = ThemeColors(indicator: .hex(0x292d2e), childBorder: .hex(0x222222))
    var urgent = ThemeColors(indicator: .hex(0x900000), childBorder: .hex(0x900000))

    func colors(for colorClass: RingRender.ColorClass) -> ThemeColors {
        switch colorClass {
        case .focused: return focused
        case .focusedInactive: return focusedInactive
        case .unfocused: return unfocused
        case .urgent: return urgent
        }
    }
}

extension RGBA {
    static func hex(_ value: UInt32) -> RGBA {
        RGBA(red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255,
             blue: Double(value & 0xff) / 255, alpha: 1)
    }
}

enum Drawings {
    static func borders(_ result: RenderResult, theme: Theme, radius: (WindowID) -> CGFloat) -> [BorderDrawing] {
        drawings(result.borders, isOnScreen: true, theme: theme, radius: radius)
    }

    static func stagedBorders(_ result: RenderResult, theme: Theme, radius: (WindowID) -> CGFloat) -> [BorderDrawing] {
        drawings(result.stagedBorders, isOnScreen: false, theme: theme, radius: radius)
    }

    private static func drawings(_ borders: [WindowBorder], isOnScreen: Bool, theme: Theme,
                                 radius: (WindowID) -> CGFloat) -> [BorderDrawing] {
        borders.map { border in
            let colors = theme.colors(for: border.colorClass)
            let widths = border.widths
            let frame = CGRect(x: border.rect.minX + CGFloat(widths.left), y: border.rect.minY + CGFloat(widths.top),
                               width: border.rect.width - CGFloat(widths.left + widths.right),
                               height: border.rect.height - CGFloat(widths.top + widths.bottom))
            let indicator = border.indicator
            return BorderDrawing(
                window: border.window, frame: frame,
                widths: [CGFloat(widths.top), CGFloat(widths.right), CGFloat(widths.bottom), CGFloat(widths.left)],
                colors: [
                    indicator == .top ? colors.indicator : colors.childBorder,
                    indicator == .right ? colors.indicator : colors.childBorder,
                    indicator == .bottom ? colors.indicator : colors.childBorder,
                    indicator == .left ? colors.indicator : colors.childBorder,
                ],
                radius: radius(border.window), isOnScreen: isOnScreen
            )
        }
    }
}
