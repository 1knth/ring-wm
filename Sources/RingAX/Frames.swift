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
            enhancedUICheckedInBurst = false
            restoreEnhancedUI()
            scheduleHousekeepingIfPending()
            return
        }
        enhancedUIRestoreWork?.cancel()
        enhancedUIRestoreWork = nil
        let isGlide: Bool
        if case .glide = entry.target { isGlide = true } else { isGlide = false }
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
        } else if isGlide, lock.withLock({ phase == .running }) {
            scheduleDeferredEnhancedUIRestore()
            scheduleHousekeepingIfPending()
        } else {
            enhancedUICheckedInBurst = false
            restoreEnhancedUI()
            scheduleHousekeepingIfPending()
        }
    }

    private static func approx(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= 0.5 }
    private static func approx(_ a: CGPoint, _ b: CGPoint) -> Bool { approx(a.x, b.x) && approx(a.y, b.y) }
    private static func approx(_ a: CGSize, _ b: CGSize) -> Bool { approx(a.width, b.width) && approx(a.height, b.height) }

    private func write(_ target: WriteTarget, to window: CGWindowID) throws -> AXFrameResult {
        try withElement(window) { element in
            if case .frame(let frame, let current?) = target,
               Self.approx(current.origin, frame.origin), Self.approx(current.size, frame.size) {
                let actual = try readFrame(element)
                if Self.approx(actual.origin, frame.origin), Self.approx(actual.size, frame.size) {
                    return AXFrameResult(windowID: window, requested: frame, actual: actual)
                }
            }
            try suspendEnhancedUI()
            lock.withLock { counters.frameWrites += 1 }
            switch target {
            case .frame(let frame, let current):
                let actual = try applyFrame(frame, current: current, to: element)
                return AXFrameResult(windowID: window, requested: frame, actual: actual)
            case .position(let origin):
                try calls.set(element, kAXPositionAttribute, AXCalls.value(origin))
                let actual = try readFrame(element)
                return AXFrameResult(windowID: window, requested: CGRect(origin: origin, size: actual.size), actual: actual)
            case .glide(let origin):
                try calls.set(element, kAXPositionAttribute, AXCalls.value(origin))
                let unread = CGRect(origin: origin, size: .zero)
                return AXFrameResult(windowID: window, requested: unread, actual: unread)
            }
        }
    }

    private func applyFrame(_ frame: CGRect, current: CGRect?, to element: AXUIElement) throws -> CGRect {
        let sizeVal = AXCalls.value(frame.size)
        let posVal = AXCalls.value(frame.origin)
        if let current, current.width > 0, current.height > 0 {
            let sameSize = Self.approx(current.size, frame.size)
            let sameOrigin = Self.approx(current.origin, frame.origin)
            if sameSize && !sameOrigin {
                try calls.set(element, kAXPositionAttribute, posVal)
                var actual = try readFrame(element)
                if !Self.approx(actual.size, frame.size) || !Self.approx(actual.origin, frame.origin) {
                    if !Self.approx(actual.size, frame.size) { try calls.set(element, kAXSizeAttribute, sizeVal) }
                    if !Self.approx(actual.origin, frame.origin) {
                        try calls.set(element, kAXPositionAttribute, posVal)
                        try calls.set(element, kAXSizeAttribute, sizeVal)
                    }
                    actual = try readFrame(element)
                }
                return actual
            }
            if sameOrigin && !sameSize {
                try calls.set(element, kAXSizeAttribute, sizeVal)
                var actual = try readFrame(element)
                if !Self.approx(actual.origin, frame.origin) {
                    try calls.set(element, kAXPositionAttribute, posVal)
                    try calls.set(element, kAXSizeAttribute, sizeVal)
                    actual = try readFrame(element)
                }
                return actual
            }
            if frame.width >= current.width - 0.5 && frame.height >= current.height - 0.5 {
                try calls.set(element, kAXPositionAttribute, posVal)
                try calls.set(element, kAXSizeAttribute, sizeVal)
                var actual = try readFrame(element)
                if !Self.approx(actual.origin, frame.origin) {
                    try calls.set(element, kAXSizeAttribute, sizeVal)
                    try calls.set(element, kAXPositionAttribute, posVal)
                    try calls.set(element, kAXSizeAttribute, sizeVal)
                    actual = try readFrame(element)
                }
                return actual
            }
        }
        try calls.set(element, kAXSizeAttribute, sizeVal)
        try calls.set(element, kAXPositionAttribute, posVal)
        var actual = try readFrame(element)
        if actual.width < frame.width - 0.5 || actual.height < frame.height - 0.5 {
            try calls.set(element, kAXSizeAttribute, sizeVal)
            actual = try readFrame(element)
        }
        return actual
    }

    func readFrame(_ element: AXUIElement) throws -> CGRect {
        let values = try calls.values(element, [kAXPositionAttribute, kAXSizeAttribute])
        guard let origin = AXCalls.point(values[0]), let size = AXCalls.size(values[1]) else {
            throw Fault.refused(AXError.noValue.rawValue)
        }
        return CGRect(origin: origin, size: size)
    }

    // MARK: Enhanced User Interface

    private func suspendEnhancedUI() throws {
        guard !owesEnhancedUI, !enhancedUICheckedInBurst, !assistiveTechnologyIsRunning() else { return }
        enhancedUICheckedInBurst = true
        guard try calls.value(application, AXAttribute.enhancedUserInterface) as? Bool == true else { return }
        try calls.set(application, AXAttribute.enhancedUserInterface, kCFBooleanFalse)
        owesEnhancedUI = true
        lock.withLock { counters.enhancedUISuspensions += 1 }
    }

    private func scheduleDeferredEnhancedUIRestore() {
        enhancedUIRestoreWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.enhancedUIRestoreWork = nil
            guard self.lock.withLock({ self.phase == .running && self.writes.isEmpty }) else { return }
            self.enhancedUICheckedInBurst = false
            self.restoreEnhancedUI()
        }
        enhancedUIRestoreWork = work
        queue.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func restoreEnhancedUI(evenIfStopped: Bool = false, retriesLeft: Int = 5) {
        enhancedUIRestoreWork?.cancel()
        enhancedUIRestoreWork = nil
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
