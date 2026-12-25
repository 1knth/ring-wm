import AppKit
import ApplicationServices

public enum AXAccessLevel: String, Equatable, Sendable {
    case none
    case perApp = "per-app"
    case allApps = "all-apps"
}

/// Owns one `AXApplication`, with its worker and its notification observer, for each app the window manager
/// talks to. Used on the main thread.
///
/// An app is set up the first time it is asked for and torn down when its process exits, which is announced
/// with an `.applicationTerminated` event. `stop()` ends everything: no completion or event is delivered after
/// it returns.
@MainActor
public final class AXRegistry {
    /// Whether this process may use Accessibility.
    public nonisolated static func isTrusted(prompt: Bool = false) -> Bool {
        var options: [String: Any] = ["AXTrustedCheckOptionPrompt": prompt]
        if let allAppsTarget { options[allAppsTarget.key] = allAppsTarget.value }
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    public nonisolated static func accessLevel() -> AXAccessLevel {
        if isTrusted() { return .allApps }
        guard grantsPerApp else { return .none }
        return AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": false] as CFDictionary) ? .perApp : .none
    }

    public nonisolated static var grantsPerApp: Bool { allAppsTarget != nil }

    public nonisolated static var settingName: String {
        settingName(grantsPerApp: grantsPerApp, osMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    public nonisolated static func settingName(grantsPerApp: Bool, osMajor: Int) -> String {
        if grantsPerApp { return "System & App Protection Override" }
        if osMajor == 17 || osMajor >= 27 { return "Device Control and Data Access" }
        return "Accessibility"
    }

    private nonisolated static let allAppsTarget: (key: String, value: CFString)? = {
        func constant(_ name: String) -> CFString? {
            guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
            return symbol.assumingMemoryBound(to: CFString?.self).pointee
        }
        guard let key = constant("kAXTrustedCheckOptionTargetBundleIdentifier"),
              let value = constant("kAXTrustedCheckTargetAllApplications") else { return nil }
        return (key as String, value)
    }()

    public let configuration: AXConfiguration
    /// Receives every app's events, on the main thread.
    public var onEvent: ((AXEvent) -> Void)?
    /// Set by `stop()`. Applications asked for afterwards do nothing and never call back.
    public private(set) var isStopped = false

    private var applications: [pid_t: AXApplication] = [:]
    private var exitWatches: [pid_t: DispatchSourceProcess] = [:]

    public init(configuration: AXConfiguration = AXConfiguration(), onEvent: ((AXEvent) -> Void)? = nil) {
        self.configuration = configuration
        self.onEvent = onEvent
        if configuration.assistiveTechnologyIsRunning == nil {
            AssistiveTechnology.shared.start()
        }
    }

    /// The app with process id `pid`, set up now if it is not yet: its worker starts registering for its
    /// notifications at once, and `.observingStarted` announces when they are in place.
    public func application(for pid: pid_t) -> AXApplication {
        if let application = applications[pid] { return application }
        guard !isStopped else {
            return AXApplication(pid: pid, configuration: configuration, stopped: true, emit: nil)
        }
        let application = AXApplication(pid: pid, configuration: configuration) { [weak self] event in
            self?.onEvent?(event)
        }
        applications[pid] = application
        watchExit(of: pid)
        return application
    }

    /// The app with process id `pid` if it is set up.
    public func existingApplication(for pid: pid_t) -> AXApplication? {
        applications[pid]
    }

    /// The process ids of the apps set up.
    public var pids: [pid_t] {
        Array(applications.keys)
    }

    /// Tears down one app, as `stop()` does for all: its requests and events end without callbacks. Asking for
    /// the pid again sets it up afresh.
    public func remove(_ pid: pid_t) {
        exitWatches.removeValue(forKey: pid)?.cancel()
        applications.removeValue(forKey: pid)?.stop()
    }

    /// Stops every worker and removes every observer. No completion or event is delivered after this returns.
    public func stop() {
        guard !isStopped else { return }
        isStopped = true
        for watch in exitWatches.values { watch.cancel() }
        exitWatches = [:]
        let stopping = applications.values
        applications = [:]
        for application in stopping { application.stop() }
    }

    private func watchExit(of pid: pid_t) {
        let watch = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        watch.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.exited(pid) }
        }
        watch.resume()
        exitWatches[pid] = watch
        // A watch set up on a process that is already gone never fires.
        if kill(pid, 0) != 0, errno == ESRCH {
            onMain { [weak self] in self?.exited(pid) }
        }
    }

    private func exited(_ pid: pid_t) {
        exitWatches.removeValue(forKey: pid)?.cancel()
        guard let application = applications.removeValue(forKey: pid) else { return }
        application.terminate()
        onEvent?(AXEvent(kind: .applicationTerminated, pid: pid))
    }
}

/// Whether VoiceOver or Switch Control is running, readable from any thread, kept current from the main thread.
final class AssistiveTechnology: @unchecked Sendable {
    static let shared = AssistiveTechnology()

    private let lock = NSLock()
    private var running = false
    private var observations: [NSKeyValueObservation] = []

    var isRunning: Bool {
        lock.withLock { running }
    }

    @MainActor func start() {
        guard observations.isEmpty else { return }
        let workspace = NSWorkspace.shared
        observations = [
            workspace.observe(\.isVoiceOverEnabled) { [weak self] _, _ in onMain { self?.refresh() } },
            workspace.observe(\.isSwitchControlEnabled) { [weak self] _, _ in onMain { self?.refresh() } },
        ]
        refresh()
    }

    @MainActor private func refresh() {
        let workspace = NSWorkspace.shared
        let now = workspace.isVoiceOverEnabled || workspace.isSwitchControlEnabled
        lock.withLock { running = now }
    }
}
