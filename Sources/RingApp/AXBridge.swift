import AppKit
import RingAX
import RingPolicy

// Accessibility through RingAX: one worker per app, so nothing here waits on an app, and every answer comes
// back on the main thread.

final class AXBridge: Accessibility {
    var onEvent: ((AppEvent) -> Void)?
    private let scheduler: Scheduler
    private var registry: AXRegistry!
    /// How often registering for an app's notifications was tried again after it failed.
    private var observingRetries: [Int32: Int] = [:]

    init(scheduler: Scheduler) {
        self.scheduler = scheduler
        MainActor.assumeIsolated {
            registry = AXRegistry(onEvent: { [weak self] event in self?.handle(event) })
        }
    }

    var isTrusted: Bool { AXRegistry.isTrusted() }

    func stop() {
        MainActor.assumeIsolated { registry.stop() }
    }

    private func app(_ pid: Int32) -> AXApplication {
        MainActor.assumeIsolated { registry.application(for: pid) }
    }

    func track(pid: Int32) {
        _ = app(pid)
    }

    func untrack(pid: Int32) {
        observingRetries[pid] = nil
        MainActor.assumeIsolated { registry.remove(pid) }
    }

    func retryFailedObservers() {
        let failed = Array(observingRetries.keys)
        observingRetries.removeAll()
        MainActor.assumeIsolated {
            for pid in failed {
                registry.existingApplication(for: pid)?.retryObserving()
            }
        }
    }

    // MARK: Events

    private func handle(_ event: AXEvent) {
        switch event.kind {
        case .focusedWindowChanged:
            onEvent?(.focusChanged(pid: event.pid, window: event.windowID, appLevel: false))
        case .mainWindowChanged:
            onEvent?(.focusChanged(pid: event.pid, window: nil, appLevel: false))
        case .applicationActivated:
            onEvent?(.appActivated(pid: event.pid))
        case .applicationDeactivated:
            onEvent?(.focusChanged(pid: event.pid, window: nil, appLevel: true))
        case .applicationShown:
            onEvent?(.appUnhidden(pid: event.pid))
        case .windowCreated, .windowMiniaturized, .windowDeminiaturized, .windowDestroyed, .applicationHidden,
             .applicationTerminated:
            onEvent?(.windowsChanged(pid: event.pid))
        case .windowMoved, .windowResized:
            if let window = event.windowID { onEvent?(.frameChanged(window)) }
        case .titleChanged:
            guard let window = event.windowID else { return }
            app(event.pid).title(of: window) { [weak self] result in
                if case .success(let title) = result { self?.onEvent?(.titleChanged(window, title: title)) }
            }
        case .observingStarted:
            observingRetries[event.pid] = nil
        case .observingFailed:
            // An app that is slow to start can refuse for longer than the registry keeps trying. Its windows
            // are still found through WindowServer; only its own notifications are missing until this works.
            let attempt = observingRetries[event.pid, default: 0]
            guard attempt < 5 else {
                Log.warn("no Accessibility notifications from pid \(event.pid)")
                return
            }
            observingRetries[event.pid] = attempt + 1
            scheduler.after(Double(attempt + 1) * 3) { [weak self] in
                guard let self, self.observingRetries[event.pid] != nil else { return }
                MainActor.assumeIsolated { self.registry.existingApplication(for: event.pid) }?.retryObserving()
            }
        }
    }

    // MARK: Requests

    private static func description(from found: AXWindowFacts) -> WindowDescription {
        let facts = AccessibilityFacts(
            role: found.role ?? "", subrole: found.subrole ?? "", title: found.title ?? "",
            identifier: found.identifier, isResizable: found.isSizeSettable, isMovable: found.isPositionSettable,
            hasCloseButton: found.closeButton != .missing, hasMinimizeButton: found.minimizeButton != .missing,
            hasZoomButton: found.zoomButton != .missing, hasFullscreenButton: found.fullScreenButton == .enabled,
            isModal: found.isModal)
        return WindowDescription(facts: facts, frame: found.frame ?? .null)
    }

    func describe(_ window: UInt32, pid: Int32, completion: @escaping (WindowDescription?) -> Void) {
        app(pid).describeWindowsForWM([window]) { results in
            guard case .success(let found) = results[window] else { return completion(nil) }
            completion(Self.description(from: found))
        }
    }

    func describe(_ windows: [UInt32], pid: Int32, checkFullscreenButton: Bool,
                  completion: @escaping ([UInt32: WindowDescription]) -> Void) {
        guard !windows.isEmpty else { return completion([:]) }
        app(pid).describeWindowsForWM(windows, checkFullScreenButton: checkFullscreenButton) { results in
            var descriptions: [UInt32: WindowDescription] = [:]
            descriptions.reserveCapacity(results.count)
            for (window, result) in results {
                if case .success(let found) = result {
                    descriptions[window] = Self.description(from: found)
                }
            }
            completion(descriptions)
        }
    }

    func isTabbed(_ window: UInt32, pid: Int32, completion: @escaping (Bool) -> Void) {
        app(pid).tabCount(of: window) { result in
            if case .success(let count) = result { completion(count > 1) } else { completion(false) }
        }
    }

    func focusedWindow(pid: Int32, completion: @escaping (UInt32?) -> Void) {
        app(pid).focusedWindow { result in
            if case .success(let window) = result { completion(window) } else { completion(nil) }
        }
    }

    func setFrame(_ window: UInt32, pid: Int32, to frame: CGRect, completion: @escaping (CGRect?) -> Void) {
        setFrame(window, pid: pid, to: frame, current: nil, completion: completion)
    }

    func setFrame(_ window: UInt32, pid: Int32, to frame: CGRect, current: CGRect?,
                  completion: @escaping (CGRect?) -> Void) {
        app(pid).setFrame(frame, of: window, currentFrame: current) { result in
            switch result {
            case .success(let written): completion(written.actual)
            case .failure(.superseded): break
            case .failure: completion(nil)
            }
        }
    }

    func glide(_ window: UInt32, pid: Int32, to origin: CGPoint) {
        app(pid).glide(origin, of: window)
    }

    func raise(_ window: UInt32, pid: Int32, completion: (() -> Void)?) {
        app(pid).raise(window, completion: completion.map { done in { _ in done() } })
    }

    func close(_ window: UInt32, pid: Int32, completion: @escaping (Bool) -> Void) {
        app(pid).close(window) { result in
            if case .success = result { completion(true) } else { completion(false) }
        }
    }

    func setMinimized(_ window: UInt32, pid: Int32, _ minimized: Bool) {
        app(pid).setMinimized(minimized, of: window)
    }

    func setNativeFullscreen(_ window: UInt32, pid: Int32, _ fullscreen: Bool) {
        app(pid).setNativeFullscreen(fullscreen, of: window)
    }

    @discardableResult
    func setHidden(_ hidden: Bool, for pid: Int32) -> Bool {
        guard let running = NSRunningApplication(processIdentifier: pid), !running.isTerminated else { return false }
        _ = hidden ? running.hide() : running.unhide()
        return true
    }

    func forget(_ window: UInt32, pid: Int32) {
        MainActor.assumeIsolated { registry.existingApplication(for: pid) }?.forgetWindow(window)
    }
}
