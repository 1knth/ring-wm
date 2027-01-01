import AppKit
import Darwin
import RingAX
import RingIPC
import RingLang
import RingModel
import RingPolicy
import RingPrivate

enum Doctor {
    struct RunningRing: Equatable {
        var humanReadable: String
        var accessibilityGranted: Bool?
        var accessibilityLevel: AXAccessLevel?
        var eventTapRunning: Bool?
        var secureInput: Bool?
        var hideMethod: String?
        var pausedForPermission: Bool?
        var gestureTapRunning: Bool? = nil
    }

    struct Capabilities: Equatable {
        var connection = true
        var windowQuery = true
        var spaces = true
        var bridgedMove = true
        var spaceCreate = true
        var spaceDestroy = true
        var stages = true
        var focus = true
        var notifyProcs = true
        var cornerRadii = false
    }

    struct Snapshot {
        var ringVersion: String
        var architecture: String
        var osVersion: String
        var osBuild: String?
        var osMajor: Int
        var grantsPerApp: Bool
        var settingName: String
        var logPath: String
        var configPath: String
        var configErrorCount: Int
        var configWarnings: [(message: String, line: Int)]
        var configuredHideMethod: HideMethod
        var configuredTrackpadSwipe: TrackpadSwipe = .threeFinger
        var socketPath: String
        var running: RunningRing?
        var runningPIDWithoutIPC: pid_t?
        var capabilities: Capabilities
        var missingSymbols: [String]
        var displays: [DisplaySpaces]
        var outputs: [OutputInfo]
        var autoSwooshEnabled: Bool
        var macOSThreeFingerSpaceSwipeEnabled: Bool = false
        var macOSFourFingerSpaceSwipeEnabled: Bool = false
        var macOSThreeFingerDragEnabled: Bool = false
        var screensHaveSeparateSpaces: Bool
        var otherTilersWarning: String?
    }

    private enum Mark: String {
        case ok = "ok  "
        case note = "note"
        case bad = "FAIL"
    }

    static func run(configPath: String?, write: (String) -> Void = { print($0) }) -> Int32 {
        let os = systemVersion()
        let grantsPerApp = AXRegistry.grantsPerApp
        let loaded = ConfigLoader.load(path: configPath)
        let socket = ConfigLoader.socketPath(for: loaded.config)
        let running = queryRunning(socket: socket)
        let pidWithoutIPC = running == nil ? Session.otherRingPID() : nil

        _ = NSApplication.shared
        let found = rn_capabilities()
        var names = [UnsafePointer<CChar>?](repeating: nil, count: 64)
        let missingCount = rn_missing_symbols(&names, names.count)
        let missingSymbols = names.prefix(min(missingCount, names.count)).compactMap { $0.map { String(cString: $0) } }
        let displays = SkyLightServer(scheduler: MainScheduler()).displaySpaces() ?? []

        let snapshot = Snapshot(
            ringVersion: Ring.version,
            architecture: architectureName,
            osVersion: os.version,
            osBuild: os.build,
            osMajor: os.major,
            grantsPerApp: grantsPerApp,
            settingName: AXRegistry.settingName(grantsPerApp: grantsPerApp, osMajor: os.major),
            logPath: Log.logURL.path,
            configPath: loaded.path,
            configErrorCount: loaded.errors.count,
            configWarnings: loaded.warnings.map { ($0.message, $0.line) },
            configuredHideMethod: loaded.config.hideMethod,
            configuredTrackpadSwipe: loaded.config.trackpadSwipe,
            socketPath: socket,
            running: running,
            runningPIDWithoutIPC: pidWithoutIPC,
            capabilities: Capabilities(found),
            missingSymbols: missingSymbols,
            displays: displays,
            outputs: Displays.current(),
            autoSwooshEnabled: Onboarding.autoSwooshEnabled,
            macOSThreeFingerSpaceSwipeEnabled: TrackpadSettings.spaceSwipeEnabled(fingers: 3),
            macOSFourFingerSpaceSwipeEnabled: TrackpadSettings.spaceSwipeEnabled(fingers: 4),
            macOSThreeFingerDragEnabled: TrackpadSettings.threeFingerDragEnabled(),
            screensHaveSeparateSpaces: NSScreen.screensHaveSeparateSpaces,
            otherTilersWarning: OtherTilers.warning()
        )
        return diagnose(snapshot, write: write)
    }

