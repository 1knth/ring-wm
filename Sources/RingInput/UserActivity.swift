import Foundation

/// When the user last pressed something, for telling an app switch the user made from one an app made
/// on its own. Times are seconds on the tap's steady clock (`ProcessInfo.systemUptime` unless injected).
public struct UserActivity: Equatable, Sendable {
    /// The last key down, auto-repeats included, bound or not.
    public var lastKeyDown: TimeInterval?
    /// The last mouse button down, whoever got it.
    public var lastMouseDown: TimeInterval?
    /// The last Tab down while Command was held: the system app switcher.
    public var lastCommandTab: TimeInterval?

    public init(lastKeyDown: TimeInterval? = nil, lastMouseDown: TimeInterval? = nil, lastCommandTab: TimeInterval? = nil) {
        self.lastKeyDown = lastKeyDown
        self.lastMouseDown = lastMouseDown
        self.lastCommandTab = lastCommandTab
    }

    /// The most recent key or mouse down.
    public var lastInput: TimeInterval? {
        [lastKeyDown, lastMouseDown].compactMap { $0 }.max()
    }

    /// Whether Command-Tab was pressed at most `window` seconds before `now`.
    public func commandTab(within window: TimeInterval, of now: TimeInterval) -> Bool {
        Self.happened(lastCommandTab, within: window, of: now)
    }

    /// Whether any key or mouse button went down at most `window` seconds before `now`.
    public func input(within window: TimeInterval, of now: TimeInterval) -> Bool {
        Self.happened(lastInput, within: window, of: now)
    }

    private static func happened(_ time: TimeInterval?, within window: TimeInterval, of now: TimeInterval) -> Bool {
        guard let time else { return false }
        return now - time <= window
    }
}
