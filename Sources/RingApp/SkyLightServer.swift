import AppKit
import RingPolicy
import RingPrivate
import ScreenCaptureKit

// WindowServer through RingPrivate. Everything here is a WindowServer call: none of it waits on an app.

final class SkyLightServer: WindowServer {
    var onEvent: ((ServerEvent) -> Void)?
    let capabilities: ServerCapabilities
    private let scheduler: Scheduler
    /// Full-screen Spaces as of the last look at the displays.
    private var fullscreenSpaces: Set<UInt64> = []
    private var cachedFinderPID: Int32 = 0
    private var cachedWindowManagerPID: Int32 = 0
    private var windowManagerWindows: Set<UInt32> = []
    private var virtualDisplayHandle: RNVirtualDisplayHandle?
    private var virtualDisplayUUID: String?
    private var cachedAgentDisplay: AgentDisplayInfo?
    private(set) var agentDisplayNeedsReposition = false

    private static let wantedEventKinds: [RNEventKind] = [
        .windowClose, .windowMove, .windowResize, .windowLevel,
        .windowUnhide, .windowHide, .windowCreate, .windowDestroy,
        .spaceCreated, .spaceDestroyed, .spaceChange, .frontAppChange,
        .missionControlEnter,
    ]

    init(scheduler: Scheduler) {
        self.scheduler = scheduler
        let found = rn_capabilities()
        capabilities = ServerCapabilities(moveToSpace: found.spaces && found.bridgedMove,
                                          createSpace: found.spaces && found.spaceCreate,
                                          destroySpace: found.spaces && found.spaceDestroy,
                                          focus: found.focus, stages: found.stages)
    }

    /// Starts WindowServer notifications. False when none could be registered.
    func start() -> Bool {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let status = Self.wantedEventKinds.withUnsafeBufferPointer { kinds in
            rn_events_start_filtered({ event, context in
                guard let context else { return }
                Unmanaged<SkyLightServer>.fromOpaque(context).takeUnretainedValue().handle(event.pointee)
            }, context, kinds.baseAddress, kinds.count)
        }
        return status == .success
    }

    func stop() {
        rn_events_stop()
        windowManagerWindows.removeAll()
        stopRecordings()
        releaseAgentDisplay()
        virtualDisplayUUID = nil
    }

    func stopRecordings() {
        let slots = Array(recordings.values)
        recordings.removeAll()
        var ending: [AgentRecorder] = []
        for slot in slots {
            slot.isStopping = true
            if let recorder = slot.recorder {
                ending.append(recorder)
                recorder.stopForShutdown()
            } else {
                slot.completeStart("recording stopped")
            }
        }
        let deadline = DispatchTime.now() + 2
        for recorder in ending { _ = recorder.closed.wait(timeout: deadline) }
    }

    deinit {
        releaseAgentDisplay()
    }

    private func handle(_ event: RNEvent) {
        switch event.kind {
        case .windowCreate:
            if event.pid != 0, event.pid == windowManagerPID() {
                if event.windowID != 0 { windowManagerWindows.insert(event.windowID) }
                onEvent?(.missionControlChanged)
            } else if event.windowID != 0 {
                windowManagerWindows.remove(event.windowID)
            }
            onEvent?(.windowAppeared(event.windowID, pid: event.pid))
        case .windowDestroy:
            if windowManagerWindows.remove(event.windowID) != nil {
                onEvent?(.missionControlChanged)
            }
            onEvent?(.windowsChanged)
        case .windowClose, .windowHide, .windowUnhide, .windowLevel:
            onEvent?(.windowsChanged)
        case .windowMove, .windowResize:
            onEvent?(.frameChanged(event.windowID))
        case .spaceCreated, .spaceDestroyed:
            // Mission Control makes a Space of its own for as long as it is open, and there is no other word
            // from WindowServer that it opened or closed.
            onEvent?(.missionControlChanged)
            onEvent?(.spacesChanged)
        case .spaceChange:
            onEvent?(.spacesChanged)
        case .frontAppChange:
            onEvent?(.frontAppChanged)
        case .missionControlEnter:
            onEvent?(.missionControlChanged)
        default:
            break
        }
    }

    var isMissionControlShowing: Bool { rn_mission_control_is_showing() }

    // MARK: Displays and Spaces

