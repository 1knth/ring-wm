import AppKit
import RingAX
import RingPrivate
import ServiceManagement

// First-run steps. ring can do nothing without Accessibility, so the first window waits for it. The second,
// shown once, offers to turn off the macOS setting that slides to another Space when an app is activated:
// with it on, Cmd-Tab to an app whose windows ring keeps on its stash Space plays that slide before ring can
// show the right workspace.

final class Onboarding: NSObject {
    private static let swooshAskedKey = "onboarding-asked-auto-swoosh"
    private var window: NSWindow?
    private var timer: Timer?
    private var asksAutoSwoosh = true
    private var onTrusted: () -> Void = {}

    /// Calls `onTrusted` once Accessibility is granted, right away if it already is.
    func run(asksAutoSwoosh: Bool = true, onTrusted: @escaping () -> Void) {
        self.asksAutoSwoosh = asksAutoSwoosh
        self.onTrusted = onTrusted
        if AXRegistry.isTrusted() {
            trusted()
        } else {
            showAccessibilityStep()
        }
    }

    /// The Dock's "When switching to an application, switch to a Space with open windows" setting. On by default.
    static var autoSwooshEnabled: Bool {
        UserDefaults(suiteName: "com.apple.dock")?.object(forKey: "workspaces-auto-swoosh") as? Bool ?? true
    }

    private func trusted() {
        timer?.invalidate()
        timer = nil
        onTrusted()
        if asksAutoSwoosh, rn_capabilities().bridgedMove, Self.autoSwooshEnabled,
           !UserDefaults.standard.bool(forKey: Self.swooshAskedKey) {
            showSwooshStep()
        } else {
            close()
        }
    }

    // MARK: Accessibility

    private func showAccessibilityStep() {
        let setting = AXRegistry.settingName
        let steps = AXRegistry.grantsPerApp
            ? """
                In System Settings, under Privacy & Security, System & App Protection Override:

                1. If ring is already listed, select it and click −.
                2. Click + and pick ring under Recently Requested, or click Choose App… and select it.
                3. Choose Override System Protections. Choose Apps is not enough: key bindings need every app.
                4. Click OK on each warning, then allow it with your password.


                """
            : setting == "Accessibility"
                ? "Turn ring on under Privacy & Security, Accessibility (Device Control and Data Access on macOS 27). "
                : "Turn ring on under Privacy & Security, \(setting). "
        show(title: "ring needs \(setting)",
             text: "ring arranges windows and reads its key bindings through the Accessibility API. "
                 + steps + "This window closes by itself once it is allowed.",
             buttons: [button("Open System Settings", #selector(openAccessibility))])
        _ = AXRegistry.isTrusted(prompt: true)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, AXRegistry.isTrusted() else { return }
            self.trusted()
        }
    }

    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    // MARK: Switch to a Space with open windows

    private func showSwooshStep() {
        show(title: "One macOS setting",
             text: "\"When switching to an application, switch to a Space with open windows\" makes Cmd-Tab slide "
                 + "to another Space before ring can show the app's workspace. With it off, ring shows the workspace "
                 + "at once. You can turn it back on in System Settings, Desktop & Dock, Mission Control. "
                 + "Turning it off restarts the Dock.",
             buttons: [button("Turn It Off", #selector(turnOffSwoosh)), button("Leave It On", #selector(leaveSwoosh))])
    }

    @objc private func turnOffSwoosh() {
        run("/usr/bin/defaults", "write", "com.apple.dock", "workspaces-auto-swoosh", "-bool", "false")
        run("/usr/bin/killall", "Dock")
        leaveSwoosh()
    }

    @objc private func leaveSwoosh() {
        UserDefaults.standard.set(true, forKey: Self.swooshAskedKey)
        close()
    }

    private func run(_ path: String, _ arguments: String...) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        try? process.run()
        process.waitUntilExit()
    }

    // MARK: Window

    private func button(_ title: String, _ action: Selector) -> NSButton {
        NSButton(title: title, target: self, action: action)
    }

    private func show(title: String, text: String, buttons: [NSButton]) {
        let heading = NSTextField(labelWithString: title)
        heading.font = .boldSystemFont(ofSize: 15)
        let body = NSTextField(wrappingLabelWithString: text)
        body.preferredMaxLayoutWidth = 400
        body.widthAnchor.constraint(equalToConstant: 400).isActive = true
        buttons.first?.keyEquivalent = "\r"
        let stack = NSStackView(views: [heading, body, NSStackView(views: buttons)])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)

        if window == nil {
            let created = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            created.title = "ring"
            created.isReleasedWhenClosed = false
            window = created
        }
        window?.contentView = stack
        window?.setContentSize(NSSize(width: 440, height: stack.fittingSize.height))
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func close() {
        window?.close()
        window = nil
    }
}

/// Registers or unregisters ring as a login item to match `start_at_login`. Only an app bundle can be one; a
/// bare binary run from a shell is left alone.
func applyStartAtLogin(_ wanted: Bool) {
    guard Bundle.main.bundleIdentifier != nil else { return }
    let service = SMAppService.mainApp
    do {
        if wanted, service.status != .enabled { try service.register() }
        if !wanted, service.status == .enabled { try service.unregister() }
    } catch {
        Log.warn("login item: \(error.localizedDescription)")
    }
}
