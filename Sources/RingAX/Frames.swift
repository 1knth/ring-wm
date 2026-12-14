import ApplicationServices

// Frame and position writes, coalesced per window.
extension AXApplication {
    /// Queues a write. A write already waiting for the window is replaced and completes with `.superseded`.
    func enqueue(_ target: WriteTarget, for window: CGWindowID, _ completion: Completion<AXFrameResult>?) {
        let entry = PendingWrites<Completion<AXFrameResult>>.Entry(
            target: target, requestedAt: uptimeNanoseconds(), completion: completion)
        let (state, replaced, schedule) = lock.withLock {
            () -> (Phase, PendingWrites<Completion<AXFrameResult>>.Entry?, Bool) in
            guard phase == .running else { return (phase, nil, false) }
            counters.frameRequests += 1
            let replaced = writes.put(entry, for: window)
            if replaced != nil { counters.supersededRequests += 1 }
            defer { drainScheduled = true }
            return (phase, replaced, !drainScheduled)
        }
        switch state {
        case .stopped:
            return
        case .terminated:
            if let completion { deliver { completion(.failure(.applicationTerminated)) } }
        case .running:
            if let superseded = replaced?.completion { deliver { superseded(.failure(.superseded)) } }
            if schedule { queue.async { [self] in drainOne() } }
        }
    }

    /// Writes the window that has waited longest, then makes way for other requests before the next one, so a
    /// stream of frames for a slow app does not hold up everything else asked of it.
    private func drainOne() {
        let next = lock.withLock { () -> (CGWindowID, PendingWrites<Completion<AXFrameResult>>.Entry)? in
            guard phase == .running, let window = writes.windows.first, let entry = writes.take(window) else {
                drainScheduled = false
                return nil
            }
            return (window, entry)
        }
        guard let (window, entry) = next else {
            restoreEnhancedUI()
            return
        }
        let result = attempt(requestedAt: entry.requestedAt) { try write(entry.target, to: window) }
        if let completion = entry.completion {
            deliver { completion(result) }
        }
        let more = lock.withLock { () -> Bool in
            if phase == .running, !writes.isEmpty { return true }
            drainScheduled = false
            return false
        }
        if more {
            queue.async { [self] in drainOne() }
        } else {
            restoreEnhancedUI()
        }
    }

    private func write(_ target: WriteTarget, to window: CGWindowID) throws -> AXFrameResult {
        try withElement(window) { element in
            try suspendEnhancedUI()
            lock.withLock { counters.frameWrites += 1 }
            switch target {
            case .frame(let frame):
                // The first size lets a window near a screen edge move; the second restores a size the move
                // clamped. Refusals are not failures: the frame read back says what the window did.
                let size = AXCalls.value(frame.size)
                try calls.set(element, kAXSizeAttribute, size)
                try calls.set(element, kAXPositionAttribute, AXCalls.value(frame.origin))
                try calls.set(element, kAXSizeAttribute, size)
                return AXFrameResult(windowID: window, requested: frame, actual: try readFrame(element))
            case .position(let origin):
                try calls.set(element, kAXPositionAttribute, AXCalls.value(origin))
                let actual = try readFrame(element)
                return AXFrameResult(windowID: window, requested: CGRect(origin: origin, size: actual.size), actual: actual)
            }
        }
    }

    func readFrame(_ element: AXUIElement) throws -> CGRect {
        let values = try calls.values(element, [kAXPositionAttribute, kAXSizeAttribute])
        guard let origin = AXCalls.point(values[0]), let size = AXCalls.size(values[1]) else {
            throw Fault.refused(AXError.noValue.rawValue)
        }
        return CGRect(origin: origin, size: size)
    }

    // MARK: Enhanced User Interface

    /// Turns Enhanced User Interface off for the writes that follow, when the app has it on and no assistive
    /// technology needs it. With it on, apps animate frame changes and fight writes that arrive mid-animation.
    private func suspendEnhancedUI() throws {
        guard !owesEnhancedUI, !assistiveTechnologyIsRunning() else { return }
        guard try calls.value(application, AXAttribute.enhancedUserInterface) as? Bool == true else { return }
        // AppKit answers this write with `.notImplemented` and applies it all the same, so the answer says
        // nothing. The attribute was on, so turning it back on afterwards is right whatever the write did.
        try calls.set(application, AXAttribute.enhancedUserInterface, kCFBooleanFalse)
        owesEnhancedUI = true
        lock.withLock { counters.enhancedUISuspensions += 1 }
    }

    /// Turns Enhanced User Interface back on once no write is waiting, or, after `stop`, at once. Tried again a
    /// few times when the app does not answer, so a busy app is not left without it.
    func restoreEnhancedUI(evenIfStopped: Bool = false, retriesLeft: Int = 5) {
        guard owesEnhancedUI else { return }
        let due = lock.withLock { evenIfStopped ? phase != .terminated : phase == .running && writes.isEmpty }
        guard due else { return }
        do {
            try calls.set(application, AXAttribute.enhancedUserInterface, kCFBooleanTrue)
            owesEnhancedUI = false
        } catch Fault.cannotComplete {
            guard !enhancedUIRetryScheduled else { return }
            guard retriesLeft > 0 else {
                owesEnhancedUI = false
                return
            }
            enhancedUIRetryScheduled = true
            queue.asyncAfter(deadline: .now() + 1) { [self] in
                enhancedUIRetryScheduled = false
                let stopped = lock.withLock { phase == .stopped }
                restoreEnhancedUI(evenIfStopped: evenIfStopped || stopped, retriesLeft: retriesLeft - 1)
            }
        } catch {
            // The app is gone or no longer has the attribute: nothing left to restore.
            owesEnhancedUI = false
        }
    }
}