    var hasAgentDisplayHandle: Bool { virtualDisplayHandle != nil }

    var agentDisplay: AgentDisplayInfo? {
        guard let handle = virtualDisplayHandle else { return nil }
        let displayID = rn_virtual_display_id(handle)
        guard displayID != 0 else { return nil }
        if let cached = cachedAgentDisplay, cached.displayID == displayID,
           (!capabilities.moveToSpace || cached.spaceID != 0) {
            let bounds = rn_virtual_display_bounds(displayID)
            guard !bounds.isNull, !bounds.isEmpty else { return nil }
            if bounds != cached.frame {
                let updated = AgentDisplayInfo(displayID: displayID, spaceID: cached.spaceID, frame: bounds)
                cachedAgentDisplay = updated
                return updated
            }
            return cached
        }
        return refreshAgentDisplayInfo(displayID: displayID)
    }

    func ensureAgentDisplay() -> AgentDisplayInfo? {
        if virtualDisplayHandle != nil { return agentDisplay }
        guard NSScreen.screensHaveSeparateSpaces else { return nil }
        guard let handle = rn_virtual_display_create(1920, 1080, true) else { return nil }
        let displayID = rn_virtual_display_id(handle)
        guard displayID != 0 else {
            rn_virtual_display_destroy(handle)
            return nil
        }
        virtualDisplayUUID = nil
        virtualDisplayHandle = handle
        var positioned = rn_virtual_display_reposition(handle)
        recordVirtualDisplayUUID(for: displayID)
        var info = refreshAgentDisplayInfo(displayID: displayID)
        var attempts = 0
        while (info == nil || (capabilities.moveToSpace && info?.spaceID == 0)), attempts < 50 {
            usleep(5000)
            attempts += 1
            if !positioned {
                positioned = rn_virtual_display_reposition(handle)
            }
            info = refreshAgentDisplayInfo(displayID: displayID)
        }
        if !positioned {
            positioned = rn_virtual_display_reposition(handle)
            if positioned {
                info = refreshAgentDisplayInfo(displayID: displayID)
            }
        }
        agentDisplayNeedsReposition = !positioned
        return info
    }

    func releaseAgentDisplay() {
        agentDisplayNeedsReposition = false
        guard let handle = virtualDisplayHandle else {
            cachedAgentDisplay = nil
            return
        }
        rn_virtual_display_destroy(handle)
        virtualDisplayHandle = nil
        cachedAgentDisplay = nil
    }

    func repositionAgentDisplay() {
        agentDisplayNeedsReposition = false
        guard let handle = virtualDisplayHandle else { return }
        _ = rn_virtual_display_reposition(handle)
        let displayID = rn_virtual_display_id(handle)
        if displayID != 0 {
            _ = refreshAgentDisplayInfo(displayID: displayID)
        }
    }

    private func recordVirtualDisplayUUID(for displayID: UInt32) {
        guard virtualDisplayUUID == nil, displayID != 0,
              let uuid = CGDisplayCreateUUIDFromDisplayID(displayID).map({
                  CFUUIDCreateString(nil, $0.takeRetainedValue()) as String
              }), !uuid.isEmpty else { return }
        virtualDisplayUUID = uuid
    }

    @discardableResult
    private func refreshAgentDisplayInfo(displayID: UInt32) -> AgentDisplayInfo? {
        recordVirtualDisplayUUID(for: displayID)
        let frame = rn_virtual_display_bounds(displayID)
        guard !frame.isNull, !frame.isEmpty else { return nil }
        var spaceID: UInt64 = 0
        var list = RNDisplayList()
        if rn_copy_displays(&list) == .success {
            defer { rn_display_list_free(&list) }
            for display in UnsafeBufferPointer(start: list.displays, count: list.count) {
                let displayUUID = String(cString: display.uuid)
                let matchesID = display.displayID == displayID
                let matchesUUID = virtualDisplayUUID.map {
                    !displayUUID.isEmpty && displayUUID.caseInsensitiveCompare($0) == .orderedSame
                } ?? false
                guard matchesID || matchesUUID else { continue }
                if virtualDisplayUUID == nil, !displayUUID.isEmpty {
                    virtualDisplayUUID = displayUUID
                }
                if display.currentSpaceID != 0 {
                    spaceID = display.currentSpaceID
                } else {
                    let spaces = UnsafeBufferPointer(start: display.spaces, count: display.spaceCount)
                    spaceID = spaces.first(where: { $0.type == .user })?.spaceID ?? 0
                }
                break
            }
        }
        let info = AgentDisplayInfo(displayID: displayID, spaceID: spaceID, frame: frame)
        cachedAgentDisplay = info
        return info
    }

