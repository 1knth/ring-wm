import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Secure event input: while a password field (or an app such as a terminal with "Secure Keyboard
/// Entry") has it on, key events never reach event taps, so no key binding can fire. Mouse events
/// still arrive.
public enum SecureInput {
    /// Whether some process has secure input on now. One cheap call; fine to ask on demand.
    public static var isEnabled: Bool {
        IsSecureEventInputEnabled()
    }

    /// The process holding secure input, when the window server says (it does while it is on).
    public static var holderProcessID: pid_t? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let pid = session["kCGSSessionSecureInputPID"] as? NSNumber, pid.int32Value > 0 else { return nil }
        return pid.int32Value
    }
}

/// Polls secure input on a main run loop timer and reports changes, so the app can say why bindings
/// went quiet. Polling is one cheap call per tick; the default tick is a second. Main thread only.
public final class SecureInputMonitor {
    /// Called on the main thread with the new state, only when it changes.
    public var onChange: ((Bool) -> Void)?
    public private(set) var isEnabled: Bool
    public let interval: TimeInterval

    private let probe: () -> Bool
    private var timer: Timer?

    /// `probe` is for tests; the default asks the system.
    public init(interval: TimeInterval = 1, probe: @escaping () -> Bool = { SecureInput.isEnabled }) {
        self.interval = max(0.05, interval)
        self.probe = probe
        isEnabled = probe()
    }

    deinit {
        timer?.invalidate()
    }

    public var isRunning: Bool {
        timer != nil
    }

    public func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.check() }
        // Slack lets the system batch the wakeup with others.
        timer.tolerance = interval / 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Reads the state now and reports it if it changed. Returns the state.
    @discardableResult
    public func check() -> Bool {
        let now = probe()
        if now != isEnabled {
            isEnabled = now
            onChange?(now)
        }
        return now
    }
}
