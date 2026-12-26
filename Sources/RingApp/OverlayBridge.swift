import AppKit
import RingOverlay

final class OverlayBridge: Overlays {
    private var borders: BorderOverlay!
    private var hadBorders = false

    init() {
        MainActor.assumeIsolated {
            borders = BorderOverlay()
        }
    }

    var pinsToSpaces: Bool {
        get { MainActor.assumeIsolated { borders.pinsToSpaces } }
        set {
            MainActor.assumeIsolated {
                guard newValue != borders.pinsToSpaces else { return }
                borders.pinsToSpaces = newValue
            }
        }
    }

    var windows: [OverlayWindow] {
        MainActor.assumeIsolated {
            borders.panelNumbers.map { OverlayWindow(id: $0.value, target: $0.key) }
        }
    }

    func takeFreshWindows() -> [UInt32] {
        MainActor.assumeIsolated { borders.takeFreshPanels() }
    }

    func show(borders drawings: [BorderDrawing], restack: Bool) {
        MainActor.assumeIsolated {
            if !drawings.isEmpty || hadBorders {
                hadBorders = !drawings.isEmpty
                borders.update(drawings.map { drawing in
                    BorderSpec(windowNumber: drawing.window, frame: drawing.frame,
                               widths: EdgeWidths(top: drawing.widths[0], right: drawing.widths[1],
                                                  bottom: drawing.widths[2], left: drawing.widths[3]),
                               colors: EdgeColors(top: color(drawing.colors[0]), right: color(drawing.colors[1]),
                                                  bottom: color(drawing.colors[2]), left: color(drawing.colors[3])),
                               cornerRadius: drawing.radius, stacking: .below, isOnScreen: drawing.isOnScreen)
                }, restack: restack)
            }
        }
    }

    func follow(_ window: UInt32, to frame: CGRect) {
        MainActor.assumeIsolated { borders.move(window, to: frame) }
    }

    func restack(_ window: UInt32) {
        MainActor.assumeIsolated {
            borders.restack(window)
        }
    }

    func setHidden(_ hidden: Bool) {
        MainActor.assumeIsolated {
            if hidden {
                borders.hideAll()
            } else {
                borders.showAll()
            }
        }
    }

    func removeAll() {
        MainActor.assumeIsolated {
            hadBorders = false
            borders.removeAll()
        }
    }

    private func color(_ rgba: RGBA) -> OverlayColor {
        OverlayColor(red: rgba.red, green: rgba.green, blue: rgba.blue, alpha: rgba.alpha)
    }
}
