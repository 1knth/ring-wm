import AppKit
import RingOverlay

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

private enum Palette {
    static let childBorder = OverlayColor(rgb: 0x285577)
    static let indicator = OverlayColor(rgb: 0x2E9EF4)
}

@MainActor
final class Demo: NSObject, NSApplicationDelegate {
    private static let borderWidth: CGFloat = 3

    private let options: DemoOptions
    private var window: NSWindow!
    private let borders = BorderOverlay()
    private var observers: [NSObjectProtocol] = []
    private var wiggleOffset: CGFloat = 40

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
        let label = NSTextField(wrappingLabelWithString: "Move or resize this window: the ring follows.")
        label.frame = NSRect(x: 16, y: 16, width: size.width - 32, height: size.height - 60)
        label.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(label)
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

    private func captureRegion(around target: CGRect) -> CGRect {
        target.insetBy(dx: -(Self.borderWidth + 10), dy: -(Self.borderWidth + 10)).integral
    }

    private func windowMoved() {
        borders.move(windowNumber, to: targetFrame)
    }

    private func wiggle() {
        var origin = window.frame.origin
        origin.x += wiggleOffset
        wiggleOffset = -wiggleOffset
        window.setFrameOrigin(origin)
        print("wiggled window to x=\(Int(window.frame.minX))")
    }

    private func refresh(restack: Bool) {
        borders.update([
            BorderSpec(
                windowNumber: windowNumber,
                frame: targetFrame,
                widths: EdgeWidths(all: Self.borderWidth),
                colors: EdgeColors(top: Palette.childBorder, right: Palette.indicator, bottom: Palette.childBorder, left: Palette.childBorder),
                cornerRadius: 10,
                stacking: .below
            ),
        ], restack: restack)
    }

    private func quit(reason: String) {
        print("quitting: \(reason)")
        print("borders: \(borders.statistics)")
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        borders.removeAll()
        NSApp.terminate(nil)
    }

    private static func format(_ rect: CGRect) -> String {
        "\(Int(rect.minX.rounded())),\(Int(rect.minY.rounded())),\(Int(rect.width.rounded())),\(Int(rect.height.rounded()))"
    }
}
