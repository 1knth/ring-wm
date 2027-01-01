import CoreGraphics
import RingAX
import RingLang
import RingModel
import RingPolicy
import Testing
@testable import RingApp

private func baseSnapshot(
    osVersion: String = "15.7.7",
    osBuild: String? = "24G720",
    osMajor: Int = 15,
    grantsPerApp: Bool = false,
    configuredHideMethod: HideMethod = .auto,
    configuredTrackpadSwipe: TrackpadSwipe = .threeFinger,
    running: Doctor.RunningRing? = Doctor.RunningRing(
        humanReadable: "ring 0.4 (speaks i3 4.23)",
        accessibilityGranted: true,
        accessibilityLevel: .allApps,
        eventTapRunning: true,
        secureInput: false,
        hideMethod: "space",
        pausedForPermission: false
    ),
    runningPIDWithoutIPC: pid_t? = nil,
    capabilities: Doctor.Capabilities = Doctor.Capabilities(),
    missingSymbols: [String] = ["SLSWindowIteratorGetCornerRadii"],
    displays: [DisplaySpaces] = [DisplaySpaces(display: "A", uuid: "A", shown: 1, spaces: [SpaceEntry(id: 1, kind: .user)])],
    outputs: [OutputInfo] = [OutputInfo(name: "Built-in", uuid: "A", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                        visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875), isPrimary: true, scale: 2)],
    autoSwooshEnabled: Bool = false,
    macOSThreeFingerSpaceSwipeEnabled: Bool = false,
    macOSFourFingerSpaceSwipeEnabled: Bool = false,
    macOSThreeFingerDragEnabled: Bool = false,
    screensHaveSeparateSpaces: Bool = true,
    otherTilersWarning: String? = nil
) -> Doctor.Snapshot {
    Doctor.Snapshot(
        ringVersion: "0.4",
        architecture: "arm64",
        osVersion: osVersion,
        osBuild: osBuild,
        osMajor: osMajor,
        grantsPerApp: grantsPerApp,
        settingName: AXRegistry.settingName(grantsPerApp: grantsPerApp, osMajor: osMajor),
        logPath: "/tmp/ring.log",
        configPath: "/tmp/config",
        configErrorCount: 0,
        configWarnings: [],
        configuredHideMethod: configuredHideMethod,
        configuredTrackpadSwipe: configuredTrackpadSwipe,
        socketPath: "/tmp/ring.sock",
        running: running,
        runningPIDWithoutIPC: runningPIDWithoutIPC,
        capabilities: capabilities,
        missingSymbols: missingSymbols,
        displays: displays,
        outputs: outputs,
        autoSwooshEnabled: autoSwooshEnabled,
        macOSThreeFingerSpaceSwipeEnabled: macOSThreeFingerSpaceSwipeEnabled,
        macOSFourFingerSpaceSwipeEnabled: macOSFourFingerSpaceSwipeEnabled,
        macOSThreeFingerDragEnabled: macOSThreeFingerDragEnabled,
        screensHaveSeparateSpaces: screensHaveSeparateSpaces,
        otherTilersWarning: otherTilersWarning
    )
}

private func runDoctor(_ snapshot: Doctor.Snapshot) -> (code: Int32, lines: [String]) {
    var lines: [String] = []
    let code = Doctor.diagnose(snapshot) { lines.append($0) }
    return (code, lines)
}

@Suite struct DoctorTests {
    @Test func healthyMacOS15OmitsExpectedCornerRadiusMissingSymbol() {
        let result = runDoctor(baseSnapshot())
        #expect(result.code == 0)
        #expect(result.lines.contains("ok    ring 0.4 (arm64) on macOS 15.7.7 (24G720)"))
        #expect(result.lines.contains("ok    Accessibility is granted to ring"))
        #expect(result.lines.contains("ok    key bindings: event tap is active"))
        #expect(result.lines.contains("ok    Spaces: hidden windows move to a Space (hide_method space)"))
        #expect(!result.lines.contains { $0.contains("cannot be slid") })
        #expect(result.lines.contains("ok    corner radii: using 12 pt fallback (macOS 15)"))
        #expect(result.lines.contains("ok    displays: 1 connected (Built-in 1440x900 (visible 1440x875, 1 desktop))"))
        #expect(!result.lines.contains { $0.contains("not found in SkyLight:") })
    }