    static func diagnose(_ snapshot: Snapshot, write: (String) -> Void) -> Int32 {
        var failed = false
        func line(_ mark: Mark, _ text: String) {
            if mark == .bad { failed = true }
            write("\(mark.rawValue)  \(text)")
        }

        let buildSuffix = snapshot.osBuild.map { " (\($0))" } ?? ""
        line(.ok, "ring \(snapshot.ringVersion) (\(snapshot.architecture)) on macOS \(snapshot.osVersion)\(buildSuffix)")

        if snapshot.configPath.isEmpty {
            line(.bad, "no config could be read; the built-in default is in use")
        } else if snapshot.configErrorCount == 0 {
            let warn = snapshot.configWarnings.isEmpty ? "" : ", \(snapshot.configWarnings.count) warnings"
            line(.ok, "config \(snapshot.configPath): no errors\(warn)")
        } else {
            line(.bad, "config \(snapshot.configPath): \(snapshot.configErrorCount) errors (see `ring -C`)")
        }
        for warning in snapshot.configWarnings.prefix(5) { write("      \(warning.message) (line \(warning.line))") }
        line(.ok, "log \(snapshot.logPath)")

        let setting = snapshot.settingName
        if let running = snapshot.running {
            let methodSuffix = running.hideMethod.map { " (hide_method \($0))" } ?? ""
            line(.ok, "running: \(running.humanReadable), socket \(snapshot.socketPath)\(methodSuffix)")
            let accessLevel = running.accessibilityLevel ?? running.accessibilityGranted.map { $0 ? .allApps : .none }
            if let accessLevel {
                switch accessLevel {
                case .allApps:
                    line(.ok, "\(setting) is granted to ring\(snapshot.grantsPerApp ? " for all apps" : "")")
                case .perApp:
                    line(.bad, "\(setting) is granted to ring for chosen apps only: remove ring in System Settings, "
                        + "Privacy & Security, \(setting) and add it again with Override System Protections, not Choose Apps")
                case .none:
                    let guidance = snapshot.grantsPerApp ? " (choose Override System Protections)" : ""
                    line(.bad, "\(setting) is not granted to ring: allow ring in System Settings, Privacy & Security, \(setting)\(guidance)")
                }
            } else {
                line(.note, "running ring did not report its \(setting) grant (update and restart ring)")
            }
            if running.pausedForPermission == true {
                line(.note, "ring is paused until \(setting) is granted\(snapshot.grantsPerApp ? " for all apps" : "")")
            } else if accessLevel == .allApps {
                if running.eventTapRunning == false {
                    line(.bad, "key bindings: event tap is not active")
                } else if running.secureInput == true {
                    line(.note, "key bindings: Secure Input is active (a password field has the keyboard)")
                } else if running.eventTapRunning == true {
                    line(.ok, "key bindings: event tap is active")
                }
                if snapshot.configuredTrackpadSwipe != .off, running.gestureTapRunning == false {
                    line(.note, "trackpad_swipe: gesture event tap is not active (key bindings are unaffected)")
                }
            }
        } else if let pid = snapshot.runningPIDWithoutIPC {
            line(.note, "ring is running (pid \(pid)) but not answering on \(snapshot.socketPath) "
                + "(waiting for \(setting) or stopped from the menu bar)")
        } else {
            line(.note, "ring is not running (no socket at \(snapshot.socketPath))")
        }

        let found = snapshot.capabilities
        if found.connection && found.windowQuery && found.spaces {
            line(.ok, "WindowServer: windows and Spaces can be read")
        } else {
            line(.bad, "WindowServer: windows or Spaces cannot be read on this macOS")
        }

        let canUseStages = found.spaces && found.bridgedMove && found.spaceCreate && found.stages
            && snapshot.configuredHideMethod == .stage
        let canUseSpaces = found.spaces && found.bridgedMove
            && (found.spaceCreate || snapshot.configuredHideMethod == .space)
        let parksHiddenWindows = !canUseSpaces || snapshot.configuredHideMethod == .corner

        if snapshot.configuredHideMethod == .corner {
            line(.ok, "Spaces: corner parking configured (hide_method corner)")
        } else if canUseStages {
            line(.ok, "Spaces: every workspace can have a Space of its own and a switch slides two Spaces (hide_method stage)")
        } else if canUseSpaces {
            line(.ok, "Spaces: hidden windows move to a Space (hide_method space)")
            if !found.stages, snapshot.configuredHideMethod == .stage {
                line(.note, "Spaces: a Space cannot be slid or made current on this macOS, so a workspace switch moves its windows one by one")
            }
        } else if snapshot.grantsPerApp {
            line(.note, "Spaces: macOS 27.3+ ignores private Space operations; hidden windows are parked at the screen corner instead")
        } else {
            let missing = [
                found.spaces ? nil : "reading Spaces",
                found.bridgedMove ? nil : "moving windows",
                found.spaceCreate ? nil : "making a Space",
                found.spaceDestroy ? nil : "removing a Space",
            ].compactMap { $0 }.joined(separator: ", ")
            line(.note, "Spaces: unavailable (\(missing)); hidden windows are parked at the screen corner instead")
        }

        if found.cornerRadii {
            line(.ok, "corner radii: read on demand from SkyLight")
        } else if snapshot.osMajor < 16 {
            line(.ok, "corner radii: using 12 pt fallback (macOS 15)")
        } else {
            line(.note, "corner radii: SkyLight query missing; using 12 pt fallback")
        }

        let expectedMissing: Set<String> = snapshot.osMajor < 16 ? ["SLSWindowIteratorGetCornerRadii"] : []
        let unexpectedMissing = snapshot.missingSymbols.filter { !expectedMissing.contains($0) }
        if !unexpectedMissing.isEmpty {
            write("      not found in SkyLight: \(unexpectedMissing.joined(separator: ", "))")
        }

        reportDisplays(snapshot.outputs, spaces: snapshot.displays, line: line)
        if parksHiddenWindows, snapshot.displays.contains(where: \.hasSeveralDesktops) {
            line(.note, WindowManager.severalDesktopsNote)
        }

        line(found.focus ? .ok : .note, found.focus ? "focus: a window can be focused without raising it"
            : "focus: the private focus calls are missing; windows are focused through Accessibility and raised")
        line(found.notifyProcs ? .ok : .note, found.notifyProcs ? "events: WindowServer notifications are available"
            : "events: WindowServer notifications are missing; ring relies on Accessibility notifications")

        if !parksHiddenWindows, snapshot.autoSwooshEnabled {
            line(.note, "\"When switching to an application, switch to a Space with open windows\" is on: Cmd-Tab to an app "
                + "on a hidden workspace slides to another Space first. Turn it off under Desktop & Dock, Mission Control")
        } else if !parksHiddenWindows {
            line(.ok, "macOS does not switch Spaces when an app is activated")
        }
        if snapshot.configuredTrackpadSwipe == .threeFinger, snapshot.macOSThreeFingerDragEnabled {
            line(.note, "trackpad_swipe is 3-finger while macOS Three-Finger Drag is enabled: ring leaves 3 fingers to dragging, so set trackpad_swipe = \"4-finger\" (or \"off\")")
        }
        let hasCompetingSpaces = snapshot.displays.contains { display in
            display.hasSeveralDesktops || display.spaces.contains { $0.kind == .fullscreen }
        }
        let spaceSwipeCanCompete = !parksHiddenWindows || hasCompetingSpaces
        if spaceSwipeCanCompete {
            switch snapshot.configuredTrackpadSwipe {
            case .threeFinger where snapshot.macOSThreeFingerSpaceSwipeEnabled:
                line(.note, "trackpad_swipe is 3-finger while macOS 3-finger Space swipe is enabled: set System Settings, Trackpad, More Gestures, \"Swipe between full-screen applications\" to Off or 4 fingers (or set trackpad_swipe = \"off\")")
            case .fourFinger where snapshot.macOSFourFingerSpaceSwipeEnabled:
                line(.note, "trackpad_swipe is 4-finger while macOS 4-finger Space swipe is enabled: set System Settings, Trackpad, More Gestures, \"Swipe between full-screen applications\" to Off (or set trackpad_swipe = \"off\")")
            default:
                break
            }
        }
        if snapshot.screensHaveSeparateSpaces {
            line(.ok, "displays have separate Spaces")
        } else {
            line(.note, "\"Displays have separate Spaces\" is off: all displays share one set of Spaces, which works")
        }

        if let warning = snapshot.otherTilersWarning {
            line(.bad, warning)
        } else {
            line(.ok, "no other tiling window manager is running")
        }
        return failed ? 1 : 0
    }

