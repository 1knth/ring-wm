import AppKit
import RingAX
import RingPrivate
import Testing

// These run against the live session, so they run one at a time and each leaves the Spaces as it found them.
@Suite(.serialized) struct LiveSessionTests {
    let macOSMajor = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    var hasCornerRadii: Bool { macOSMajor >= 16 }

    @Test func capabilitiesResolve() {
        let capabilities = rn_capabilities()
        let bridgeAcceptsOperations = !AXRegistry.grantsPerApp
        #expect(capabilities.connection)
        #expect(capabilities.spaces)
        #expect(capabilities.windowQuery)
        #expect(capabilities.bridgedMove == bridgeAcceptsOperations)
        #expect(capabilities.spaceCreate == bridgeAcceptsOperations)
        #expect(capabilities.spaceDestroy == bridgeAcceptsOperations)
        #expect(capabilities.stages == bridgeAcceptsOperations)
        #expect(capabilities.notifyProcs)
        #expect(capabilities.connectionNotifyProcs)
        #expect(capabilities.focus)
        #expect(capabilities.windowAtPoint)
        #expect(capabilities.axWindowID)
        #expect(capabilities.axRemoteToken)
        #expect(capabilities.cornerRadii == hasCornerRadii)
        #expect(rn_main_connection() != 0)

        let count = rn_missing_symbols(nil, 0)
        var names = [UnsafePointer<CChar>?](repeating: nil, count: count)
        #expect(rn_missing_symbols(&names, count) == count)
        let missing = names.compactMap { $0.map { String(cString: $0) } }
        #expect(missing == (hasCornerRadii ? [] : ["SLSWindowIteratorGetCornerRadii"]))
    }

    @Test func symbolLookup() {
        #expect(rn_skylight_symbol("__ZL31RingPrivateNoSuchSymbolForTestv") == nil)
        #expect(rn_skylight_symbol("") == nil)
        let exported = rn_skylight_symbol("_SLSMainConnectionID")
        #expect(exported != nil)
        #expect(exported == dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SLSMainConnectionID"))
    }

    @Test func displaysAndSpacesAreSane() throws {
        var list = RNDisplayList()
        #expect(rn_copy_displays(&list) == .success)
        defer { rn_display_list_free(&list) }
        let all = displayEntries(of: list)
        #expect(!all.isEmpty)

        var activeIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        var activeCount: UInt32 = 0
        CGGetActiveDisplayList(16, &activeIDs, &activeCount)
        var seen = Set<UInt64>()
        var currents = Set<UInt64>()
        for display in all {
            let identifier = String(cString: display.identifier)
            let uuid = String(cString: display.uuid)
            #expect(UUID(uuidString: uuid) != nil, "real UUID: \(uuid)")
            #expect(activeIDs.prefix(Int(activeCount)).contains(display.displayID))
            let ids = spaceEntries(of: display).map(\.spaceID)
            #expect(ids.contains(display.currentSpaceID))
            #expect(Set(ids).count == ids.count)
            #expect(seen.isDisjoint(with: ids))
            seen.formUnion(ids)
            currents.insert(display.currentSpaceID)
            #expect(spaceEntries(of: display).contains { $0.type == .user })
            for space in spaceEntries(of: display) {
                #expect([.user, .system, .fullscreen].contains(space.type))
                #expect(rn_space_type(space.spaceID) == space.type)
            }
            #expect(rn_display_current_space(identifier) == display.currentSpaceID)
            #expect(rn_display_current_space(uuid) == display.currentSpaceID)
            #expect(rn_display_current_space(uuid.lowercased()) == display.currentSpaceID)
        }
        #expect(currents.contains(rn_active_space()))
        #expect(rn_display_current_space("00000000-0000-0000-0000-000000000000") == 0)
        #expect(rn_space_type(0) == .unknown)
        #expect(rn_space_type(UInt64(Int32.max)) == .unknown)
    }

