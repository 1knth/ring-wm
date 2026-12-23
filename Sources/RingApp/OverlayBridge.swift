import AppKit
import RingOverlay

// Borders and title bars through RingOverlay: ring's own click-through panels around other apps' windows.

final class OverlayBridge: Overlays {
    var onTitleBar: ((TitleBarEvent) -> Void)?
    private var borders: BorderOverlay!
    private var titleBars: TitleBarOverlay!
    private var font = TitleFont(family: "monospace", size: 11)
    private var hadBorders = false
    private var hadTitleBars = false

    init() {
        MainActor.assumeIsolated {
            borders = BorderOverlay()
            titleBars = TitleBarOverlay(style: TitleBarStyle(font: font))
            titleBars.onClick = { [weak self] click in
                guard let tab = click.tabID else { return }
                let button: Int
                switch click.button {
                case .left: button = 1
                case .middle: button = 2
                case .right: button = 3
                case .other(let number): button = number
                }
                self?.onTitleBar?(.clicked(tab: tab, button: button))
            }
            titleBars.onScroll = { [weak self] scroll in
                let button: Int
                switch scroll.direction {
                case .up: button = 4
                case .down: button = 5
                case .left: button = 6
                case .right: button = 7
                }
                self?.onTitleBar?(.scrolled(bar: scroll.barID, button: button))
            }
            titleBars.onDrag = { [weak self] drag in
                guard drag.phase == .ended, let tab = drag.tabID else { return }
                self?.onTitleBar?(.dropped(tab: tab, at: drag.location))
            }
        }
    }

    var pinsBordersToSpaces: Bool {
        get { MainActor.assumeIsolated { borders.pinsToSpaces } }
        set {
            MainActor.assumeIsolated {
                guard newValue != borders.pinsToSpaces else { return }
                borders.pinsToSpaces = newValue
            }
        }
    }

    var pinsTitleBarsToSpaces: Bool {
        get { MainActor.assumeIsolated { titleBars.pinsToSpaces } }
        set {
            MainActor.assumeIsolated {
                guard newValue != titleBars.pinsToSpaces else { return }
                titleBars.pinsToSpaces = newValue
            }
        }
    }

    var windows: [OverlayWindow] {
        MainActor.assumeIsolated {
            let borderWindows = borders.pinsToSpaces
                ? borders.panelNumbers.map { OverlayWindow(id: $0.value, target: $0.key) }
                : []
            let barWindows = titleBars.pinsToSpaces
                ? titleBars.panelNumbers.map { OverlayWindow(id: $0.panel, target: $0.target) }
                : []
            return borderWindows + barWindows
        }
    }

    func takeFreshWindows() -> [UInt32] {
        MainActor.assumeIsolated {
            let freshBorders = borders.takeFreshPanels()
            let freshBars = titleBars.takeFreshPanels()
            return (borders.pinsToSpaces ? freshBorders : []) + (titleBars.pinsToSpaces ? freshBars : [])
        }
    }

    func show(borders drawings: [BorderDrawing], titleBars bars: [TitleBarDrawing], font family: String, fontSize: CGFloat,
              restack: Bool) {
        MainActor.assumeIsolated {
            let wanted = TitleFont(family: family, size: fontSize)
            if wanted != font {
                font = wanted
                titleBars.style = TitleBarStyle(font: wanted)
            }
            if !drawings.isEmpty || hadBorders {
                hadBorders = !drawings.isEmpty
                borders.update(drawings.map { drawing in
                    let roundsCorners = drawing.roundedRadius > drawing.radius
                    return BorderSpec(windowNumber: drawing.window, frame: drawing.frame,
                                      widths: EdgeWidths(top: drawing.widths[0], right: drawing.widths[1],
                                                         bottom: drawing.widths[2], left: drawing.widths[3]),
                                      colors: EdgeColors(top: color(drawing.colors[0]), right: color(drawing.colors[1]),
                                                         bottom: color(drawing.colors[2]), left: color(drawing.colors[3])),
                                      cornerRadius: drawing.radius,
                                      roundedRadius: roundsCorners ? drawing.roundedRadius : drawing.radius,
                                      stacking: roundsCorners ? .above : .below, isOnScreen: drawing.isOnScreen)
                }, restack: restack)
            }
            if !bars.isEmpty || hadTitleBars {
                hadTitleBars = !bars.isEmpty
                titleBars.update(bars.map(spec), restack: restack)
            }
        }
    }

    private func spec(_ bar: TitleBarDrawing) -> TitleBarSpec {
        TitleBarSpec(id: bar.con, frame: bar.rect, windowNumber: bar.above ?? 0, stacking: .above,
                     tabs: bar.tabs.map { tab in
                         TitleBarTab(id: tab.con, frame: tab.rect, title: tab.title, marks: tab.marks,
                                     colors: TabColors(border: color(tab.border), background: color(tab.background),
                                                       text: color(tab.text)),
                                     alignment: alignment(tab.alignment))
                     }, isOnScreen: bar.isOnScreen)
    }

    func follow(_ bar: TitleBarDrawing) {
        MainActor.assumeIsolated { titleBars.follow(spec(bar)) }
    }

    func follow(_ window: UInt32, to frame: CGRect) {
        MainActor.assumeIsolated { borders.move(window, to: frame) }
    }

    func restack(_ window: UInt32) {
        MainActor.assumeIsolated {
            borders.restack(window)
            titleBars.restack(window)
        }
    }

    func setHidden(_ hidden: Bool) {
        MainActor.assumeIsolated {
            if hidden {
                borders.hideAll()
                titleBars.hideAll()
            } else {
                borders.showAll()
                titleBars.showAll()
            }
        }
    }

    func removeAll() {
        MainActor.assumeIsolated {
            hadBorders = false
            hadTitleBars = false
            borders.removeAll()
            titleBars.removeAll()
        }
    }

    private func color(_ rgba: RGBA) -> OverlayColor {
        OverlayColor(red: rgba.red, green: rgba.green, blue: rgba.blue, alpha: rgba.alpha)
    }

    private func alignment(_ alignment: TabDrawing.Alignment) -> TitleAlignment {
        switch alignment {
        case .left: return .left
        case .center: return .center
        case .right: return .right
        }
    }
}
