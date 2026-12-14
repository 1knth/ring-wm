import AppKit
import RingOverlay

/// Opens one ordinary window of its own, puts a border ring around it, a tabbed title bar above
/// it and a stacked title bar beside it, logs the title bar callbacks, follows the window when it
/// moves, and quits after `--seconds N`.
///
/// Options:
///   --seconds N     quit after N seconds (default 20)
///   --origin X,Y    the window frame's top-left corner in global points (default: near the
///                   bottom-left corner of the main screen)
///   --wiggle        move the demo window back and forth every second to exercise the fast path
@main
@MainActor
enum OverlayDemoMain {
    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let options: DemoOptions
        do {
            options = try DemoOptions(arguments: Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data("OverlayDemo: \(error)\n".utf8))
            exit(2)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let demo = Demo(options: options)
        app.delegate = demo
        app.run()
        _ = demo
    }
}

struct DemoOptions {
    var seconds: TimeInterval = 20
    var origin: CGPoint?
    var wiggle = false

    struct UsageError: Error, CustomStringConvertible {
        let description: String
    }

    init(arguments: [String]) throws {
        var remaining = arguments[...]
        while let argument = remaining.popFirst() {
            switch argument {
            case "--seconds":
                guard let value = remaining.popFirst().flatMap(TimeInterval.init), value > 0, value.isFinite else {
                    throw UsageError(description: "--seconds needs a positive number")
                }
                seconds = value
            case "--origin":
                let parts = remaining.popFirst()?.split(separator: ",").compactMap { Double($0) } ?? []
                guard parts.count == 2 else { throw UsageError(description: "--origin needs X,Y") }
                origin = CGPoint(x: parts[0], y: parts[1])
            case "--wiggle":
                wiggle = true
            default:
                throw UsageError(description: "unknown argument \(argument); use --seconds N, --origin X,Y, --wiggle")
            }
        }
    }
}

/// i3's default colours.
private enum Palette {
    static let focused = TabColors(border: OverlayColor(rgb: 0x4C7899), background: OverlayColor(rgb: 0x285577), text: OverlayColor(rgb: 0xFFFFFF))
    static let inactive = TabColors(border: OverlayColor(rgb: 0x333333), background: OverlayColor(rgb: 0x5F676A), text: OverlayColor(rgb: 0xFFFFFF))
    static let unfocused = TabColors(border: OverlayColor(rgb: 0x333333), background: OverlayColor(rgb: 0x222222), text: OverlayColor(rgb: 0x888888))
    static let urgent = TabColors(border: OverlayColor(rgb: 0x2F343A), background: OverlayColor(rgb: 0x900000), text: OverlayColor(rgb: 0xFFFFFF))
    static let childBorder = OverlayColor(rgb: 0x285577)
    static let indicator = OverlayColor(rgb: 0x2E9EF4)
}

@MainActor
final class Demo: NSObject, NSApplicationDelegate {
    private struct TabModel {
        var title: String
        var marks: [String] = []
        var alignment: TitleAlignment = .left
        var isUrgent = false
    }

    private static let tabbedBar = 1
    private static let stackedBar = 2
    private static let borderWidth: CGFloat = 3
    private static let barHeight: CGFloat = 20

    private let options: DemoOptions
    private var window: NSWindow!
    private let borders = BorderOverlay()
    private let titleBars = TitleBarOverlay(style: TitleBarStyle(font: TitleFont(family: "monospace", size: 11)))
    private var observers: [NSObjectProtocol] = []
    private var wiggleOffset: CGFloat = 40
    private var tabs: [Int: [TabModel]] = [
        tabbedBar: [
            TabModel(title: "zsh — ~/Coding"),
            TabModel(title: "Safari — a page title long enough to be cut off at the end", marks: ["web"]),
            TabModel(title: "Notes", alignment: .center),
        ],
        stackedBar: [
            TabModel(title: "Mail"),
            TabModel(title: "Calendar", marks: ["cal", "_hidden"], isUrgent: true),
            TabModel(title: "Music", alignment: .right),
        ],
    ]
    private var focused: [Int: Int] = [tabbedBar: 0, stackedBar: 0]

