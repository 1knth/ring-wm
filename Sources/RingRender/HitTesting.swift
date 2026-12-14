import CoreGraphics
import RingModel
import Foundation

// What is under the mouse. All of it is answered from the rendered result, so it describes what is on screen
// right now: hidden windows and covered containers cannot be hit, and a floating window in front of a tab
// wins over the tab. Points are global, like every rect here; a rect contains its top and left edges but
// not its bottom and right ones.
public extension RenderResult {
    /// The frontmost window or tab at a point. Nil in a gap, on an empty workspace and off every display.
    func target(at point: CGPoint) -> HitTarget? {
        regions.first { $0.rect.contains(point) }?.target
    }

    /// The window at a point: the frontmost thing there is its frame, its border or its own title bar.
    /// Nil when a tab of a tabbed or stacked container is in front, since a tab is not a window.
    func window(at point: CGPoint) -> WindowPlacement? {
        switch target(at: point) {
        case let .window(con, _):
            return windows.first { $0.con == con }
        case let .tab(container, con) where container == con:
            return windows.first { $0.con == con }
        default:
            return nil
        }
    }

    /// The tab at a point, with the bar it belongs to: a tab of a tabbed or stacked container, or a
    /// window's own title bar. Nil when a window is in front.
    func tab(at point: CGPoint) -> (bar: TitleBar, tab: TitleBar.Tab)? {
        guard case let .tab(container, con) = target(at: point),
              let bar = titleBars.first(where: { $0.con == container }),
              let tab = bar.tabs.first(where: { $0.con == con })
        else { return nil }
        return (bar, tab)
    }

    /// The output whose display holds the point.
    func output(at point: CGPoint) -> OutputLayout? {
        outputs.first { $0.frame.contains(point) }
    }

    /// The workspace shown on the display that holds the point.
    func workspace(at point: CGPoint) -> ConID? {
        output(at: point)?.workspace
    }
}