    func displaySpaces() -> [DisplaySpaces]? {
        var list = RNDisplayList()
        guard rn_copy_displays(&list) == .success else { return nil }
        defer { rn_display_list_free(&list) }
        let activeVirtualID = virtualDisplayHandle.map { rn_virtual_display_id($0) }
        var displays: [DisplaySpaces] = []
        var allFullscreen: Set<UInt64> = []
        for display in UnsafeBufferPointer(start: list.displays, count: list.count) {
            let spaces = UnsafeBufferPointer(start: display.spaces, count: display.spaceCount).map { space -> SpaceEntry in
                let kind: SpaceKind = space.type == .user ? .user : space.type == .fullscreen ? .fullscreen : .system
                return SpaceEntry(id: space.spaceID, kind: kind, uuid: String(cString: space.uuid))
            }
            for space in spaces where space.kind == .fullscreen { allFullscreen.insert(space.id) }
            let displayUUID = String(cString: display.uuid)
            let matchesVirtualID = display.displayID != 0 && (activeVirtualID == display.displayID || rn_is_virtual_display(display.displayID))
            let matchesVirtualUUID = virtualDisplayUUID.map {
                !displayUUID.isEmpty && displayUUID.caseInsensitiveCompare($0) == .orderedSame
            } ?? false
            if matchesVirtualID || matchesVirtualUUID {
                let resolvedID = display.displayID != 0 ? display.displayID : (activeVirtualID ?? 0)
                if virtualDisplayUUID == nil, !displayUUID.isEmpty, activeVirtualID == resolvedID {
                    virtualDisplayUUID = displayUUID
                }
                if let activeVirtualID, activeVirtualID != 0, activeVirtualID == resolvedID {
                    let sid = display.currentSpaceID != 0
                        ? display.currentSpaceID
                        : (spaces.first(where: { $0.kind == .user })?.id ?? 0)
                    let bounds = rn_virtual_display_bounds(resolvedID)
                    if !bounds.isNull, !bounds.isEmpty {
                        cachedAgentDisplay = AgentDisplayInfo(displayID: resolvedID, spaceID: sid, frame: bounds)
                    }
                }
                continue
            }
            displays.append(DisplaySpaces(display: String(cString: display.identifier), uuid: displayUUID,
                                          shown: display.currentSpaceID, spaces: spaces))
        }
        fullscreenSpaces = allFullscreen
        return displays
    }

    func spaceExists(_ space: UInt64) -> Bool {
        // An id that is no Space, or no longer one, has no type.
        rn_space_type(space) != .unknown
    }

    func move(_ windows: [UInt32], toSpace space: UInt64) -> Bool {
        guard capabilities.moveToSpace, !windows.isEmpty else { return false }
        return rn_move_windows_to_space(windows, windows.count, space) == .success
    }

    func createSpace(forDisplay key: String) -> UInt64? {
        guard capabilities.createSpace else { return nil }
        var status = RNStatus.failed
        let space = rn_create_space(key, &status)
        if space == 0 { Log.warn("could not create a Space on display \(key): status \(status.rawValue)") }
        return space == 0 ? nil : space
    }

    func destroySpace(_ space: UInt64) -> Bool {
        guard capabilities.destroySpace else { return false }
        var status = rn_destroy_space(space)
        // A display's current Space is not removed. On the way out the display was asked to leave it a moment
        // ago, and WindowServer takes a few milliseconds over that.
        var waited = 0
        while status == .invalidArgument, waited < 100, rn_space_type(space) == .user {
            usleep(2000)
            waited += 1
            status = rn_destroy_space(space)
        }
        return status == .success
    }

    func setStage(_ space: UInt64, away: Bool) {
        let offset = away ? StageGeometry.away : .zero
        let status = rn_space_set_offset(space, offset.x, offset.y)
        if status != .success { Log.debug("sliding Space \(space) failed: status \(status.rawValue)") }
    }