    @Test func macOS27_3ChooseAppsFailsWithOverrideGuidance() {
        let caps = Doctor.Capabilities(bridgedMove: false, spaceCreate: false, spaceDestroy: false, stages: false, cornerRadii: true)
        let running = Doctor.RunningRing(
            humanReadable: "ring 0.4 (speaks i3 4.23)",
            accessibilityGranted: false,
            accessibilityLevel: .perApp,
            eventTapRunning: false,
            secureInput: false,
            hideMethod: "corner",
            pausedForPermission: true
        )
        let result = runDoctor(baseSnapshot(
            osVersion: "27.3",
            osBuild: "26D100",
            osMajor: 27,
            grantsPerApp: true,
            running: running,
            capabilities: caps,
            missingSymbols: [],
            autoSwooshEnabled: true
        ))
        #expect(result.code == 1)
        #expect(result.lines.contains { $0.hasPrefix("FAIL  ") && $0.contains("chosen apps only") && $0.contains("Override System Protections") })
        #expect(result.lines.contains { $0.hasPrefix("note  Spaces: macOS 27.3+ ignores private Space operations") })
        #expect(result.lines.contains("ok    corner radii: read on demand from SkyLight"))
        #expect(!result.lines.contains { $0.contains("switch to a Space with open windows") })
    }

    @Test func macOS27_3AllAppsPassesWithOneDesktopAndNotesSeveral() {
        let caps = Doctor.Capabilities(bridgedMove: false, spaceCreate: false, spaceDestroy: false, stages: false, cornerRadii: true)
        let running = Doctor.RunningRing(
            humanReadable: "ring 0.4 (speaks i3 4.23)",
            accessibilityGranted: true,
            accessibilityLevel: .allApps,
            eventTapRunning: true,
            secureInput: false,
            hideMethod: "corner",
            pausedForPermission: false
        )
        let single = runDoctor(baseSnapshot(
            osVersion: "27.3",
            osBuild: nil,
            osMajor: 27,
            grantsPerApp: true,
            running: running,
            capabilities: caps,
            missingSymbols: [],
            autoSwooshEnabled: true
        ))
        #expect(single.code == 0)
        #expect(single.lines.contains("ok    System & App Protection Override is granted to ring for all apps"))
        #expect(!single.lines.contains { $0.contains("switch to a Space with open windows") })

        let extraDesktops = [DisplaySpaces(display: "A", uuid: "A", shown: 1, spaces: [
            SpaceEntry(id: 1, kind: .user),
            SpaceEntry(id: 2, kind: .user),
            SpaceEntry(id: 3, kind: .fullscreen),
        ])]
        let multi = runDoctor(baseSnapshot(
            osVersion: "27.3",
            osBuild: nil,
            osMajor: 27,
            grantsPerApp: true,
            running: running,
            capabilities: caps,
            missingSymbols: [],
            displays: extraDesktops
        ))
        #expect(multi.code == 0)
        #expect(multi.lines.contains("ok    displays: 1 connected (Built-in 1440x900 (visible 1440x875, 2 desktops, 1 fullscreen))"))
        #expect(multi.lines.contains("note  \(WindowManager.severalDesktopsNote)"))
    }

    @Test func deadEventTapFailsEvenWhenTrusted() {
        let running = Doctor.RunningRing(
            humanReadable: "ring 0.4 (speaks i3 4.23)",
            accessibilityGranted: true,
            accessibilityLevel: .allApps,
            eventTapRunning: false,
            secureInput: false,
            hideMethod: "space",
            pausedForPermission: false
        )
        let result = runDoctor(baseSnapshot(running: running))
        #expect(result.code == 1)
        #expect(result.lines.contains("FAIL  key bindings: event tap is not active"))
    }

    @Test func olderRunningRingWithoutGrantFieldsReportsNote() {
        let running = Doctor.RunningRing(
            humanReadable: "ring 0.3 (speaks i3 4.23)",
            accessibilityGranted: nil,
            accessibilityLevel: nil,
            eventTapRunning: nil,
            secureInput: nil,
            hideMethod: nil,
            pausedForPermission: nil
        )
        let result = runDoctor(baseSnapshot(running: running))
        #expect(result.code == 0)
        #expect(result.lines.contains("note  running ring did not report its Accessibility grant (update and restart ring)"))
    }