    init(options: DemoOptions) {
        self.options = options
    }

    private var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }
    private var windowNumber: CGWindowID { CGWindowID(window.windowNumber) }
    private var targetFrame: CGRect {
        OverlayGeometry.topLeftRect(fromAppKit: window.frame, primaryHeight: primaryHeight)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let size = CGSize(width: 320, height: 180)
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let topLeft = options.origin ?? CGPoint(
            x: screen.visibleFrame.minX + 40,
            y: primaryHeight - (screen.visibleFrame.minY + 40) - size.height
        )
        let frame = OverlayGeometry.appKitRect(fromTopLeft: CGRect(origin: topLeft, size: size), primaryHeight: primaryHeight)
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "OverlayDemo"
        window.setFrame(frame, display: false)
        let label = NSTextField(wrappingLabelWithString: "Click, scroll or drag the title bars.\nMove or resize this window: the ring follows.")
        label.frame = NSRect(x: 16, y: 16, width: size.width - 32, height: size.height - 60)
        label.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(label)
        // Shown without activating the demo, so that whatever the user is typing into keeps focus.
        window.orderFrontRegardless()

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowMoved() }
        })
        observers.append(center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(restack: false) }
        })
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.quit(reason: "window closed") }
        })

        titleBars.onClick = { [weak self] click in
            let tab = click.tabID.map(String.init) ?? "-"
            print("click bar=\(click.barID) tab=\(tab) button=\(click.button) at=\(Self.format(click.location))")
            guard let self, let tabID = click.tabID, click.button == .left else { return }
            self.focus(bar: click.barID, index: tabID % 10)
        }
        titleBars.onScroll = { [weak self] scroll in
            print("scroll bar=\(scroll.barID) direction=\(scroll.direction)")
            guard let self else { return }
            let count = self.tabs[scroll.barID]?.count ?? 1
            let step = scroll.direction == .up || scroll.direction == .left ? -1 : 1
            self.focus(bar: scroll.barID, index: ((self.focused[scroll.barID] ?? 0) + step + count) % count)
        }
        titleBars.onDrag = { drag in
            let tab = drag.tabID.map(String.init) ?? "-"
            print("drag bar=\(drag.barID) tab=\(tab) phase=\(drag.phase) to=\(Self.format(drag.location))")
        }

        refresh(restack: true)
        let target = targetFrame
        print("window number=\(windowNumber) frame=\(Self.format(target))")
        print("capture region=\(Self.format(captureRegion(around: target)))")

        Timer.scheduledTimer(withTimeInterval: options.seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.quit(reason: "time is up") }
        }
        if options.wiggle {
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.wiggle() }
            }
        }
    }

    /// The area the window and all its overlays occupy, for a screenshot.
    private func captureRegion(around target: CGRect) -> CGRect {
        CGRect(
            x: target.minX - 10,
            y: target.minY - Self.borderWidth - Self.barHeight - 12,
            width: target.width + Self.borderWidth + 12 + 200 + 20,
            height: target.height + Self.borderWidth * 2 + Self.barHeight + 24
        ).integral
    }

    private func focus(bar: Int, index: Int) {
        guard let count = tabs[bar]?.count, (0..<count).contains(index) else { return }
        focused[bar] = index
        titleBars.update(titleBarSpecs(), restack: false)
    }

    private func windowMoved() {
        let target = targetFrame
        borders.move(windowNumber, to: target)
        let bars = titleBarSpecs(for: target)
        for bar in bars {
            titleBars.move(bar.id, to: bar.frame.origin)
        }
    }

    private func wiggle() {
        var origin = window.frame.origin
        origin.x += wiggleOffset
        wiggleOffset = -wiggleOffset
        window.setFrameOrigin(origin)
        print("wiggled window to x=\(Int(window.frame.minX))")
    }

    private func refresh(restack: Bool) {
        let target = targetFrame
        borders.update([
            BorderSpec(
                windowNumber: windowNumber,
                frame: target,
                widths: EdgeWidths(all: Self.borderWidth),
                colors: EdgeColors(top: Palette.childBorder, right: Palette.indicator, bottom: Palette.childBorder, left: Palette.childBorder),
                cornerRadius: 10,
                stacking: .below
            ),
        ], restack: restack)
        titleBars.update(titleBarSpecs(for: target), restack: restack)
    }

    private func titleBarSpecs() -> [TitleBarSpec] {
        titleBarSpecs(for: targetFrame)
    }

    private func titleBarSpecs(for target: CGRect) -> [TitleBarSpec] {
        let gap: CGFloat = 2
        let tabbedFrame = CGRect(
            x: target.minX - Self.borderWidth,
            y: target.minY - Self.borderWidth - gap - Self.barHeight,
            width: target.width + Self.borderWidth * 2,
            height: Self.barHeight
        )
        let stackedFrame = CGRect(
            x: target.maxX + Self.borderWidth + 12,
            y: target.minY,
            width: 200,
            height: Self.barHeight * CGFloat(tabs[Self.stackedBar]?.count ?? 0)
        )
        let tabbedModels = tabs[Self.tabbedBar] ?? []
        let tabWidth = (tabbedFrame.width / CGFloat(max(tabbedModels.count, 1))).rounded(.down)
        let tabbed = tabbedModels.enumerated().map { index, model in
            let minX = tabbedFrame.minX + CGFloat(index) * tabWidth
            let maxX = index == tabbedModels.count - 1 ? tabbedFrame.maxX : minX + tabWidth
            return tab(model, bar: Self.tabbedBar, index: index, frame: CGRect(x: minX, y: tabbedFrame.minY, width: maxX - minX, height: Self.barHeight))
        }
        let stacked = (tabs[Self.stackedBar] ?? []).enumerated().map { index, model in
            tab(model, bar: Self.stackedBar, index: index, frame: CGRect(
                x: stackedFrame.minX,
                y: stackedFrame.minY + CGFloat(index) * Self.barHeight,
                width: stackedFrame.width,
                height: Self.barHeight
            ))
        }
        return [
            TitleBarSpec(id: Self.tabbedBar, frame: tabbedFrame, windowNumber: windowNumber, stacking: .above, tabs: tabbed),
            TitleBarSpec(id: Self.stackedBar, frame: stackedFrame, windowNumber: windowNumber, stacking: .above, tabs: stacked),
        ]
    }

    private func tab(_ model: TabModel, bar: Int, index: Int, frame: CGRect) -> TitleBarTab {
        let isFocused = focused[bar] == index
        var state: TabState = []
        if isFocused { state.insert(.focused) }
        if model.isUrgent { state.insert(.urgent) }
        let colors = model.isUrgent ? Palette.urgent : isFocused ? Palette.focused : bar == Self.tabbedBar ? Palette.inactive : Palette.unfocused
        return TitleBarTab(
            id: bar * 10 + index,
            frame: frame,
            title: model.title,
            marks: model.marks,
            colors: colors,
            alignment: model.alignment,
            state: state
        )
    }

    private func quit(reason: String) {
        print("quitting: \(reason)")
        print("borders: \(borders.statistics)")
        print("title bars: \(titleBars.statistics)")
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        borders.removeAll()
        titleBars.removeAll()
        NSApp.terminate(nil)
    }

    private static func format(_ point: CGPoint) -> String {
        "(\(Int(point.x.rounded())),\(Int(point.y.rounded())))"
    }

    private static func format(_ rect: CGRect) -> String {
        "\(Int(rect.minX.rounded())),\(Int(rect.minY.rounded())),\(Int(rect.width.rounded())),\(Int(rect.height.rounded()))"
    }
}