    private static func reportDisplays(_ outputs: [OutputInfo], spaces: [DisplaySpaces],
                                       line: (Mark, String) -> Void) {
        if outputs.isEmpty, spaces.isEmpty {
            line(.note, "displays: none reported")
            return
        }
        if outputs.isEmpty {
            let parts = spaces.enumerated().map { index, entry in
                "display \(index + 1): \(spaceSummary(entry))"
            }
            line(.ok, "displays: \(spaces.count) connected (\(parts.joined(separator: "; ")))")
            return
        }
        let parts = outputs.map { output -> String in
            let frame = "\(Int(output.frame.width))x\(Int(output.frame.height))"
            let visible = "\(Int(output.visibleFrame.width))x\(Int(output.visibleFrame.height))"
            let origin = output.frame.origin == .zero ? "" : " at \(Int(output.frame.minX)),\(Int(output.frame.minY))"
            let spaceEntry = spaces.spaceKey(forOutput: output.uuid).flatMap { key in
                spaces.first { $0.display == key }
            }
            let spaceText = spaceEntry.map { ", \(spaceSummary($0))" } ?? ""
            return "\(output.name) \(frame)\(origin) (visible \(visible)\(spaceText))"
        }
        line(.ok, "displays: \(outputs.count) connected (\(parts.joined(separator: "; ")))")
    }