    @Test func runningProcessWithoutIPCSocketIsReportedDistinctly() {
        let waiting = runDoctor(baseSnapshot(running: nil, runningPIDWithoutIPC: 4242))
        #expect(waiting.code == 0)
        #expect(waiting.lines.contains { $0.contains("pid 4242") && $0.contains("not answering") })

        let stopped = runDoctor(baseSnapshot(running: nil, runningPIDWithoutIPC: nil))
        #expect(stopped.code == 0)
        #expect(stopped.lines.contains("note  ring is not running (no socket at /tmp/ring.sock)"))
    }

    @Test func partialSpaceSupportMatchesHideMethod() {
        let partial = Doctor.Capabilities(bridgedMove: true, spaceCreate: false, spaceDestroy: true, stages: false)
        let extra = [DisplaySpaces(display: "A", uuid: "A", shown: 1, spaces: [
            SpaceEntry(id: 1, kind: .user),
            SpaceEntry(id: 2, kind: .user),
        ])]

        let autoResult = runDoctor(baseSnapshot(configuredHideMethod: .auto, capabilities: partial, displays: extra))
        #expect(autoResult.code == 0)
        #expect(autoResult.lines.contains("note  Spaces: unavailable (making a Space); hidden windows are parked at the screen corner instead"))
        #expect(autoResult.lines.contains("note  \(WindowManager.severalDesktopsNote)"))

        let spaceResult = runDoctor(baseSnapshot(configuredHideMethod: .space, capabilities: partial, displays: extra))
        #expect(spaceResult.code == 0)
        #expect(spaceResult.lines.contains("ok    Spaces: hidden windows move to a Space (hide_method space)"))
        #expect(!spaceResult.lines.contains("note  \(WindowManager.severalDesktopsNote)"))
    }

    @Test func hideMethodAutoDefaultsToSpaceAndStageIsOptIn() {
        let autoResult = runDoctor(baseSnapshot(configuredHideMethod: .auto))
        #expect(autoResult.code == 0)
        #expect(autoResult.lines.contains("ok    Spaces: hidden windows move to a Space (hide_method space)"))
        #expect(!autoResult.lines.contains { $0.contains("hide_method stage") })

        let stageResult = runDoctor(baseSnapshot(configuredHideMethod: .stage))
        #expect(stageResult.code == 0)
        #expect(stageResult.lines.contains("ok    Spaces: every workspace can have a Space of its own and a switch slides two Spaces (hide_method stage)"))

        let noStages = Doctor.Capabilities(stages: false)
        let stageFallback = runDoctor(baseSnapshot(configuredHideMethod: .stage, capabilities: noStages))
        #expect(stageFallback.code == 0)
        #expect(stageFallback.lines.contains("ok    Spaces: hidden windows move to a Space (hide_method space)"))
        #expect(stageFallback.lines.contains { $0.hasPrefix("note  Spaces: a Space cannot be slid") })

        let autoNoStages = runDoctor(baseSnapshot(configuredHideMethod: .auto, capabilities: noStages))
        #expect(autoNoStages.code == 0)
        #expect(autoNoStages.lines.contains("ok    Spaces: hidden windows move to a Space (hide_method space)"))
        #expect(!autoNoStages.lines.contains { $0.contains("cannot be slid") })

        let cornerResult = runDoctor(baseSnapshot(configuredHideMethod: .corner))
        #expect(cornerResult.code == 0)
        #expect(cornerResult.lines.contains("ok    Spaces: corner parking configured (hide_method corner)"))
    }

    @Test func macOS27_0To27_2ReportsDeviceControlNameAndMissingCornerRadiiSymbol() {
        let caps = Doctor.Capabilities(cornerRadii: false)
        let result = runDoctor(baseSnapshot(
            osVersion: "27.1",
            osBuild: "26B10",
            osMajor: 27,
            grantsPerApp: false,
            capabilities: caps,
            missingSymbols: ["SLSWindowIteratorGetCornerRadii"]
        ))
        #expect(result.code == 0)
        #expect(result.lines.contains("ok    Device Control and Data Access is granted to ring"))
        #expect(result.lines.contains("note  corner radii: SkyLight query missing; using 12 pt fallback"))
        #expect(result.lines.contains("      not found in SkyLight: SLSWindowIteratorGetCornerRadii"))
    }

