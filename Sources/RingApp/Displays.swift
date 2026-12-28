import AppKit
import RingModel
import RingPrivate

// Displays as the tree wants them: named, in top-left global coordinates. AppKit's bottom-left coordinates end
// here.

enum Displays {
    /// The height AppKit's coordinates are flipped against: the primary screen's.
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// A rect in AppKit screen coordinates as a global top-left rect.
    static func flip(_ rect: NSRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    private static let dockDefaults = UserDefaults(suiteName: "com.apple.dock")

    static var dockAutohides: Bool {
        dockDefaults?.bool(forKey: "autohide") ?? false
    }

    /// The part of a display windows may use: its visible area, or when the Dock hides itself everything below
    /// the menu bar. After Mission Control macOS can go on reporting the strip of a shown Dock for a minute or
    /// more although the Dock is hidden; only the top edge of the visible area is reliable then.
    static func usableArea(frame: CGRect, visible: CGRect, dockAutohides: Bool) -> CGRect {
        guard dockAutohides else { return visible }
        return CGRect(x: frame.minX, y: visible.minY, width: frame.width, height: frame.maxY - visible.minY)
    }

    /// The connected displays, the primary one first. Two displays with one name get " (2)", " (3)" appended in
    /// arrangement order, so every name picks out one display.
    static func current() -> [OutputInfo] {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return [] }
        let height = primary.frame.height
        var seen: [String: Int] = [:]
        let autohide = dockAutohides
        return screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  !rn_is_virtual_display(number) else { return nil }
            let uuid = CGDisplayCreateUUIDFromDisplayID(number).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
            let base = screen.localizedName
            let count = (seen[base] ?? 0) + 1
            seen[base] = count
            return OutputInfo(name: count == 1 ? base : "\(base) (\(count))",
                              uuid: uuid ?? "display-\(number)",
                              frame: flip(screen.frame, primaryHeight: height),
                              visibleFrame: usableArea(frame: flip(screen.frame, primaryHeight: height),
                                                       visible: flip(screen.visibleFrame, primaryHeight: height),
                                                       dockAutohides: autohide),
                              isPrimary: screen == primary,
                              scale: Double(screen.backingScaleFactor))
        }
    }
}

/// Calls back on the main queue when displays are connected, removed, rearranged or resized, and when the Dock
/// or menu bar changes how much of a display is free. Changes arriving in a burst are reported once.
final class DisplayMonitor {
    private var observer: NSObjectProtocol?
    private var pending: DispatchWorkItem?
    private let onChange: () -> Void

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                          object: nil, queue: .main) { [weak self] _ in self?.schedule() }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onChange() }
        pending = work
        // A dock or lid change reports several times while macOS settles the arrangement.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }
}