    private static func spaceSummary(_ entry: DisplaySpaces) -> String {
        let desktops = entry.spaces.filter { $0.kind == .user }.count
        let fullscreens = entry.spaces.filter { $0.kind == .fullscreen }.count
        let desktopWord = desktops == 1 ? "desktop" : "desktops"
        if fullscreens == 0 { return "\(desktops) \(desktopWord)" }
        return "\(desktops) \(desktopWord), \(fullscreens) fullscreen"
    }

    private static func queryRunning(socket: String) -> RunningRing? {
        guard let client = try? IPCClient(path: socket, connectTimeout: 1, timeout: 2) else { return nil }
        defer { client.close() }
        guard let reply = try? client.request(.getVersion, ""), let data = reply.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return RunningRing(
            humanReadable: json["human_readable"] as? String ?? "ring",
            accessibilityGranted: json["accessibility_granted"] as? Bool,
            accessibilityLevel: (json["accessibility_level"] as? String).flatMap(AXAccessLevel.init(rawValue:)),
            eventTapRunning: json["event_tap_running"] as? Bool,
            secureInput: json["secure_input"] as? Bool,
            hideMethod: json["hide_method"] as? String,
            pausedForPermission: json["paused_for_permission"] as? Bool,
            gestureTapRunning: json["gesture_tap_running"] as? Bool
        )
    }

    private static func systemVersion() -> (version: String, build: String?, major: Int) {
        let fallback = ProcessInfo.processInfo.operatingSystemVersion
        let fallbackText = "\(fallback.majorVersion).\(fallback.minorVersion).\(fallback.patchVersion)"
        guard let dict = NSDictionary(contentsOfFile: "/System/Library/CoreServices/SystemVersion.plist"),
              let product = dict["ProductVersion"] as? String, !product.isEmpty else {
            return (fallbackText, nil, fallback.majorVersion)
        }
        let build = dict["ProductBuildVersion"] as? String
        let major = product.split(separator: ".").first.flatMap { Int($0) } ?? fallback.majorVersion
        return (product, build, major)
    }

    private static var architectureName: String {
        #if arch(arm64)
        "arm64"
        #elseif arch(x86_64)
        "x86_64"
        #else
        "unknown"
        #endif
    }
}

extension Doctor.Capabilities {
    init(_ raw: RNCapabilities) {
        self.init(
            connection: raw.connection,
            windowQuery: raw.windowQuery,
            spaces: raw.spaces,
            bridgedMove: raw.bridgedMove,
            spaceCreate: raw.spaceCreate,
            spaceDestroy: raw.spaceDestroy,
            stages: raw.stages,
            focus: raw.focus,
            notifyProcs: raw.notifyProcs,
            cornerRadii: raw.cornerRadii
        )
    }
}