    @Test func trackpadSwipeConflictNoteCoversThreeAndFourFingerAndMultipleDesktops() {
        let competingThree = runDoctor(baseSnapshot(
            configuredHideMethod: .auto,
            configuredTrackpadSwipe: .threeFinger,
            macOSThreeFingerSpaceSwipeEnabled: true
        ))
        #expect(competingThree.code == 0)
        #expect(competingThree.lines.contains { $0.hasPrefix("note  trackpad_swipe is 3-finger") && !$0.contains("trackpad_swipe = \"4-finger\"") })

        let competingFour = runDoctor(baseSnapshot(
            configuredHideMethod: .auto,
            configuredTrackpadSwipe: .fourFinger,
            macOSFourFingerSpaceSwipeEnabled: true
        ))
        #expect(competingFour.code == 0)
        #expect(competingFour.lines.contains { $0.hasPrefix("note  trackpad_swipe is 4-finger") })

        let fourWithoutConflict = runDoctor(baseSnapshot(
            configuredHideMethod: .auto,
            configuredTrackpadSwipe: .fourFinger,
            macOSThreeFingerSpaceSwipeEnabled: true,
            macOSFourFingerSpaceSwipeEnabled: false
        ))
        #expect(fourWithoutConflict.code == 0)
        #expect(!fourWithoutConflict.lines.contains { $0.contains("trackpad_swipe") })

        let cornerSingle = runDoctor(baseSnapshot(
            configuredHideMethod: .corner,
            configuredTrackpadSwipe: .threeFinger,
            macOSThreeFingerSpaceSwipeEnabled: true
        ))
        #expect(cornerSingle.code == 0)
        #expect(!cornerSingle.lines.contains { $0.contains("trackpad_swipe") })

        let multipleDesktops = [DisplaySpaces(display: "A", uuid: "A", shown: 1, spaces: [
            SpaceEntry(id: 1, kind: .user),
            SpaceEntry(id: 2, kind: .user),
        ])]
        let cornerMultiple = runDoctor(baseSnapshot(
            configuredHideMethod: .corner,
            configuredTrackpadSwipe: .threeFinger,
            displays: multipleDesktops,
            macOSThreeFingerSpaceSwipeEnabled: true
        ))
        #expect(cornerMultiple.code == 0)
        #expect(cornerMultiple.lines.contains { $0.hasPrefix("note  trackpad_swipe is 3-finger") })

        let offMode = runDoctor(baseSnapshot(
            configuredHideMethod: .auto,
            configuredTrackpadSwipe: .off,
            macOSThreeFingerSpaceSwipeEnabled: true,
            macOSFourFingerSpaceSwipeEnabled: true
        ))
        #expect(offMode.code == 0)
        #expect(!offMode.lines.contains { $0.contains("trackpad_swipe") })
    }

