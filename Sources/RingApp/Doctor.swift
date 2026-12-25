import AppKit
import RingAX
import RingIPC
import RingLang
import RingPrivate

// `ring doctor`: what ring needs from this Mac, checked one thing at a time and said plainly.

enum Doctor {
    private enum Mark: String {
        case ok = "ok  "
        case note = "note"
        case bad = "FAIL"
    }

    /// Prints the report. Returns 1 when something keeps ring from working, 0 otherwise.
    static func run(configPath: String?, write: (String) -> Void = { print($0) }) -> Int32 {
        var failed = false
        func line(_ mark: Mark, _ text: String) {
            if mark == .bad { failed = true }
            write("\(mark.rawValue)  \(text)")
        }

        let version = ProcessInfo.processInfo.operatingSystemVersion
        line(.ok, "ring \(Ring.version) on macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")

        // The config.
        let loaded = ConfigLoader.load(path: configPath)
        if loaded.path.isEmpty {
            line(.bad, "no config could be read; the built-in default is in use")
        } else if loaded.errors.isEmpty {
            line(.ok, "config \(loaded.path): no errors" + (loaded.warnings.isEmpty ? "" : ", \(loaded.warnings.count) warnings"))
        } else {
            line(.bad, "config \(loaded.path): \(loaded.errors.count) errors (see `ring -C`)")
        }
        for warning in loaded.warnings.prefix(5) { write("      \(warning.message) (line \(warning.line))") }

        // A running ring.
        let setting = AXRegistry.settingName
        let env = ProcessInfo.processInfo.environment
        let envSocket = IPCSocketPath.environmentVariables.compactMap { env[$0] }.first { !$0.isEmpty }
        let socket = envSocket ?? loaded.config.ipcSocket.map { ConfigLoader.absolute($0) } ?? IPCSocketPath.defaultPath()
        if let client = try? IPCClient(path: socket, connectTimeout: 1, timeout: 2),
           let reply = try? client.request(.getVersion, ""), let data = reply.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            line(.ok, "running: \(json["human_readable"] as? String ?? "ring"), socket \(socket)")
            if let granted = json["accessibility_granted"] as? Bool {
                line(granted ? .ok : .bad, granted ? "\(setting) is granted to ring"
                    : "\(setting) is not granted to ring\(AXRegistry.grantsPerApp ? " for all apps" : ""): "
                        + "System Settings, Privacy & Security")
            } else {
                line(.note, "running ring did not report its \(setting) grant (update and restart ring)")
            }
            client.close()
        } else {
            line(.note, "ring is not running, or is waiting for \(setting) to be granted (no answer on \(socket))")
        }

        // The private calls.
        _ = NSApplication.shared
        let found = rn_capabilities()
        if found.connection && found.windowQuery && found.spaces {
            line(.ok, "WindowServer: windows and Spaces can be read")
        } else {
            line(.bad, "WindowServer: windows or Spaces cannot be read on this macOS")
        }
        if found.bridgedMove && found.spaceCreate && found.spaceDestroy && found.stages {
            line(.ok, "Spaces: every workspace can have a Space of its own and a switch slides two Spaces (hide_method stage)")
        } else if found.bridgedMove && found.spaceCreate && found.spaceDestroy {
            line(.ok, "Spaces: windows can be moved between Spaces and a Space can be made (hide_method space)")
            line(.note, "Spaces: a Space cannot be slid or made current on this macOS, so a workspace switch moves its windows one by one")
        } else {
            let missing = [found.bridgedMove ? nil : "moving windows", found.spaceCreate ? nil : "making a Space",
                           found.spaceDestroy ? nil : "removing a Space"].compactMap { $0 }.joined(separator: ", ")
            line(.note, "Spaces: \(missing) is not available; hidden windows are parked at the screen corner instead")
        }
        let canUseSpaces = found.spaces && found.bridgedMove && (found.spaceCreate || loaded.config.hideMethod == .space)
        let parksHiddenWindows = !canUseSpaces || loaded.config.hideMethod == .corner
        let displays = SkyLightServer(scheduler: MainScheduler()).displaySpaces() ?? []
        if parksHiddenWindows, displays.contains(where: \.hasSeveralDesktops) {
            line(.bad, WindowManager.severalDesktopsWarning)
        }
        line(found.focus ? .ok : .note, found.focus ? "focus: a window can be focused without raising it"
            : "focus: the private focus calls are missing; windows are focused through Accessibility and raised")
        line(found.notifyProcs ? .ok : .note, found.notifyProcs ? "events: WindowServer notifications are available"
            : "events: WindowServer notifications are missing; ring relies on Accessibility notifications")
        var names = [UnsafePointer<CChar>?](repeating: nil, count: 64)
        let count = rn_missing_symbols(&names, names.count)
        if count > 0 {
            let list = names.prefix(Int(min(count, names.count))).compactMap { $0.map { String(cString: $0) } }
            write("      not found in SkyLight: \(list.joined(separator: ", "))")
        }

        // macOS settings.
        if !parksHiddenWindows, Onboarding.autoSwooshEnabled {
            line(.note, "\"When switching to an application, switch to a Space with open windows\" is on: Cmd-Tab to an app "
                + "on a hidden workspace slides to another Space first. Turn it off under Desktop & Dock, Mission Control")
        } else if !parksHiddenWindows {
            line(.ok, "macOS does not switch Spaces when an app is activated")
        }
        if NSScreen.screensHaveSeparateSpaces {
            line(.ok, "displays have separate Spaces")
        } else {
            line(.note, "\"Displays have separate Spaces\" is off: all displays share one set of Spaces, which works")
        }

        // Company.
        if let warning = OtherTilers.warning() {
            line(.bad, warning)
        } else {
            line(.ok, "no other tiling window manager is running")
        }
        return failed ? 1 : 0
    }
}
