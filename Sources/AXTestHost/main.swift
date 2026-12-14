import AppKit

// AXTestHost: a small AppKit app for the RingAX tests to drive, so the tests never touch a real app's windows.
//
//     AXTestHost [--windows N] [--prefix TEXT] [--keep-activation]
//
// It opens N ordinary resizable titled windows keyed w1 ... wN and titled "TEXT w1" and so on, behind every other
// window so they stay out of the way, never activates itself, prints
//
//     ready <pid> w1=<window id> w2=<window id> ...
//
// With `--keep-activation` it stays active when a window manager activates it, which the benchmarks need to
// time focus changes; without it, it gives activation straight back.
//
// and then takes one command per line on stdin, answering each with one line on stdout:
//
//     open <key>                 opened <key> <window id>      a new ordinary window
//     openfixed <key>            opened <key> <window id>      a titled window that cannot be closed or resized
//     close <key>                closed <key>                  the window object is kept for `reopen`
//     reopen <key>               opened <key> <window id>      shows a closed or ordered-out window again
//     orderout <key>             orderedout <key>              takes the window off screen without closing it
//     title <key> <text>         titled <key>
//     minsize <key> <w> <h>      minsized <key>
//     miniaturize <key>          miniaturized <key>
//     deminiaturize <key>        deminiaturized <key>
//     frame <key>                frame <key> <x> <y> <w> <h>   global points, top-left origin
//     setframe <key> <x> <y> <w> <h>   framed <key>              moves and sizes the window, same coordinates
//     fullscreen <key>           fullscreen <key> <true|false> toggles macOS full screen; says what it is going to
//     visible <key>              visible <key> <true|false>
//     hide                       hid
//     block <seconds>            blocking, then unblocked      the main thread sleeps, as a hung app's does
//     quit                       bye
//
// A command it cannot run is answered with `error <reason>`. It quits when stdin closes, so a host never outlives
// the test process that started it.

final class Host: NSObject, NSApplicationDelegate {
    private let prefix: String
    private let initialCount: Int
    private let keepsActivation: Bool
    private var windows: [String: NSWindow] = [:]
    private var activity: NSObjectProtocol?