    @Test func macOSSpaceSwipeChecksBuiltInAndBluetoothAndRespectsThreeFingerDrag() {
        let builtIn = "com.apple.AppleMultitouchTrackpad"
        let bluetooth = "com.apple.driver.AppleBluetoothMultitouch.trackpad"

        #expect(TrackpadSettings.spaceSwipeEnabled(fingers: 3) { suite, key in
            suite == builtIn && key == "TrackpadThreeFingerHorizSwipeGesture" ? 2 : nil
        })

        #expect(!TrackpadSettings.spaceSwipeEnabled(fingers: 3) { suite, key in
            guard suite == builtIn else { return nil }
            if key == "TrackpadThreeFingerDrag" { return 1 }
            if key == "TrackpadThreeFingerHorizSwipeGesture" { return 2 }
            return nil
        })

        #expect(TrackpadSettings.spaceSwipeEnabled(fingers: 3) { suite, key in
            if suite == builtIn, key == "TrackpadThreeFingerDrag" { return 1 }
            if suite == builtIn, key == "TrackpadThreeFingerHorizSwipeGesture" { return 2 }
            if suite == bluetooth, key == "TrackpadThreeFingerHorizSwipeGesture" { return 2 }
            return nil
        })

        #expect(TrackpadSettings.spaceSwipeEnabled(fingers: 4) { suite, key in
            if suite == builtIn, key == "TrackpadThreeFingerDrag" { return 1 }
            if suite == builtIn, key == "TrackpadFourFingerHorizSwipeGesture" { return 2 }
            return nil
        })

        #expect(TrackpadSettings.spaceSwipeEnabled(fingers: 4) { suite, key in
            suite == bluetooth && key == "TrackpadFourFingerHorizSwipeGesture" ? 2 : nil
        })

        #expect(!TrackpadSettings.spaceSwipeEnabled(fingers: 0) { _, _ in 2 })
    }

    @Test func fullScreenSpaceMakesMacOSSpaceSwipeCompeteWhileSystemSpaceDoesNot() {
        let fullscreen = runDoctor(baseSnapshot(
            osVersion: "27.3", osBuild: nil, osMajor: 27, grantsPerApp: true,
            capabilities: .init(bridgedMove: false, spaceCreate: false, spaceDestroy: false, stages: false, cornerRadii: true),
            displays: [DisplaySpaces(display: "A", shown: 1, spaces: [
                SpaceEntry(id: 1, kind: .user), SpaceEntry(id: 2, kind: .fullscreen),
            ])],
            macOSThreeFingerSpaceSwipeEnabled: true
        ))
        #expect(fullscreen.code == 0)
        #expect(fullscreen.lines.contains { $0.hasPrefix("note  trackpad_swipe is 3-finger while macOS 3-finger Space swipe") })

        let systemOnly = runDoctor(baseSnapshot(
            osVersion: "27.3", osBuild: nil, osMajor: 27, grantsPerApp: true,
            capabilities: .init(bridgedMove: false, spaceCreate: false, spaceDestroy: false, stages: false, cornerRadii: true),
            displays: [DisplaySpaces(display: "A", shown: 1, spaces: [
                SpaceEntry(id: 1, kind: .user), SpaceEntry(id: 2, kind: .system),
            ])],
            macOSThreeFingerSpaceSwipeEnabled: true
        ))
        #expect(systemOnly.code == 0)
        #expect(!systemOnly.lines.contains { $0.contains("trackpad_swipe") })
    }

    @Test(arguments: [(TrackpadSwipe.threeFinger, true), (.fourFinger, false), (.off, false)])
    func threeFingerDragIsNotedOnlyForThreeFingerSwipes(swipe: TrackpadSwipe, isNoted: Bool) {
        let result = runDoctor(baseSnapshot(configuredTrackpadSwipe: swipe, macOSThreeFingerDragEnabled: true))
        #expect(result.code == 0)
        #expect(result.lines.contains { $0.contains("Three-Finger Drag is enabled") } == isNoted)
    }

    @Test(arguments: [
        (false, .threeFinger, true), (false, .off, false), (true, .threeFinger, false), (nil, .threeFinger, false),
    ] as [(Bool?, TrackpadSwipe, Bool)])
    func inactiveGestureTapIsNotedWithoutFailingKeyBindings(running: Bool?, swipe: TrackpadSwipe, isNoted: Bool) {
        let result = runDoctor(baseSnapshot(configuredTrackpadSwipe: swipe, running: Doctor.RunningRing(
            humanReadable: "ring", accessibilityGranted: true, accessibilityLevel: .allApps,
            eventTapRunning: true, secureInput: false, gestureTapRunning: running
        )))
        #expect(result.code == 0)
        #expect(result.lines.contains("ok    key bindings: event tap is active"))
        #expect(result.lines.contains("note  trackpad_swipe: gesture event tap is not active (key bindings are unaffected)") == isNoted)
    }

    @Test func threeFingerDragIsReadFromEitherTrackpad() {
        for suite in ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"] {
            #expect(TrackpadSettings.threeFingerDragEnabled { $0 == suite && $1 == "TrackpadThreeFingerDrag" ? 1 : nil })
        }
        #expect(!TrackpadSettings.threeFingerDragEnabled { _, _ in 0 })
        #expect(!TrackpadSettings.threeFingerDragEnabled { _, _ in nil })
    }
}