    @Test @MainActor func windowStatesAreReported() throws {
        let start = DesktopSnapshot.now()
        let current = rn_active_space()
        let frame = TestWindow.spot()
        let test = TestWindow(frame: frame)
        defer { test.close() }
        let wid = test.id
        #expect(pump(until: { rn_window_info(wid).isOrderedIn }, timeout: 1))

        // Shown on the current Space.
        var info = rn_window_info(wid)
        #expect(info.exists)
        #expect(info.windowID == wid)
        #expect(info.pid == getpid())
        #expect(info.ownerConnection == rn_main_connection())
        #expect(approximatelyEqual(info.frame, frame), "frame \(info.frame) expected \(frame)")
        #expect(rn_window_frame(wid) == info.frame)
        #expect(info.level == 0)
        #expect(info.parentID == 0)
        #expect(info.attributes == 0x3)
        #expect(info.isOrderedIn)
        #expect(info.spaceID == current)
        #expect(info.isVisible)
        #expect(info.isDocument)
        #expect(!info.isMinimized && !info.isAppHidden && !info.isOrderedOut && !info.isInactiveTab)
        var radiusReported = false
        let radius = rn_window_corner_radius(wid, &radiusReported)
        if !hasCornerRadii {
            #expect(radius == RNFallbackCornerRadius)
            #expect(!radiusReported)
        } else {
            #expect(radius > 0)
        }
        #expect(spaceWindows([current]).contains(wid))
        #expect(spaceWindows([current], owner: 0).contains(wid))
        var all = RNWindowIDList()
        #expect(rn_copy_all_space_windows(getpid(), [], &all) == .success)
        #expect(take(&all).contains(wid))
        var spaceList = RNSpaceIDList()
        #expect(rn_copy_window_spaces(wid, &spaceList) == .success)
        #expect(spaceList.count == 1 && spaceList.ids?[0] == current)
        rn_space_id_list_free(&spaceList)

        // One query for several windows, one of which does not exist.
        var infos = [RNWindowInfo](repeating: RNWindowInfo(), count: 3)
        #expect(rn_copy_window_infos([wid, 0x7fff_fff0, wid], 3, &infos) == .success)
        #expect(infos[0].exists && infos[2].exists && infos[0].frame == info.frame)
        #expect(!infos[1].exists && infos[1].windowID == 0x7fff_fff0)
        #expect(!rn_window_info(0x7fff_fff0).exists)
        #expect(rn_window_frame(0x7fff_fff0).isNull)

        // Ordered out by its app: still on its Space.
        test.window.orderOut(nil)
        #expect(pump(until: { !rn_window_info(wid).isOrderedIn }, timeout: 1))
        info = rn_window_info(wid)
        #expect(info.attributes == 0x1)
        #expect(info.isOrderedOut && !info.isVisible && !info.isMinimized && !info.isAppHidden)
        #expect(info.spaceID == current)
        #expect(!spaceWindows([current]).contains(wid))
        #expect(spaceWindows([current], options: .orderedOut).contains(wid))
        #expect(!spaceWindows([current], options: [.minimized, .appHidden]).contains(wid))

        // Minimized.
        test.window.orderFrontRegardless()
        #expect(pump(until: { rn_window_info(wid).isVisible }, timeout: 1))
        test.window.miniaturize(nil)
        #expect(pump(until: { rn_window_info(wid).isMinimized }, timeout: 3))
        info = rn_window_info(wid)
        #expect(info.tags & 0x1000_0000_0000_0000 != 0)
        #expect(!info.isVisible && !info.isOrderedIn && !info.isOrderedOut && !info.isAppHidden)
        #expect(info.spaceID == current)
        #expect(!spaceWindows([current]).contains(wid))
        #expect(spaceWindows([current], options: .minimized).contains(wid))
        #expect(!spaceWindows([current], options: [.appHidden, .orderedOut]).contains(wid))
        test.window.deminiaturize(nil)
        #expect(pump(until: { rn_window_info(wid).isVisible }, timeout: 3))

        // App hidden: this test process, which is not the active app, so nothing else changes.
        NSApp.hide(nil)
        #expect(pump(until: { rn_window_info(wid).isAppHidden }, timeout: 2))
        info = rn_window_info(wid)
        #expect(info.tags & 0x80_0000_0000 != 0)
        #expect(!info.isVisible && !info.isOrderedIn && !info.isMinimized && !info.isOrderedOut)
        #expect(spaceWindows([current], options: .appHidden).contains(wid))
        #expect(!spaceWindows([current], options: [.minimized, .orderedOut]).contains(wid))
        NSApp.unhideWithoutActivation()
        #expect(pump(until: { rn_window_info(wid).isVisible }, timeout: 2))

        #expect(rn_front_process() != getpid(), "the tests never take focus from the user's app")

        // Let the minimize animation's own short-lived Spaces go before comparing.
        #expect(pump(until: { DesktopSnapshot.now() == start }, timeout: 2), "\(DesktopSnapshot.now()) vs \(start)")
    }