    func show(_ spaces: [UInt64]) {
        guard !spaces.isEmpty else { return }
        let status = rn_show_spaces(spaces, spaces.count)
        if status != .success { Log.debug("showing Spaces \(spaces) failed: status \(status.rawValue)") }
    }

    func hide(_ spaces: [UInt64]) {
        guard !spaces.isEmpty else { return }
        let status = rn_hide_spaces(spaces, spaces.count)
        if status != .success { Log.debug("hiding Spaces \(spaces) failed: status \(status.rawValue)") }
    }

    func setFrontApp(_ pid: Int32, ofSpace space: UInt64) {
        let status = rn_space_set_front_process(space, pid)
        if status != .success { Log.debug("making \(pid) the front app of Space \(space) failed: status \(status.rawValue)") }
    }

    func assign(_ pid: Int32, toSpace space: UInt64) {
        let status = rn_process_assign_to_space(pid, space)
        if status != .success { Log.debug("having \(pid) open its windows on Space \(space) failed: status \(status.rawValue)") }
    }

    func setCurrentSpace(_ space: UInt64, forDisplay key: String) {
        let status = rn_display_set_current_space(key, space)
        if status != .success { Log.debug("making Space \(space) current on \(key) failed: status \(status.rawValue)") }
    }

    // MARK: Windows

    private func facts(_ info: RNWindowInfo) -> ServerFacts {
        ServerFacts(exists: info.exists, pid: info.pid, level: Int(info.level), parentID: info.parentID,
                    isDocument: info.isDocument, isVisible: info.isVisible, isMinimized: info.isMinimized,
                    isAppHidden: info.isAppHidden, isChangingFullscreen: info.isChangingFullscreen,
                    spaceID: info.spaceID,
                    isOnFullscreenSpace: fullscreenSpaces.contains(info.spaceID),
                    frame: StageGeometry.actual(info.frame))
    }

    func windows(known: Set<UInt32>) -> [UInt32: ServerFacts]? {
        let extra = Array(known)
        var list = RNWindowInfoList()
        let status: RNStatus = extra.withUnsafeBufferPointer { buffer in
            rn_copy_all_window_infos(0, [.minimized, .appHidden, .orderedOut], buffer.baseAddress, buffer.count, &list)
        }
        guard status == .success else { return nil }
        defer { rn_window_info_list_free(&list) }
        var result: [UInt32: ServerFacts] = [:]
        result.reserveCapacity(list.count)
        for info in UnsafeBufferPointer(start: list.infos, count: list.count) where info.exists {
            result[info.windowID] = facts(info)
        }
        return result
    }

    func facts(_ window: UInt32) -> ServerFacts? {
        let info = rn_window_info(window)
        return info.exists ? facts(info) : nil
    }

    func spaces(of window: UInt32) -> [UInt64] {
        var list = RNSpaceIDList()
        guard rn_copy_window_spaces(window, &list) == .success else { return [] }
        defer { rn_space_id_list_free(&list) }
        return Array(UnsafeBufferPointer(start: list.ids, count: list.count))
    }

    func windows(of pid: Int32) -> [UInt32: ServerFacts] {
        var list = RNWindowInfoList()
        guard rn_copy_all_window_infos(pid, [.anyKind], nil, 0, &list) == .success else { return [:] }
        defer { rn_window_info_list_free(&list) }
        var result: [UInt32: ServerFacts] = [:]
        result.reserveCapacity(list.count)
        for info in UnsafeBufferPointer(start: list.infos, count: list.count) where info.exists {
            result[info.windowID] = facts(info)
        }
        return result
    }

    func watch(_ windows: Set<UInt32>) {
        let ids = Array(windows)
        _ = rn_events_watch_windows(ids, ids.count)
    }

    func cornerRadius(_ window: UInt32) -> CGFloat? {
        guard rn_capabilities().cornerRadii else { return CGFloat(RNFallbackCornerRadius) }
        var reported = false
        let radius = rn_window_corner_radius(window, &reported)
        return reported ? CGFloat(radius) : nil
    }

    func window(at point: CGPoint) -> UInt32? {
        let found = rn_window_at_point(point, rn_main_connection(), nil)
        return found == 0 ? nil : found
    }

    // MARK: Focus and the pointer

