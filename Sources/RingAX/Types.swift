import AppKit
import ApplicationServices

/// Why a request to an app did not produce a result.
public enum AXFailure: Error, Hashable, Sendable {
    /// This process is not trusted for Accessibility. See `AXRegistry.isTrusted(prompt:)`.
    case notTrusted
    /// The app did not answer within the messaging timeout, or there is no connection to it. A request that was
    /// already waiting behind one that timed out fails the same way without being sent, so a backlog for a hung
    /// app drains in one timeout instead of one timeout per request.
    case cannotComplete
    /// The app has no Accessibility element for the window id: the window is gone, belongs to another app, or
    /// is on a Space that is not on screen and the app has never handed its element out.
    case windowNotFound
    /// A newer frame or position request for the same window replaced this one before it was written.
    case superseded
    /// The window has no close button to press, or the one it has is disabled.
    case noCloseButton
    /// The app exited.
    case applicationTerminated
    /// The app answered with another Accessibility error; `code` is the `AXError` raw value.
    case accessibility(code: Int32)
}

/// One of a window's title bar buttons.
public enum AXButtonState: Hashable, Sendable {
    case missing, disabled, enabled

    public var exists: Bool { self != .missing }
    public var isEnabled: Bool { self == .enabled }
}

/// What an app says about one of its windows.
public struct AXWindowFacts: Equatable, Sendable {
    public var windowID: CGWindowID
    public var role: String?
    public var subrole: String?
    public var title: String?
    /// `AXIdentifier`, the name the app's developer gave the window.
    public var identifier: String?
    public var isPositionSettable: Bool
    public var isSizeSettable: Bool
    public var closeButton: AXButtonState
    public var zoomButton: AXButtonState
    public var minimizeButton: AXButtonState
    public var fullScreenButton: AXButtonState
    public var isMinimized: Bool
    /// In native full screen, on a Space of its own.
    public var isFullScreen: Bool
    public var isModal: Bool
    /// The app names it as its main window.
    public var isMain: Bool
    /// The app names it as its focused window, the one that has or would have the keyboard.
    public var isFocused: Bool
    /// Global points, top-left origin. Nil when the window reports no position or no size.
    public var frame: CGRect?

    public init(
        windowID: CGWindowID, role: String? = nil, subrole: String? = nil, title: String? = nil,
        identifier: String? = nil, isPositionSettable: Bool = false, isSizeSettable: Bool = false,
        closeButton: AXButtonState = .missing, zoomButton: AXButtonState = .missing,
        minimizeButton: AXButtonState = .missing, fullScreenButton: AXButtonState = .missing,
        isMinimized: Bool = false, isFullScreen: Bool = false, isModal: Bool = false,
        isMain: Bool = false, isFocused: Bool = false, frame: CGRect? = nil
    ) {
        self.windowID = windowID
        self.role = role
        self.subrole = subrole
        self.title = title
        self.identifier = identifier
        self.isPositionSettable = isPositionSettable
        self.isSizeSettable = isSizeSettable
        self.closeButton = closeButton
        self.zoomButton = zoomButton
        self.minimizeButton = minimizeButton
        self.fullScreenButton = fullScreenButton
        self.isMinimized = isMinimized
        self.isFullScreen = isFullScreen
        self.isModal = isModal
        self.isMain = isMain
        self.isFocused = isFocused
        self.frame = frame
    }
}

/// The outcome of a frame or position write: what was asked for and where the window is now.
public struct AXFrameResult: Equatable, Sendable {
    public let windowID: CGWindowID
    /// For a position-only write, the requested origin with the size the window has.
    public let requested: CGRect
    /// Read back from the app after the write. Differs from `requested` when the app clamped the size or position.
    public let actual: CGRect

    public init(windowID: CGWindowID, requested: CGRect, actual: CGRect) {
        self.windowID = windowID
        self.requested = requested
        self.actual = actual
    }
}

/// Something an app reported, or something that happened to the connection with it.
public struct AXEvent: Equatable, Sendable {
    public enum Kind: Hashable, Sendable {
        // From the application element.
        /// `windowID` is the new focused window, nil when the app has none now or it could not be identified.
        case focusedWindowChanged
        /// `windowID` is the new main window, nil when the app has none now or it could not be identified.
        case mainWindowChanged
        /// `windowID` is nil when the app stopped answering before the new window could be identified; list the
        /// app's windows again to find it.
        case windowCreated
        case applicationActivated, applicationDeactivated, applicationHidden, applicationShown