    @Test(.enabled(if: rn_capabilities().bridgedMove)) @MainActor func bridgedMoveRoundTrip() async throws {
        let start = DesktopSnapshot.now()
        let display = try #require(mainDisplay())
        let home = display.currentSpaceID
        let stash = try #require(Array(zip(display.spaces, display.types)).last { $0.1 == .user && $0.0 != home }?.0)
        let frame = TestWindow.spot(offset: 30)
        let test = TestWindow(frame: frame)
        defer { test.close() }
        let wid = test.id
        #expect(pump(until: { rn_window_info(wid).isOrderedIn && rn_window_space(wid) == home }, timeout: 1))
        let before = rn_window_frame(wid)

        // Hand the window's element to an Accessibility client while it is on screen, as ring does when it
        // first sees a window: only elements handed out before have a remote token number. This process is the
        // app, so its main run loop answers; it is free while the work runs on another thread.
        let pid = getpid()
        let listed: Bool = await Task.detached {
            let app = AXUIElementCreateApplication(pid)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
                  let windows = value as? [AXUIElement] else { return false }
            return windows.contains { element in
                var check: UInt32 = 0
                return rn_ax_window_id(element, &check) == .success && check == wid
            }
        }.value
        #expect(listed)

        // Away to a Space that is not on screen.
        var started = Date()
        #expect(rn_move_windows_to_space([wid], 1, stash) == .success)
        var late = [UInt32](repeating: 0, count: 1)
        #expect(rn_wait_windows_on_space([wid], 1, stash, 1, &late) == 0)
        let awayTime = Date().timeIntervalSince(started)
        var info = rn_window_info(wid)
        #expect(info.spaceID == stash)
        #expect(info.frame == before)
        #expect(info.isVisible && info.isOrderedIn && info.attributes == 0x3)
        #expect(spaceWindows([stash]).contains(wid))
        #expect(!spaceWindows([home]).contains(wid))
        let onScreen = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        #expect(!onScreen.contains { ($0[kCGWindowNumber as String] as? UInt32) == wid })
        #expect(DesktopSnapshot.now() == start, "moving a window must not switch the Space")

        // Its app's window list leaves it out now; the remote token sweep finds it.
        let (status, found): (RNStatus, [UInt32]) = await Task.detached {
            var list = RNAXWindowList()
            let status = rn_ax_copy_windows_by_token(pid, [wid], 1, 5, &list)
            defer { rn_ax_window_list_free(&list) }
            guard let windows = list.windows else { return (status, []) }
            return (status, (0..<list.count).map { index in
                var check: UInt32 = 0
                let element = windows[index].element.takeUnretainedValue()
                return rn_ax_window_id(element, &check) == .success && check == windows[index].windowID ? check : 0
            })
        }.value
        #expect(status == .success)
        #expect(found == [wid])

        // And back, to the same place.
        started = Date()
        #expect(rn_move_windows_to_space([wid], 1, home) == .success)
        #expect(rn_wait_windows_on_space([wid], 1, home, 1, &late) == 0)
        let backTime = Date().timeIntervalSince(started)
        info = rn_window_info(wid)
        #expect(info.spaceID == home)
        #expect(info.frame == before)
        #expect(info.isVisible && info.isOrderedIn)
        #expect(awayTime < 0.1 && backTime < 0.1, "away \(awayTime) back \(backTime)")
        print("bridged move: away \(String(format: "%.1f", awayTime * 1000)) ms, back \(String(format: "%.1f", backTime * 1000)) ms")

        // A window that never arrives is reported back.
        #expect(rn_wait_windows_on_space([0x7fff_fff0], 1, home, 0.02, &late) == 1)
        #expect(late == [0x7fff_fff0])
        #expect(rn_move_windows_to_space([wid], 1, 0) == .invalidArgument)
        #expect(DesktopSnapshot.now() == start)
    }

    @Test @MainActor func notifyEventsArrive() throws {
        receivedEvents = []
        eventsOffMainThread = 0
        #expect(rn_events_start(recordEvent, nil) == .success)
        defer { rn_events_stop() }
        #expect(rn_events_unregistered_kinds(nil, 0) == 0, "every kind accepted on this macOS")
        let current = rn_active_space()

        let test = TestWindow(frame: TestWindow.spot(offset: 60))
        let wid = test.id
        func got(_ kind: RNEventKind) -> Bool { receivedEvents.contains { $0.kind == kind && $0.windowID == wid } }
        #expect(pump(until: { got(.windowCreate) }, timeout: 2))
        let created = receivedEvents.first { $0.kind == .windowCreate && $0.windowID == wid }
        #expect(created?.spaceID == current)
        #expect(created?.pid == getpid())

        #expect(rn_events_watch_windows([wid], 1) == .success)
        test.window.setFrameOrigin(NSPoint(x: test.window.frame.minX + 10, y: test.window.frame.minY))
        #expect(pump(until: { got(.windowMove) }, timeout: 2))
        test.window.setContentSize(NSSize(width: test.window.frame.width + 10, height: 100))
        #expect(pump(until: { got(.windowResize) }, timeout: 2))
        test.window.orderOut(nil)
        #expect(pump(until: { got(.windowHide) }, timeout: 2))
        test.window.orderFrontRegardless()
        #expect(pump(until: { got(.windowUnhide) }, timeout: 2))
        test.close()
        #expect(pump(until: { got(.windowDestroy) }, timeout: 2))
        #expect(receivedEvents.first { $0.kind == .windowDestroy && $0.windowID == wid }?.spaceID == current)
        #expect(eventsOffMainThread == 0)
        #expect(rn_events_watch_windows(nil, 0) == .success)

        // Nothing after stopping.
        rn_events_stop()
        #expect(rn_events_unregistered_kinds(nil, 0) == 0)
        receivedEvents = []
        let quiet = TestWindow(frame: TestWindow.spot(offset: 90))
        pump(0.2)
        quiet.close()
        pump(0.1)
        #expect(!receivedEvents.contains { $0.windowID == quiet.id })
    }

