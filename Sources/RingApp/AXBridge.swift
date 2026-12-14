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

    // MARK: Events

    private func handle(_ event: AXEvent) {
        switch event.kind {
        case .focusedWindowChanged, .mainWindowChanged, .applicationActivated, .applicationDeactivated:
            onEvent?(.focusChanged(pid: event.pid))
        case .windowCreated, .windowMiniaturized, .windowDeminiaturized, .windowDestroyed, .applicationHidden,
             .applicationShown, .applicationTerminated:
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

    func describe(_ window: UInt32, pid: Int32, completion: @escaping (WindowDescription?) -> Void) {
        app(pid).describeWindow(window) { result in
            guard case .success(let found) = result else { return completion(nil) }
            let facts = AccessibilityFacts(
                role: found.role ?? "", subrole: found.subrole ?? "", title: found.title ?? "",
                identifier: found.identifier, isResizable: found.isSizeSettable, isMovable: found.isPositionSettable,
                hasCloseButton: found.closeButton != .missing, hasMinimizeButton: found.minimizeButton != .missing,
                hasZoomButton: found.zoomButton != .missing, hasFullscreenButton: found.fullScreenButton == .enabled,
                isModal: found.isModal)
            completion(WindowDescription(facts: facts, frame: found.frame ?? .null))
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
        app(pid).setFrame(frame, of: window) { result in
            switch result {
            case .success(let written): completion(written.actual)
            case .failure(.superseded): break
            case .failure: completion(nil)
            }
        }
    }

    func raise(_ window: UInt32, pid: Int32) {
        app(pid).raise(window)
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

    func forget(_ window: UInt32, pid: Int32) {
        MainActor.assumeIsolated { registry.existingApplication(for: pid) }?.forgetWindow(window)
    }
}
