import CoreGraphics
import RingModel
import RingRender

// From the layout pass's result to what is drawn: i3's `client.*` colours applied to the borders and title
// bars the pass asked for.

/// One `client.<class>` line of the config.
struct ThemeColors: Equatable {
    /// The line around a title.
    var border: RGBA
    /// A title's background.
    var background: RGBA
    var text: RGBA
    /// The border edge where the next window opens.
    var indicator: RGBA
    /// The border around the window.
    var childBorder: RGBA
}

struct Theme: Equatable {
    var focused = ThemeColors(border: .hex(0x4c7899), background: .hex(0x285577), text: .hex(0xffffff),
                               indicator: .hex(0x2e9ef4), childBorder: .hex(0x285577))
    var focusedInactive = ThemeColors(border: .hex(0x333333), background: .hex(0x5f676a), text: .hex(0xffffff),
                                       indicator: .hex(0x484e50), childBorder: .hex(0x5f676a))
    var unfocused = ThemeColors(border: .hex(0x333333), background: .hex(0x222222), text: .hex(0x888888),
                                 indicator: .hex(0x292d2e), childBorder: .hex(0x222222))
    var urgent = ThemeColors(border: .hex(0x2f343a), background: .hex(0x900000), text: .hex(0xffffff),
                              indicator: .hex(0x900000), childBorder: .hex(0x900000))
    /// `client.focused_tab_title`. i3 only uses it when the config sets it; without it the tab of a container
    /// that holds the focused window is drawn as focused inactive.
    var focusedTabTitle: ThemeColors?
    var font = "monospace"
    var fontSize: CGFloat = 8
    var titleAlign = TabDrawing.Alignment.left

    func colors(for colorClass: RingRender.ColorClass) -> ThemeColors {
        switch colorClass {
        case .focused: return focused
        case .focusedInactive: return focusedInactive
        case .focusedTabTitle: return focusedTabTitle ?? focusedInactive
        case .unfocused: return unfocused
        case .urgent: return urgent
        }
    }
}

extension RGBA {
    /// `0xrrggbb`, opaque.
    static func hex(_ value: UInt32) -> RGBA {
        RGBA(red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255,
             blue: Double(value & 0xff) / 255, alpha: 1)
    }
}

enum Drawings {
    /// The border rings for a layout. `radius` gives a window's corner radius.
    static func borders(_ result: RenderResult, theme: Theme, radius: (WindowID) -> CGFloat) -> [BorderDrawing] {
        drawings(result.borders, isOnScreen: true, theme: theme, radius: radius)
    }

    /// The rings of windows on workspaces that are not shown, as they will be when they are.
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

    /// The title bars for a layout. A bar is stacked just above a window it belongs to, so that it keeps that
    /// window's place among the others: its own window for a window's title bar, the window showing in the
    /// container for tabs.
    static func titleBars(_ result: RenderResult, theme: Theme) -> [TitleBarDrawing] {
        drawings(result.titleBars, isOnScreen: true, in: result, theme: theme)
    }

    /// The title bars of workspaces that are not shown, as they will be when they are.
    static func stagedTitleBars(_ result: RenderResult, theme: Theme) -> [TitleBarDrawing] {
        drawings(result.stagedTitleBars, isOnScreen: false, in: result, theme: theme)
    }

    private static func drawings(_ bars: [TitleBar], isOnScreen: Bool, in result: RenderResult, theme: Theme) -> [TitleBarDrawing] {
        bars.map { bar in
            let tabs = bar.tabs.map { tab -> TabDrawing in
                let colors = theme.colors(for: tab.colorClass)
                return TabDrawing(con: tab.con, rect: tab.rect, title: tab.title, marks: tab.marks, border: colors.border,
                                  background: colors.background, text: colors.text, alignment: theme.titleAlign)
            }
            return TitleBarDrawing(con: bar.con, rect: bar.rect, above: anchor(for: bar, in: result, isOnScreen: isOnScreen),
                                   tabs: tabs, isOnScreen: isOnScreen,
                                   window: bar.kind == .window ? bar.tabs.first?.window : nil)
        }
    }

    /// The window a title bar goes with: the tab that is showing when the tabs are windows, otherwise the
    /// window right under the bar. For a workspace that is not shown, the windows that will be seen in it.
    private static func anchor(for bar: TitleBar, in result: RenderResult, isOnScreen: Bool) -> WindowID? {
        func isUp(_ placement: WindowPlacement) -> Bool {
            isOnScreen ? placement.isVisible : placement.isShownInWorkspace && placement.workspace == bar.workspace
        }
        if let shown = bar.tabs.compactMap(\.window).first(where: { result.placement(of: $0).map(isUp) == true }) {
            return shown
        }
        let below = result.windows.filter { placement in
            isUp(placement) && placement.frame.minY >= bar.rect.maxY - 1
                && placement.frame.minX < bar.rect.maxX && placement.frame.maxX > bar.rect.minX
        }
        return below.min { $0.frame.minY < $1.frame.minY }?.window
    }
}