    @Test(.enabled(if: rn_capabilities().spaceCreate)) @MainActor func spaceCreateAndDestroyRoundTrip() throws {
        TestWindow.setUpAppKit()
        let start = DesktopSnapshot.now()
        let display = try #require(start.displays.first)
        receivedEvents = []
        #expect(rn_events_start(recordEvent, nil) == .success)
        defer { rn_events_stop() }

        var status = RNStatus.failed
        let created = rn_create_space(display.identifier, &status)
        var destroyed = false
        defer {
            if created != 0 && !destroyed { _ = rn_destroy_space(created) }
        }
        #expect(status == .success)
        #expect(created != 0)
        let during = DesktopSnapshot.now()
        let grown = try #require(during.displays.first)
        #expect(grown.spaces == display.spaces + [created], "the new Space goes at the end")
        #expect(grown.types.last == .user)
        #expect(grown.currentSpaceID == display.currentSpaceID, "creating a Space must not switch to it")
        #expect(pump(until: { receivedEvents.contains { $0.kind == .spaceCreated && $0.spaceID == created } }, timeout: 2))

        // Refused: the current Space, an id that is no Space.
        #expect(rn_destroy_space(display.currentSpaceID) == .invalidArgument)
        #expect(rn_destroy_space(0x7fff_fff0) == .notFound)

        let removing = Date()
        #expect(rn_destroy_space(created) == .success)
        destroyed = true
        #expect(pump(until: { DesktopSnapshot.now() == start }, timeout: 2), "\(DesktopSnapshot.now()) vs \(start)")
        print("Space \(created) removed after \(Int(Date().timeIntervalSince(removing) * 1000)) ms")
        #expect(pump(until: { receivedEvents.contains { $0.kind == .spaceDestroyed && $0.spaceID == created } }, timeout: 2))
        #expect(rn_create_space("00000000-0000-0000-0000-000000000000", &status) == 0)
        #expect(status == .notFound)
    }

    @Test @MainActor func windowAtPointFindsTestWindow() throws {
        // Above ordinary panels, so other tests' windows cannot cover the point.
        let frame = TestWindow.spot(width: 200, height: 120, offset: 120)
        let test = TestWindow(frame: frame, level: .screenSaver)
        defer { test.close() }
        let wid = test.id
        #expect(pump(until: { rn_window_info(wid).isOrderedIn }, timeout: 1))
        pump(0.05)
        let point = CGPoint(x: frame.midX, y: frame.midY)
        var owner: Int32 = 0
        #expect(rn_window_at_point(point, 0, &owner) == wid)
        #expect(owner == rn_main_connection())
        let below = rn_window_at_point(point, rn_main_connection(), &owner)
        #expect(below != wid)
        #expect(below == 0 || owner != rn_main_connection())
        #expect(rn_window_at_point(CGPoint(x: CGFloat.nan, y: 0), 0, nil) == 0)
    }

    @Test func focusAndPointerHelpers() {
        #expect(rn_front_process() > 0)
        #expect(rn_front_process() != getpid(), "the tests never take focus from the user's app")
        #expect(rn_focus_window(0, 1) == .invalidArgument)
        #expect(rn_focus_window(getpid(), 0) == .invalidArgument)
        #expect(rn_focus_window(99_999_999, 1) == .notFound)
        #expect(rn_focus_window_without_raise(99_999_999, 1, 0) == .notFound)

        let location = rn_cursor_location()
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        #expect(ids.prefix(Int(count)).contains { CGDisplayBounds($0).insetBy(dx: -1, dy: -1).contains(location) })
        #expect(rn_warp_cursor(CGPoint(x: CGFloat.infinity, y: 0)) == .invalidArgument)
    }

    @Test func missionControlIsNotShowing() {
        #expect(!rn_mission_control_is_showing())
    }

    @Test func accessibilityArgumentChecks() {
        var list = RNAXWindowList()
        #expect(rn_ax_copy_windows_by_token(0, nil, 0, 1, &list) == .invalidArgument)
        #expect(rn_ax_copy_windows_by_token(getpid(), [1], 0, 1, &list) == .success)
        #expect(list.count == 0)
        var wid: UInt32 = 7
        let app = AXUIElementCreateApplication(getpid())
        #expect(rn_ax_window_id(app, &wid) != .success)
        #expect(wid == 0)
    }
}