    init(prefix: String, initialCount: Int, keepsActivation: Bool) {
        self.prefix = prefix
        self.initialCount = initialCount
        self.keepsActivation = keepsActivation
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // App Nap would slow the answers of an app that sits in the background for the whole test run.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "Answering Accessibility requests for tests")
        NSWindow.allowsAutomaticWindowTabbing = false
        if !keepsActivation { handBackActivation() }
        var ready = "ready \(ProcessInfo.processInfo.processIdentifier)"
        for index in stride(from: 1, through: initialCount, by: 1) {
            let key = "w\(index)"
            ready += " \(key)=\(open(key, style: .ordinary).windowNumber)"
        }
        say(ready)
        let reader = Thread { [weak self] in
            while let line = readLine(strippingNewline: true) {
                DispatchQueue.main.async { self?.run(line) }
            }
            exit(0)
        }
        reader.name = "AXTestHost.stdin"
        reader.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// The app that was active before this one, which gets activation back whenever this one receives it.
    private var previous: NSRunningApplication?
    private var observers: [NSObjectProtocol] = []

    /// The host never asks to be active, but the window server makes an inactive AppKit app active now and then
    /// when its key window changes, as closing and raising windows does. That would take the keyboard from the
    /// person using the Mac, so the host gives activation straight back to the app that had it.
    private func handBackActivation() {
        previous = NSWorkspace.shared.frontmostApplication
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if let app, app != NSRunningApplication.current { self?.previous = app }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let previous = self?.previous, !previous.isTerminated, previous != NSRunningApplication.current else {
                NSApp.deactivate()
                return
            }
            NSApp.yieldActivation(to: previous)
            if !previous.activate(from: NSRunningApplication.current, options: []) {
                NSApp.deactivate()
            }
        })
    }

    private func say(_ line: String) {
        print(line)
        fflush(stdout)
    }

    /// The height that turns AppKit's bottom-left coordinates into the top-left ones Accessibility uses.
    private var primaryHeight: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

    private enum Style {
        case ordinary, fixed

        var mask: NSWindow.StyleMask {
            switch self {
            case .ordinary: [.titled, .closable, .miniaturizable, .resizable]
            case .fixed: [.titled, .miniaturizable]
            }
        }
    }

    private func open(_ key: String, style: Style) -> NSWindow {
        let offset = CGFloat(windows.count % 8) * 36
        let size = NSSize(width: 420, height: 300)
        let origin = NSPoint(x: 160 + offset, y: primaryHeight - (140 + offset) - size.height)
        let window = NSWindow(
            contentRect: NSRect(origin: origin, size: size), styleMask: style.mask, backing: .buffered, defer: false)
        window.title = "\(prefix) \(key)"
        window.identifier = NSUserInterfaceItemIdentifier("axtesthost.\(key)")
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.animationBehavior = .none
        window.setFrameOrigin(origin)
        windows[key] = window
        window.orderBack(nil)
        return window
    }

    private func run(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
        guard let command = parts.first else { return }
        let key = parts.count > 1 ? parts[1] : ""
        let rest = parts.count > 2 ? parts[2] : ""

        func window(_ body: (NSWindow) -> String) {
            guard let window = windows[key] else { return say("error no window \(key)") }
            say(body(window))
        }

        switch command {
        case "open", "openfixed":
            guard !key.isEmpty, windows[key] == nil else { return say("error cannot open \(key)") }
            let window = open(key, style: command == "open" ? .ordinary : .fixed)
            say("opened \(key) \(window.windowNumber)")
        case "reopen":
            window { $0.orderBack(nil); return "opened \(key) \($0.windowNumber)" }
        case "close":
            window { $0.close(); return "closed \(key)" }
        case "orderout":
            window { $0.orderOut(nil); return "orderedout \(key)" }
        case "title":
            window { $0.title = rest; return "titled \(key)" }
        case "minsize":
            let numbers = rest.split(separator: " ").compactMap { Double($0) }
            guard numbers.count == 2 else { return say("error minsize needs a width and a height") }
            window { $0.minSize = NSSize(width: numbers[0], height: numbers[1]); return "minsized \(key)" }
        case "tab":
            // Makes `rest` a tab of `key`'s window, as Window > Merge All Windows does for two windows.
            guard let other = windows[rest] else { return say("error no window \(rest)") }
            window {
                $0.tabbingMode = .preferred
                other.tabbingMode = .preferred
                $0.addTabbedWindow(other, ordered: .above)
                return "tabbed \(key) \(rest)"
            }
        case "miniaturize":
            window { $0.miniaturize(nil); return "miniaturized \(key)" }
        case "deminiaturize":
            window { $0.deminiaturize(nil); return "deminiaturized \(key)" }
        case "frame":
            window {
                let frame = $0.frame
                return "frame \(key) \(frame.minX) \(primaryHeight - frame.maxY) \(frame.width) \(frame.height)"
            }
        case "setframe":
            let numbers = rest.split(separator: " ").compactMap { Double($0) }
            guard numbers.count == 4 else { return say("error setframe needs x, y, width and height") }
            window {
                let rect = NSRect(x: numbers[0], y: primaryHeight - numbers[1] - numbers[3], width: numbers[2], height: numbers[3])
                $0.setFrame(rect, display: true)
                return "framed \(key)"
            }
        case "fullscreen":
            // macOS full screen, as the green button: on if it is off and off if it is on.
            window {
                $0.collectionBehavior.insert(.fullScreenPrimary)
                $0.toggleFullScreen(nil)
                return "fullscreen \(key) \(!$0.styleMask.contains(.fullScreen))"
            }
        case "visible":
            window { "visible \(key) \($0.isVisible)" }
        case "hide":
            NSApp.hide(nil)
            say("hid")
        case "block":
            guard let seconds = Double(key), seconds >= 0 else { return say("error block needs seconds") }
            say("blocking")
            Thread.sleep(forTimeInterval: seconds)
            say("unblocked")
        case "quit":
            say("bye")
            exit(0)
        default:
            say("error unknown command \(command)")
        }
    }
}

var prefix = "AXTestHost"
var count = 1
var keepsActivation = false
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    switch argument {
    case "--prefix": prefix = arguments.next() ?? prefix
    case "--windows": count = arguments.next().flatMap { Int($0) } ?? count
    case "--keep-activation": keepsActivation = true
    default:
        FileHandle.standardError.write(Data("usage: AXTestHost [--windows N] [--prefix TEXT] [--keep-activation]\n".utf8))
        exit(64)
    }
}

/// Ignores the host's own requests to activate: tests never need it active, and the person at the Mac should keep
/// the keyboard. Activation the window server hands it anyway is given back by `Host`.
final class HostApplication: NSApplication {
    override func activate(ignoringOtherApps flag: Bool) {}
    override func activate() {}
}

let host = Host(prefix: prefix, initialCount: count, keepsActivation: keepsActivation)
// With `--keep-activation` it is an ordinary app, which also honours a request to activate itself: macOS hands
// `NSRunningApplication.activate` from another process to the app to carry out.
let application = keepsActivation ? NSApplication.shared : HostApplication.shared
application.setActivationPolicy(.regular)
application.delegate = host
application.run()