        // From windows that have been described, until they are destroyed or forgotten.
        case titleChanged, windowMiniaturized, windowDeminiaturized, windowMoved, windowResized
        /// The window's element is gone. An app that keeps a closed window around to show it again later
        /// (Slack does) reports this on close although the window id lives on.
        case windowDestroyed

        // About the connection.
        /// Notifications from the app are registered. Windows created before this point may not have been
        /// announced, so this is the moment to list the app's windows.
        case observingStarted
        /// Registering for notifications failed for good, after retries while the app was launching or not
        /// answering. `AXApplication.retryObserving()` starts over.
        case observingFailed
        /// The process exited. Its `AXApplication` is no longer in the registry.
        case applicationTerminated
    }

    public let kind: Kind
    public let pid: pid_t
    public let windowID: CGWindowID?

    public init(kind: Kind, pid: pid_t, windowID: CGWindowID? = nil) {
        self.kind = kind
        self.pid = pid
        self.windowID = windowID
    }
}

/// Counters of the work one `AXApplication` has done, for tests and diagnostics.
public struct AXStatistics: Equatable, Sendable {
    /// Frame and position writes asked for.
    public var frameRequests = 0
    /// Windows actually written to. Lower than `frameRequests` when requests were coalesced.
    public var frameWrites = 0
    /// Requests replaced by a newer one for the same window before they were written.
    public var supersededRequests = 0
    /// Times a window's element had to be looked up because it was not cached or had gone stale.
    public var elementLookups = 0
    /// Cached window elements the app said were no longer valid, which were then looked up again.
    public var staleElements = 0
    /// Remote-token sweeps run to reach windows the app does not list.
    public var remoteTokenSweeps = 0
    /// Times Enhanced User Interface was turned off around frame writes.
    public var enhancedUISuspensions = 0

    public init() {}
}

/// How an `AXRegistry` talks to apps.
public struct AXConfiguration: Sendable {
    /// How long one call to an app may take before it fails with `.cannotComplete`. Set on every element used,
    /// since the timeout belongs to the element object; Accessibility's own default is documented as 6 seconds
    /// (1.5 measured on macOS 15.7).
    public var messagingTimeout: TimeInterval
    /// How long registering for an app's notifications is retried, with backoff, while the app does not answer,
    /// as apps that are still launching do.
    public var observerRetryWindow: TimeInterval
    /// Element ids a remote-token sweep tries: 0 up to, not including, this.
    public var remoteTokenLimit: UInt64
    /// The shortest time between two full remote-token sweeps of one app. A full sweep costs most of a second of
    /// the app's and its worker's time, and one that came up short will not find more a moment later.
    public var remoteTokenSweepInterval: TimeInterval
    /// Whether assistive technology that relies on Enhanced User Interface is running. While it is, the attribute
    /// is left alone. Called on worker queues. Nil, the default, watches VoiceOver and Switch Control through
    /// `NSWorkspace`.
    public var assistiveTechnologyIsRunning: (@Sendable () -> Bool)?

    /// Which ways of finding a window's element are tried. Tests narrow this to exercise one at a time.
    var lookupStages: LookupStages = .all

    public init(
        messagingTimeout: TimeInterval = 1,
        observerRetryWindow: TimeInterval = 6,
        remoteTokenLimit: UInt64 = 0x7fff,
        remoteTokenSweepInterval: TimeInterval = 5,
        assistiveTechnologyIsRunning: (@Sendable () -> Bool)? = nil
    ) {
        self.messagingTimeout = messagingTimeout
        self.observerRetryWindow = observerRetryWindow
        self.remoteTokenLimit = remoteTokenLimit
        self.remoteTokenSweepInterval = remoteTokenSweepInterval
        self.assistiveTechnologyIsRunning = assistiveTechnologyIsRunning
    }
}

/// The ways of finding the element of a window, in the order they are tried.
struct LookupStages: OptionSet, Sendable {
    let rawValue: Int

    /// The app's `AXWindows` list: its windows on the Spaces that are on screen.
    static let windowList = LookupStages(rawValue: 1 << 0)
    /// The app's main and focused window, which Electron apps can name while listing no windows.
    static let mainAndFocused = LookupStages(rawValue: 1 << 1)
    /// Elements made from remote tokens, which reach windows on Spaces that are not on screen.
    static let remoteTokens = LookupStages(rawValue: 1 << 2)

    static let all: LookupStages = [.windowList, .mainAndFocused, .remoteTokens]
}
