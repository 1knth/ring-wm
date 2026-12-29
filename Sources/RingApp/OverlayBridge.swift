import AppKit
import RingOverlay
import RingPrivate

final class OverlayBridge: Overlays {
    private var borders: BorderOverlay!
    private var hadBorders = false
    private var trackedWindows: Set<UInt32> = []
    private var movedByWindowServer: Set<UInt32> = []

    init() {
        MainActor.assumeIsolated {
            borders = BorderOverlay()
            borders.onPanelsChanged = { [weak self] in self?.syncTrackedBorders() }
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
            drainMovedBorders()
            trackedWindows = Set(drawings.lazy.filter(\.isGliding).map(\.window))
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
                let toSync = movedByWindowServer.subtracting(trackedWindows)
                if !toSync.isEmpty {
                    movedByWindowServer.subtract(toSync)
                    borders.syncOrigins(for: toSync)
                }
            }
        }
    }

    func follow(_ window: UInt32, to frame: CGRect) {
        MainActor.assumeIsolated {
            drainMovedBorders()
            trackedWindows.remove(window)
            borders.move(window, to: frame)
            if movedByWindowServer.remove(window) != nil {
                borders.syncOrigins(for: [window])
            }
        }
    }

    func restack(_ window: UInt32) {
        MainActor.assumeIsolated {
            borders.restack(window)
        }
    }

    func setHidden(_ hidden: Bool) {
        MainActor.assumeIsolated {
            if hidden {
                drainMovedBorders()
                rn_border_track_sync(nil, 0)
                borders.hideAll()
            } else {
                borders.showAll()
            }
        }
    }

    func removeAll() {
        MainActor.assumeIsolated {
            hadBorders = false
            trackedWindows.removeAll()
            movedByWindowServer.removeAll()
            rn_border_track_sync(nil, 0)
            borders.removeAll()
        }
    }

    @MainActor
    private func drainMovedBorders() {
        var moved = [UInt32](repeating: 0, count: 256)
        let count = moved.withUnsafeMutableBufferPointer { buffer in
            rn_border_track_take_moved(buffer.baseAddress, buffer.count)
        }
        guard count > 0 else { return }
        movedByWindowServer.formUnion(moved.prefix(min(count, moved.count)))
    }

    @MainActor
    private func syncTrackedBorders() {
        drainMovedBorders()
        guard !borders.isHidden, !trackedWindows.isEmpty else {
            rn_border_track_sync(nil, 0)
            return
        }
        let entries = borders.panelOffsets
            .filter { trackedWindows.contains($0.key) }
            .sorted(by: { $0.key < $1.key })
            .map { target, info in
                RNBorderTrackEntry(targetWID: target, panelWID: info.panel, offsetX: info.offset.x, offsetY: info.offset.y)
            }
        entries.withUnsafeBufferPointer { buffer in
            rn_border_track_sync(buffer.baseAddress, buffer.count)
        }
    }

    private func color(_ rgba: RGBA) -> OverlayColor {
        OverlayColor(red: rgba.red, green: rgba.green, blue: rgba.blue, alpha: rgba.alpha)
    }
}