    func frontPID() -> Int32 { rn_front_process() }

    func focus(_ window: UInt32, pid: Int32, raise: Bool, previous: UInt32?) {
        guard capabilities.focus else {
            // Without the private calls the app is activated the public way, which brings its windows forward;
            // the caller raises the window through Accessibility so that it is the one in front.
            NSRunningApplication(processIdentifier: pid)?.activate(options: [])
            return
        }
        let status = raise ? rn_focus_window(pid, window) : rn_focus_window_without_raise(pid, window, previous ?? 0)
        if status != .success { Log.debug("focus \(window) of \(pid) failed: status \(status.rawValue)") }
    }

    func desktopPID() -> Int32 {
        if cachedFinderPID > 0, kill(cachedFinderPID, 0) == 0 {
            return cachedFinderPID
        }
        let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier ?? 0
        cachedFinderPID = pid
        return pid
    }

    func dockPID() -> Int32? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
    }

    private func windowManagerPID() -> Int32 {
        if cachedWindowManagerPID > 0, kill(cachedWindowManagerPID, 0) == 0 {
            return cachedWindowManagerPID
        }
        let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.WindowManager").first?.processIdentifier ?? 0
        if pid != cachedWindowManagerPID {
            cachedWindowManagerPID = pid
            windowManagerWindows.removeAll()
        }
        return pid
    }

    func restartDock() {
        guard let pid = dockPID() else { return }
        kill(pid, SIGTERM)
    }

    func focusDesktop(ofScreen frame: CGRect) {
        let pid = desktopPID()
        guard pid > 0 else { return }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let level = Int(CGWindowLevelForKey(.desktopIconWindow))
        let desktops = list.compactMap { entry -> (id: UInt32, bounds: CGRect)? in
            guard (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == level,
                  let id = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let dictionary = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary) else { return nil }
            return (id, bounds)
        }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard let desktop = desktops.first(where: { $0.bounds.contains(center) }) ?? desktops.first else { return }
        let status = rn_focus_window_without_raise(pid, desktop.id, 0)
        if status != .success { Log.debug("focusing the desktop failed: status \(status.rawValue)") }
    }

    // MARK: Agents

    // Every event goes to one process
    // (CGEventPostToPid), never to the HID or session stream, so no event tap sees it, the pointer does not
    // move and nothing counts as the user's doing. Events are posted without pauses between them, a drag's
    // apart: an app takes them in order (measured on macOS 15.7.7).
    func post(_ input: AgentInput, to window: UInt32, pid: Int32) -> Bool {
        /// A mouse or scroll event, made one for the window. Its own location is ignored.
        func send(_ event: CGEvent?, at point: CGPoint) -> Bool {
            guard let event, rn_event_set_window(event, window, point) == .success else { return false }
            // An event made here starts with the modifiers the user is holding at this moment.
            event.flags = []
            event.postToPid(pid)
            return true
        }
        func mouse(_ type: CGEventType, at point: CGPoint, right: Bool = false, clicks: Int = 0) -> Bool {
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero,
                                mouseButton: right ? .right : .left)
            event?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
            return send(event, at: point)
        }
        func key(_ code: CGKeyCode, _ flags: CGEventFlags, typing text: String? = nil) {
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
                event.flags = flags
                if let units = text.map({ Array($0.utf16) }) {
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                }
                event.postToPid(pid)
            }
        }
        func activateUnlessMenuIsOpen() {
            let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
            if windows(of: pid).values.contains(where: { $0.level >= menuLevel }) { return }
            rn_post_active(pid, window, true)
        }
        switch input {
        case .active(let active):
            return rn_post_active(pid, window, active) == .success
        case .click(let point, let right, let count):
            // A view that does not take the first click swallows this one unless its app believes it is active.
            guard rn_post_active(pid, window, true) == .success, mouse(.mouseMoved, at: point) else { return false }
            for click in 1...max(count, 1) {
                _ = mouse(right ? .rightMouseDown : .leftMouseDown, at: point, right: right, clicks: click)
                _ = mouse(right ? .rightMouseUp : .leftMouseUp, at: point, right: right, clicks: click)
            }
            return true
        case .mouseDown(let point, let right, let count):
            guard rn_post_active(pid, window, true) == .success else { return false }
            return mouse(right ? .rightMouseDown : .leftMouseDown, at: point, right: right, clicks: max(count, 1))
        case .mouseDragged(let point):
            return mouse(.leftMouseDragged, at: point, clicks: 1)
        case .mouseUp(let point, let right, let count):
            return mouse(right ? .rightMouseUp : .leftMouseUp, at: point, right: right, clicks: max(count, 1))
        case .move(let point):
            // The app and its window get the event. A tracking area and a tooltip go by the real pointer and
            // do not follow, and Java sees nothing.
            return rn_post_active(pid, window, true) == .success && mouse(.mouseMoved, at: point)
        case .drag(let from, let to):
            guard rn_post_active(pid, window, true) == .success, mouse(.mouseMoved, at: from) else { return false }
            _ = mouse(.leftMouseDown, at: from, clicks: 1)
            // A few places on the way, a display frame apart: AppKit makes one event of those that come faster
            // (the last of eight with no pause, all of eight 15 ms apart). The main thread waits 80 ms.
            let steps = 4
            for step in 1...steps {
                let part = CGFloat(step) / CGFloat(steps)
                _ = mouse(.leftMouseDragged, at: CGPoint(x: from.x + (to.x - from.x) * part,
                                                         y: from.y + (to.y - from.y) * part), clicks: 1)
                usleep(20_000)
            }
            _ = mouse(.leftMouseUp, at: to, clicks: 1)
            return true
        case .scroll(let point, let lines):
            return send(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(lines),
                                wheel2: 0, wheel3: 0), at: point)
        case .text(let text):
            // A character at a time, as typing is. The key code says nothing; the text is what the event carries.
            activateUnlessMenuIsOpen()
            for character in text { key(0, [], typing: String(character)) }
            return true
        case .key(let code, let flags):
            activateUnlessMenuIsOpen()
            let modifiers: [(key: CGKeyCode, flag: CGEventFlags)] = [
                (0x3B, .maskControl), (0x3A, .maskAlternate), (0x38, .maskShift), (0x37, .maskCommand),
            ].filter { flags.contains($0.flag) }
            var held = CGEventFlags()
            func change(_ modifier: CGKeyCode) {
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: modifier, keyDown: true) else { return }
                event.type = .flagsChanged
                event.flags = held
                event.postToPid(pid)
            }
            for modifier in modifiers {
                held.insert(modifier.flag)
                change(modifier.key)
            }
            key(code, flags)
            for modifier in modifiers.reversed() {
                held.remove(modifier.flag)
                change(modifier.key)
            }
            return true
        }
    }

    private var askedToRecord = false

    /// What to answer when ring may not record the screen, nil when it may.
    private func refusalToRecord() -> String? {
        if CGPreflightScreenCaptureAccess() { return nil }
        // Asking is what puts ring in the list in System Settings. Once: every further call would be a no-op.
        if !askedToRecord { CGRequestScreenCaptureAccess() }
        askedToRecord = true
        return "ring may not record the screen: turn on ring in System Settings > Privacy & Security > "
            + "Screen & System Audio Recording, then restart ring"
    }

    func capture(_ window: UInt32, to path: String, native: Bool, completion: @escaping (String?) -> Void) {
        if let refusal = refusalToRecord() { return completion(refusal) }
        let done = { (problem: String?) in DispatchQueue.main.async { completion(problem) } }
        // Every window, not only those on screen: one on a workspace that is not shown is still drawn.
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, error in
            guard let target = content?.windows.first(where: { $0.windowID == window }) else {
                return done(error?.localizedDescription ?? "ScreenCaptureKit does not list window \(window)")
            }
            let filter = SCContentFilter(desktopIndependentWindow: target)
            let configuration = SCStreamConfiguration()
            // One pixel per point, so that a place in the picture is the point to click, unless the pixels of
            // the window's display are asked for.
            let scale = native ? CGFloat(filter.pointPixelScale) : 1
            configuration.width = Int(target.frame.width * scale)
            configuration.height = Int(target.frame.height * scale)
            configuration.showsCursor = false
            configuration.ignoreGlobalClipSingleWindow = true
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, error in
                guard let image else { return done(error?.localizedDescription ?? "window \(window) could not be captured") }
                let url = URL(fileURLWithPath: path) as CFURL
                guard let file = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else {
                    return done("cannot write \(path)")
                }
                CGImageDestinationAddImage(file, image, nil)
                done(CGImageDestinationFinalize(file) ? nil : "cannot write \(path)")
            }
        }
    }

    private var recordings: [UInt32: RecordingSlot] = [:]

    func record(_ window: UInt32, to path: String, cursor: Bool, onEnded: @escaping () -> Void, completion: @escaping (String?) -> Void) {
        if let refusal = refusalToRecord() { return completion(refusal) }
        guard recordings[window] == nil else { return completion("window \(window) is already being recorded") }
        let slot = RecordingSlot(showsCursor: cursor, startCompletion: completion)
        recordings[window] = slot
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [weak self, weak slot] content, error in
            DispatchQueue.main.async { [weak self, weak slot] in
                guard let self, let slot, self.recordings[window] === slot, !slot.isStopping else {
                    slot?.completeStart("recording stopped")
                    return
                }
                guard let target = content?.windows.first(where: { $0.windowID == window }) else {
                    self.recordings[window] = nil
                    slot.completeStart(error?.localizedDescription ?? "ScreenCaptureKit does not list window \(window)")
                    return
                }
                let filter = SCContentFilter(desktopIndependentWindow: target)
                self.startRecording(window, slot: slot, onEnded: onEnded) { ended, started in
                    let recorder = try AgentRecorder(filter: filter, outputURL: URL(fileURLWithPath: path), cursor: cursor, onEnded: ended)
                    slot.recorder = recorder
                    recorder.start(completion: started)
                }
            }
        }
    }

    func startRecording(
        _ window: UInt32,
        slot: RecordingSlot,
        onEnded: @escaping () -> Void,
        begin: (@escaping (String?) -> Void, @escaping (String?) -> Void) throws -> Void
    ) {
        recordings[window] = slot
        do {
            try begin(
                { [weak self, weak slot] problem in
                    guard let self, let slot, self.recordings[window] === slot else { return }
                    self.recordings[window] = nil
                    if let problem { Log.debug("recording of window \(window) ended: \(problem)") }
                    onEnded()
                },
                { [weak self, slot] problem in
                    if let problem {
                        if let self, self.recordings[window] === slot {
                            self.recordings[window] = nil
                        }
                        slot.completeStart(problem)
                        return
                    }
                    if !slot.isStopping {
                        slot.isRunning = true
                    }
                    slot.completeStart(nil)
                }
            )
        } catch {
            if recordings[window] === slot {
                recordings[window] = nil
            }
            slot.completeStart(error.localizedDescription)
        }
    }

    func stopRecording(_ window: UInt32, completion: @escaping (String?) -> Void) {
        guard let slot = recordings[window] else {
            return completion("window \(window) is not being recorded")
        }
        slot.isStopping = true
        if let recorder = slot.recorder {
            recorder.stop(completion: completion)
            return
        }
        recordings[window] = nil
        slot.completeStart("recording stopped")
        completion(nil)
    }

    func isRecording(_ window: UInt32) -> Bool {
        recordings[window] != nil
    }

    func isRecordingWithCursor(_ window: UInt32) -> Bool {
        guard let slot = recordings[window] else { return false }
        return slot.isRunning && !slot.isStopping && slot.showsCursor
    }

    var hasActiveRecordings: Bool { !recordings.isEmpty }

    func updateRecordingCursor(_ update: AgentCursorUpdate, for window: UInt32) {
        recordings[window]?.recorder?.updateCursor(update)
    }

    var cursor: CGPoint { rn_cursor_location() }
    func warpCursor(to point: CGPoint) { _ = rn_warp_cursor(point) }
    var isLeftMouseDown: Bool { CGEventSource.buttonState(.combinedSessionState, button: .left) }
}

final class RecordingSlot {
    let showsCursor: Bool
    var recorder: AgentRecorder?
    var isRunning = false
    var isStopping = false
    private var startCompletion: ((String?) -> Void)?

    init(showsCursor: Bool, startCompletion: @escaping (String?) -> Void) {
        self.showsCursor = showsCursor
        self.startCompletion = startCompletion
    }

    func completeStart(_ problem: String?) {
        let callback = startCompletion
        startCompletion = nil
        callback?(problem)
    }
}
