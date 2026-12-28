import AppKit
import RingAX
import RingPrivate
import ServiceManagement

final class Onboarding: NSObject, NSPopoverDelegate {
    struct Step: Equatable {
        var action: String
        var detail: String
    }

    struct PermissionNote: Equatable {
        var name: String
        var description: String
    }

    struct Callout: Equatable {
        var title: String
        var body: String
        var actionTitle: String? = nil
        var actionCompletedTitle: String? = nil
        var actionCompleted: Bool = false
    }

    struct ShortcutItem: Equatable {
        var keys: String
        var description: String
    }

    struct ShortcutGroup: Equatable {
        var title: String
        var items: [ShortcutItem]
    }

    struct Page: Equatable {
        enum Body: Equatable {
            case steps([Step])
            case prose(primary: String, secondary: String)
            case shortcuts([ShortcutGroup])
        }

        enum Status: Equatable {
            case waiting(String)
            case warning(String)
            case ready(String)
        }

        var title: String
        var railNote: String
        var status: Status?
        var railActionTitle: String?
        var pathPrefix: String
        var pathHighlight: String
        var body: Body
        var callout: Callout?
        var acknowledgmentTitle: String? = nil
        var secondaryTitle: String? = nil
        var secondaryEscapes: Bool = false
        var primaryTitle: String
        var primaryEscapes: Bool = false
        var infoTitle: String
        var permissions: [PermissionNote]
    }

    private static let swooshAskedKey = "onboarding-asked-auto-swoosh"
    private static let skillInstalledBody = "Installed for your agents. You can remove it anytime with ring skill uninstall."
    private static let windowWidth: CGFloat = 576
    private static let railWidth: CGFloat = 196
    private static let minContentHeight: CGFloat = 268
    private static let popoverWidth: CGFloat = 316

    private var window: NSWindow?
    private var timer: Timer?
    private var popover: NSPopover?
    private var popoverCloseWork: DispatchWorkItem?
    private var isPopoverPinned = false
    private var asksAutoSwoosh = true
    private var isStartup = true
    private var hasAcknowledgedOnboarding = false
    private var showedPermissionFlow = false
    private var shownLevel: AXAccessLevel?
    private var onTrusted: (() -> Void)?
    private weak var primaryActionButton: NSButton?
    private weak var calloutActionButton: NSButton?
    private weak var calloutBodyLabel: NSTextField?
    private var calloutCompletedTitle: String?
    var configPath: (() -> String)?
    var isSkillInstalled: () -> Bool = { AgentSkill.isInstalled() }
    var installSkill: () throws -> [String] = { try AgentSkill.install() }

    var isVisible: Bool { window?.isVisible ?? false }

    func focusIfVisible() {
        guard let window, window.isVisible else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func run(asksAutoSwoosh: Bool = true, onTrusted: @escaping () -> Void) {
        self.asksAutoSwoosh = asksAutoSwoosh
        self.isStartup = true
        self.onTrusted = onTrusted
        let level = AXRegistry.accessLevel()
        if level == .allApps {
            showedPermissionFlow = false
            trusted()
        } else {
            beginPermissionFlow(level: level)
        }
    }

    func showPermissionGuide() {
        let level = AXRegistry.accessLevel()
        guard level != .allApps else { return close() }
        isStartup = false
        asksAutoSwoosh = false
        onTrusted = nil
        beginPermissionFlow(level: level)
    }

    func showKeybindsGuide() {
        timer?.invalidate()
        timer = nil
        shownLevel = nil
        isStartup = false
        asksAutoSwoosh = false
        onTrusted = nil
        showKeybindsStep()
    }

    static var autoSwooshEnabled: Bool {
        UserDefaults(suiteName: "com.apple.dock")?.object(forKey: "workspaces-auto-swoosh") as? Bool ?? true
    }

    static func accessibilityPage(
        level: AXAccessLevel,
        settingName: String,
        grantsPerApp: Bool,
        isStartup: Bool
    ) -> Page {
        let railAction = isStartup ? "Quit" : "Close"
        let screenRecording = PermissionNote(
            name: "Screen & System Audio Recording (Optional)",
            description: "Never requested at launch. Only asked if you capture window screenshots or recordings with ring-msg."
        )

        let title: String
        let railNote: String
        let status: Page.Status
        let steps: [Step]
        let calloutBody: String
        let infoTitle: String
        let primaryPermission: PermissionNote

        if grantsPerApp, level == .perApp {
            title = "ring needs access to every app"
            railNote = "Choose Apps was selected, so keyboard shortcuts cannot work."
            status = .warning("Limited to chosen apps")
            steps = [
                Step(action: "Select ring and click the minus button", detail: "Removes the limited permission."),
                Step(action: "Click + and add ring again", detail: "Pick ring under Recently Requested, or click Choose App and select ring.app in Applications."),
                Step(action: "Select Override System Protections", detail: "Click OK on each warning and enter your password."),
            ]
            calloutBody = "macOS shows a red warning for Override System Protections because Apple groups window tiling and shortcuts under one blanket permission. ring only moves windows and listens for shortcuts, and nothing you view or type leaves your Mac."
            infoTitle = "Why Choose Apps is not enough"
            primaryPermission = PermissionNote(
                name: "Override System Protections (Required)",
                description: "macOS disables session event taps under Choose Apps, so ring cannot intercept keyboard shortcuts or modifier mouse drags."
            )
        } else if grantsPerApp {
            title = "Allow ring to manage windows"
            railNote = "Needs full access to tile windows and read keyboard shortcuts."
            status = .waiting("Waiting for permission")
            steps = [
                Step(action: "Click + and choose ring", detail: "Pick ring under Recently Requested, or click Choose App and select ring.app in Applications. If it is already listed, remove it first."),
                Step(action: "Select Override System Protections", detail: "Choose Apps is not enough for keyboard shortcuts."),
                Step(action: "Confirm the macOS prompts", detail: "Click OK on each warning and enter your password."),
            ]
            calloutBody = "macOS shows a red warning listing photos, messages, and browsing history because Apple uses one blanket permission for all window managers. ring only moves windows and listens for shortcuts, and nothing you view or type leaves your Mac."
            infoTitle = "Permissions ring uses"
            primaryPermission = PermissionNote(
                name: "\(settingName) (Required)",
                description: "Lets ring move and resize windows into tiles and listen for global keyboard shortcuts across every app. Click the info button next to ring in System Settings to turn off macOS's menu bar indicator."
            )
        } else {
            let accessPhrase = settingName == "Accessibility" ? "Accessibility access" : settingName
            title = "Allow ring to manage windows"
            railNote = "Needs \(accessPhrase) to tile windows and read keyboard shortcuts."
            status = .waiting("Waiting for permission")
            steps = [
                Step(action: "Turn on ring in the list", detail: "This window continues automatically once access is granted."),
                Step(action: "Not listed yet?", detail: "Click + and select ring.app from your Applications folder."),
            ]
            calloutBody = "macOS requires \(accessPhrase) for any app that moves windows or listens for global shortcuts. ring never reads your personal data, and nothing you view or type leaves your Mac."
            infoTitle = "Permissions ring uses"
            primaryPermission = PermissionNote(
                name: "\(settingName) (Required)",
                description: "Lets ring move and resize windows, track focus, and listen for keyboard shortcuts and modifier drags. No separate Input Monitoring permission is needed."
            )
        }

        return Page(
            title: title,
            railNote: railNote,
            status: status,
            railActionTitle: railAction,
            pathPrefix: "System Settings > Privacy & Security > ",
            pathHighlight: settingName,
            body: .steps(steps),
            callout: Callout(title: "ring is a local app", body: calloutBody),
            acknowledgmentTitle: "I've read how ring works and why macOS asks for this permission",
            secondaryTitle: nil,
            primaryTitle: "Open System Settings",
            infoTitle: infoTitle,
            permissions: [primaryPermission, screenRecording]
        )
    }

    static func swooshPage() -> Page {
        Page(
            title: "Turn off macOS Space switching?",
            railNote: "Optional macOS setting for faster app switching.",
            status: nil,
            railActionTitle: nil,
            pathPrefix: "System Settings > Desktop & Dock > ",
            pathHighlight: "Mission Control",
            body: .prose(
                primary: "When you switch apps with Command+Tab, macOS animates to another Space before ring shows the workspace. Turning that macOS setting off makes switching instant.",
                secondary: "This restarts the Dock once. You can turn it back on anytime in Desktop & Dock settings."
            ),
            callout: nil,
            secondaryTitle: "Keep On",
            secondaryEscapes: true,
            primaryTitle: "Turn Off",
            infoTitle: "What this setting changes",
            permissions: [
                PermissionNote(
                    name: "Dock Space switching preference",
                    description: "Turns off macOS's automatic Space slide on Command+Tab or Dock clicks. Your Spaces stay intact and ring still switches workspaces normally."
                ),
            ]
        )
    }

    static func keybindsPage(skillInstalled: Bool = false) -> Page {
        Page(
            title: "You're all set",
            railNote: "ring is running. Alt is the Option key.",
            status: .ready("Permission granted"),
            railActionTitle: nil,
            pathPrefix: "Quick start > ",
            pathHighlight: "Default Shortcuts",
            body: .shortcuts([
                ShortcutGroup(title: "Windows", items: [
                    ShortcutItem(keys: "Alt + h / j / k / l", description: "Focus window"),
                    ShortcutItem(keys: "Alt + Shift + h / j / k / l", description: "Move window"),
                    ShortcutItem(keys: "Alt + f", description: "Fullscreen"),
                    ShortcutItem(keys: "Alt + Shift + q", description: "Close"),
                ]),
                ShortcutGroup(title: "Layouts", items: [
                    ShortcutItem(keys: "Alt + ,", description: "Accordion / tabbed"),
                    ShortcutItem(keys: "Alt + /", description: "Tiled / toggle split"),
                    ShortcutItem(keys: "Alt + Shift + f", description: "Toggle float"),
                ]),
                ShortcutGroup(title: "Workspaces (per monitor)", items: [
                    ShortcutItem(keys: "Alt + 1..9", description: "Switch"),
                    ShortcutItem(keys: "Alt + Shift + 1..9", description: "Move window"),
                    ShortcutItem(keys: "Alt + Tab", description: "Previous workspace"),
                ]),
                ShortcutGroup(title: "Monitors (one-handed)", items: [
                    ShortcutItem(keys: "Alt + ` → 1..4", description: "Focus monitor"),
                    ShortcutItem(keys: "Alt + ` → Shift + 1..4", description: "Send window to monitor"),
                    ShortcutItem(keys: "Alt + ` → Tab / Shift + Tab", description: "Next monitor / move workspace"),
                ]),
            ]),
            callout: Callout(
                title: "Agent skill (optional)",
                body: skillInstalled
                    ? skillInstalledBody
                    : "Install ring's skill for Claude Code, Codex, and other AI agents, or run ring skill install later.",
                actionTitle: "Install Skill",
                actionCompletedTitle: "Installed",
                actionCompleted: skillInstalled
            ),
            secondaryTitle: "Open Config",
            secondaryEscapes: false,
            primaryTitle: "Done",
            primaryEscapes: true,
            infoTitle: "Customizing shortcuts",
            permissions: [
                PermissionNote(
                    name: "Edit ~/.config/ring/ring.toml",
                    description: "Customize shortcuts, gaps, borders, and window rules. Existing ~/.config/ring/config (i3) files work too."
                ),
                PermissionNote(
                    name: "Reload with Alt + Shift + c",
                    description: "Applies changes immediately without closing your windows."
                ),
                PermissionNote(
                    name: "Agent skill (ring skill install)",
                    description: "Installs Ring's SKILL.md for Claude Code, Codex, and other AI agents. Remove anytime with ring skill uninstall."
                ),
            ]
        )
    }

    private func beginPermissionFlow(level: AXAccessLevel) {
        showedPermissionFlow = true
        hasAcknowledgedOnboarding = false
        shownLevel = level
        showAccessibilityPage(level, focus: true)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.checkAccess()
        }
    }

    private func checkAccess() {
        let level = AXRegistry.accessLevel()
        if level == .allApps { return trusted() }
        guard level != shownLevel else { return }
        shownLevel = level
        showAccessibilityPage(level, focus: false)
    }

    private func trusted() {
        timer?.invalidate()
        timer = nil
        shownLevel = nil
        let callback = onTrusted
        onTrusted = nil
        callback?()
        if isStartup, asksAutoSwoosh, rn_capabilities().bridgedMove, Self.autoSwooshEnabled,
           !UserDefaults.standard.bool(forKey: Self.swooshAskedKey) {
            showSwooshStep()
        } else if showedPermissionFlow {
            showKeybindsStep()
        } else {
            close()
        }
    }

    private func showAccessibilityPage(_ level: AXAccessLevel, focus: Bool) {
        let page = Self.accessibilityPage(
            level: level,
            settingName: AXRegistry.settingName,
            grantsPerApp: AXRegistry.grantsPerApp,
            isStartup: isStartup
        )
        show(
            page: page,
            railAction: isStartup ? #selector(quitApp) : #selector(dismissWindow),
            secondaryAction: nil,
            primaryAction: #selector(openAccessibility),
            focus: focus,
            recenter: false
        )
    }

    private func showSwooshStep() {
        show(
            page: Self.swooshPage(),
            railAction: nil,
            secondaryAction: #selector(leaveSwoosh),
            primaryAction: #selector(turnOffSwoosh),
            focus: true,
            recenter: true
        )
    }

    private func showKeybindsStep() {
        showedPermissionFlow = false
        show(
            page: Self.keybindsPage(skillInstalled: isSkillInstalled()),
            railAction: nil,
            secondaryAction: #selector(openConfig),
            primaryAction: #selector(dismissWindow),
            focus: true,
            recenter: true
        )
    }

    @objc private func openAccessibility() {
        guard hasAcknowledgedOnboarding else { return }
        _ = AXRegistry.isTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        moveWindowToTopRight()
    }

    @objc private func toggleAcknowledgment(_ sender: NSButton) {
        hasAcknowledgedOnboarding = sender.state == .on
        primaryActionButton?.isEnabled = hasAcknowledgedOnboarding
        primaryActionButton?.keyEquivalent = hasAcknowledgedOnboarding ? "\r" : ""
    }

    @objc private func openConfig() {
        let configured = configPath?() ?? ""
        let path = configured.isEmpty ? ConfigLoader.defaultPath() : configured
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func performCalloutAction() {
        do {
            _ = try installSkill()
            calloutActionButton?.title = calloutCompletedTitle ?? "Installed"
            calloutActionButton?.isEnabled = false
            calloutBodyLabel?.stringValue = Self.skillInstalledBody
            calloutBodyLabel?.textColor = .secondaryLabelColor
        } catch {
            calloutBodyLabel?.stringValue = error.localizedDescription
            calloutBodyLabel?.textColor = .systemRed
        }
        guard let window, let content = window.contentView else { return }
        let previousTopLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        content.layoutSubtreeIfNeeded()
        let newSize = NSSize(width: Self.windowWidth, height: max(Self.minContentHeight, ceil(content.fittingSize.height)))
        let rect = window.frameRect(forContentRect: NSRect(origin: .zero, size: newSize))
        window.setFrame(NSRect(origin: NSPoint(x: previousTopLeft.x, y: previousTopLeft.y - rect.height), size: rect.size), display: true)
    }

    @objc private func quitApp() {
        close()
        NSApp.terminate(nil)
    }

    @objc private func dismissWindow() { close() }

    @objc private func turnOffSwoosh() {
        run("/usr/bin/defaults", "write", "com.apple.dock", "workspaces-auto-swoosh", "-bool", "false")
        run("/usr/bin/killall", "Dock")
        leaveSwoosh()
    }

    @objc private func leaveSwoosh() {
        UserDefaults.standard.set(true, forKey: Self.swooshAskedKey)
        if showedPermissionFlow {
            showKeybindsStep()
        } else {
            close()
        }
    }

    private func run(_ path: String, _ arguments: String...) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        try? process.run()
        process.waitUntilExit()
    }

    private func show(
        page: Page,
        railAction: Selector?,
        secondaryAction: Selector?,
        primaryAction: Selector,
        focus: Bool,
        recenter: Bool
    ) {
        closePopover()
        let content = buildContentView(page: page, railAction: railAction, secondaryAction: secondaryAction, primaryAction: primaryAction)
        let wasNew = window == nil
        let target: NSWindow
        if let existing = window {
            target = existing
        } else {
            let created = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: Self.windowWidth, height: Self.minContentHeight),
                styleMask: [.titled, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            created.titleVisibility = .hidden
            created.titlebarAppearsTransparent = true
            created.isMovableByWindowBackground = true
            created.isReleasedWhenClosed = false
            created.level = .floating
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window = created
            target = created
        }

        let previousTopLeft = NSPoint(x: target.frame.minX, y: target.frame.maxY)
        target.contentView = content
        content.layoutSubtreeIfNeeded()
        let newSize = NSSize(width: Self.windowWidth, height: max(Self.minContentHeight, ceil(content.fittingSize.height)))

        if wasNew || recenter {
            target.setContentSize(newSize)
            target.center()
        } else {
            let rect = target.frameRect(forContentRect: NSRect(origin: .zero, size: newSize))
            target.setFrame(NSRect(origin: NSPoint(x: previousTopLeft.x, y: previousTopLeft.y - rect.height), size: rect.size), display: true)
        }

        if focus {
            NSApp.activate(ignoringOtherApps: true)
            target.makeKeyAndOrderFront(nil)
        } else {
            target.orderFront(nil)
        }
    }

    private func moveWindowToTopRight() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let margin: CGFloat = 24
        window.setFrameOrigin(NSPoint(x: visible.maxX - window.frame.width - margin, y: visible.maxY - window.frame.height - margin))
    }

    func buildContentView(
        page: Page,
        railAction: Selector?,
        secondaryAction: Selector?,
        primaryAction: Selector
    ) -> NSView {
        calloutActionButton = nil
        calloutBodyLabel = nil
        calloutCompletedTitle = nil
        let root = SurfaceBackgroundView(style: .window)
        root.translatesAutoresizingMaskIntoConstraints = false
        if page.primaryEscapes {
            root.onCancel = { [weak self] in
                guard let self else { return }
                NSApp.sendAction(primaryAction, to: self, from: nil)
            }
        }
        let rail = makeRailView(page: page, railAction: railAction)
        let divider = separatorBox()
        let main = makeMainView(page: page, secondaryAction: secondaryAction, primaryAction: primaryAction)
        for subview in [rail, divider, main] { root.addSubview(subview) }

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: Self.windowWidth),
            root.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minContentHeight),
            rail.topAnchor.constraint(equalTo: root.topAnchor),
            rail.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            rail.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            rail.widthAnchor.constraint(equalToConstant: Self.railWidth),
            divider.topAnchor.constraint(equalTo: root.topAnchor),
            divider.leadingAnchor.constraint(equalTo: rail.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            main.topAnchor.constraint(equalTo: root.topAnchor),
            main.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            main.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            main.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        return root
    }

    private func makeRailView(page: Page, railAction: Selector?) -> NSView {
        let rail = SurfaceBackgroundView(style: .rail)
        rail.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView(image: makeAppIcon())
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 48),
            iconView.heightAnchor.constraint(equalToConstant: 48),
        ])

        let textWidth = Self.railWidth - 36
        let titleLabel = wrappingLabel(page.title, font: .systemFont(ofSize: 16, weight: .bold), color: .labelColor, maxWidth: textWidth)
        let noteLabel = wrappingLabel(page.railNote, font: .systemFont(ofSize: 12), color: .secondaryLabelColor, maxWidth: textWidth)
        let topStack = verticalStack(spacing: 10, views: [iconView, titleLabel, noteLabel])
        topStack.setCustomSpacing(8, after: titleLabel)

        if let status = page.status {
            topStack.setCustomSpacing(12, after: noteLabel)
            topStack.addArrangedSubview(makeStatusRow(status))
        }

        rail.addSubview(topStack)
        NSLayoutConstraint.activate([
            topStack.topAnchor.constraint(equalTo: rail.topAnchor, constant: 24),
            topStack.leadingAnchor.constraint(equalTo: rail.leadingAnchor, constant: 18),
            topStack.trailingAnchor.constraint(equalTo: rail.trailingAnchor, constant: -18),
        ])

        if let title = page.railActionTitle, let railAction {
            let quiet = NSButton(title: title, target: self, action: railAction)
            quiet.isBordered = false
            quiet.attributedTitle = NSAttributedString(
                string: title,
                attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: NSColor.secondaryLabelColor]
            )
            quiet.translatesAutoresizingMaskIntoConstraints = false
            rail.addSubview(quiet)
            NSLayoutConstraint.activate([
                quiet.topAnchor.constraint(greaterThanOrEqualTo: topStack.bottomAnchor, constant: 18),
                quiet.leadingAnchor.constraint(equalTo: rail.leadingAnchor, constant: 18),
                quiet.bottomAnchor.constraint(equalTo: rail.bottomAnchor, constant: -18),
            ])
        } else {
            topStack.bottomAnchor.constraint(lessThanOrEqualTo: rail.bottomAnchor, constant: -18).isActive = true
        }
        return rail
    }

    private func makeStatusRow(_ status: Page.Status) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6

        switch status {
        case .waiting(let text):
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.isDisplayedWhenStopped = false
            spinner.startAnimation(nil)
            spinner.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                spinner.widthAnchor.constraint(equalToConstant: 13),
                spinner.heightAnchor.constraint(equalToConstant: 13),
            ])
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            row.addArrangedSubview(spinner)
            row.addArrangedSubview(label)
        case .warning(let text):
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
            if let symbol = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let imageView = NSImageView(image: symbol)
                imageView.contentTintColor = .systemOrange
                imageView.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    imageView.widthAnchor.constraint(equalToConstant: 14),
                    imageView.heightAnchor.constraint(equalToConstant: 14),
                ])
                row.addArrangedSubview(imageView)
            }
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textColor = .systemOrange
            row.addArrangedSubview(label)
        case .ready(let text):
            let config = NSImage.SymbolConfiguration(pointSize: 8, weight: .bold)
            if let symbol = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let imageView = NSImageView(image: symbol)
                imageView.contentTintColor = .systemGreen
                imageView.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    imageView.widthAnchor.constraint(equalToConstant: 9),
                    imageView.heightAnchor.constraint(equalToConstant: 9),
                ])
                row.addArrangedSubview(imageView)
            }
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textColor = .secondaryLabelColor
            row.addArrangedSubview(label)
        }
        return row
    }

    private func makeMainView(page: Page, secondaryAction: Selector?, primaryAction: Selector) -> NSView {
        let main = NSView()
        main.translatesAutoresizingMaskIntoConstraints = false
        let mainTextWidth = Self.windowWidth - Self.railWidth - 41

        let pathText = NSMutableAttributedString(
            string: page.pathPrefix,
            attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]
        )
        pathText.append(NSAttributedString(
            string: page.pathHighlight,
            attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.labelColor]
        ))
        let pathLabel = NSTextField(wrappingLabelWithString: "")
        pathLabel.attributedStringValue = pathText
        pathLabel.preferredMaxLayoutWidth = mainTextWidth - 30
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathLabel.translatesAutoresizingMaskIntoConstraints = false

        let infoButton = HoverInfoButton()
        infoButton.translatesAutoresizingMaskIntoConstraints = false
        infoButton.onHoverChange = { [weak self, weak infoButton] hovering in
            guard let self, let infoButton else { return }
            if hovering {
                self.cancelPendingPopoverClose()
                self.showInfoPopover(for: page, relativeTo: infoButton)
            } else if !self.isPopoverPinned {
                self.schedulePopoverClose()
            }
        }
        infoButton.onClick = { [weak self, weak infoButton] in
            guard let self, let infoButton else { return }
            self.cancelPendingPopoverClose()
            if self.popover?.isShown == true, self.isPopoverPinned {
                self.closePopover()
            } else {
                self.isPopoverPinned = true
                self.showInfoPopover(for: page, relativeTo: infoButton)
            }
        }

        let pathRow = NSView()
        pathRow.translatesAutoresizingMaskIntoConstraints = false
        pathRow.addSubview(pathLabel)
        pathRow.addSubview(infoButton)
        NSLayoutConstraint.activate([
            pathLabel.topAnchor.constraint(equalTo: pathRow.topAnchor),
            pathLabel.leadingAnchor.constraint(equalTo: pathRow.leadingAnchor),
            pathLabel.bottomAnchor.constraint(equalTo: pathRow.bottomAnchor),
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: infoButton.leadingAnchor, constant: -8),
            infoButton.topAnchor.constraint(equalTo: pathRow.topAnchor, constant: -2),
            infoButton.trailingAnchor.constraint(equalTo: pathRow.trailingAnchor),
            infoButton.widthAnchor.constraint(equalToConstant: 22),
            infoButton.heightAnchor.constraint(equalToConstant: 22),
        ])

        let bodyStack = verticalStack(spacing: 13)
        switch page.body {
        case .steps(let steps):
            for (index, step) in steps.enumerated() {
                bodyStack.addArrangedSubview(makeStepView(index: index + 1, step: step, width: mainTextWidth))
            }
        case .prose(let primary, let secondary):
            bodyStack.addArrangedSubview(wrappingLabel(primary, font: .systemFont(ofSize: 13), color: .labelColor, maxWidth: mainTextWidth))
            bodyStack.addArrangedSubview(wrappingLabel(secondary, font: .systemFont(ofSize: 12), color: .secondaryLabelColor, maxWidth: mainTextWidth))
        case .shortcuts(let groups):
            bodyStack.spacing = 9
            for group in groups {
                bodyStack.addArrangedSubview(makeShortcutGroupView(group, width: mainTextWidth))
            }
        }
        if let callout = page.callout {
            bodyStack.addArrangedSubview(makeCalloutView(callout, width: mainTextWidth))
        }

        let separator = separatorBox()
        var actionButtons: [NSView] = []
        if let secondaryTitle = page.secondaryTitle, let secondaryAction {
            let secondaryButton = NSButton(title: secondaryTitle, target: self, action: secondaryAction)
            secondaryButton.bezelStyle = .rounded
            if page.secondaryEscapes { secondaryButton.keyEquivalent = "\u{1b}" }
            actionButtons.append(secondaryButton)
        }

        let primaryEnabled = page.acknowledgmentTitle == nil || hasAcknowledgedOnboarding
        let primaryButton = NSButton(title: page.primaryTitle, target: self, action: primaryAction)
        primaryButton.bezelStyle = .rounded
        primaryButton.isEnabled = primaryEnabled
        primaryButton.keyEquivalent = primaryEnabled ? "\r" : ""
        primaryActionButton = primaryButton
        actionButtons.append(primaryButton)

        let actions = NSStackView(views: actionButtons)
        actions.orientation = .horizontal
        actions.spacing = 8
        actions.translatesAutoresizingMaskIntoConstraints = false

        for subview in [pathRow, bodyStack, separator, actions] { main.addSubview(subview) }
        var constraints = [
            pathRow.topAnchor.constraint(equalTo: main.topAnchor, constant: 24),
            pathRow.leadingAnchor.constraint(equalTo: main.leadingAnchor, constant: 20),
            pathRow.trailingAnchor.constraint(equalTo: main.trailingAnchor, constant: -20),
            bodyStack.topAnchor.constraint(equalTo: pathRow.bottomAnchor, constant: 14),
            bodyStack.leadingAnchor.constraint(equalTo: main.leadingAnchor, constant: 20),
            bodyStack.trailingAnchor.constraint(equalTo: main.trailingAnchor, constant: -20),
            separator.leadingAnchor.constraint(equalTo: main.leadingAnchor, constant: 20),
            separator.trailingAnchor.constraint(equalTo: main.trailingAnchor, constant: -20),
            actions.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 14),
            actions.trailingAnchor.constraint(equalTo: main.trailingAnchor, constant: -20),
            actions.bottomAnchor.constraint(equalTo: main.bottomAnchor, constant: -18),
        ]
        if let acknowledgmentTitle = page.acknowledgmentTitle {
            let checkbox = NSButton(checkboxWithTitle: acknowledgmentTitle, target: self, action: #selector(toggleAcknowledgment(_:)))
            checkbox.font = .systemFont(ofSize: 12)
            checkbox.lineBreakMode = .byWordWrapping
            checkbox.state = hasAcknowledgedOnboarding ? .on : .off
            checkbox.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            checkbox.translatesAutoresizingMaskIntoConstraints = false
            let checkboxHeight = ceil(checkbox.sizeThatFits(NSSize(width: mainTextWidth, height: 1000)).height)
            main.addSubview(checkbox)
            constraints += [
                checkbox.topAnchor.constraint(greaterThanOrEqualTo: bodyStack.bottomAnchor, constant: 12),
                checkbox.leadingAnchor.constraint(equalTo: main.leadingAnchor, constant: 20),
                checkbox.trailingAnchor.constraint(equalTo: main.trailingAnchor, constant: -20),
                checkbox.heightAnchor.constraint(greaterThanOrEqualToConstant: checkboxHeight),
                separator.topAnchor.constraint(equalTo: checkbox.bottomAnchor, constant: 12),
            ]
        } else {
            constraints.append(separator.topAnchor.constraint(greaterThanOrEqualTo: bodyStack.bottomAnchor, constant: 18))
        }
        NSLayoutConstraint.activate(constraints)
        return main
    }

    private func makeShortcutGroupView(_ group: ShortcutGroup, width: CGFloat) -> NSView {
        let titleLabel = NSTextField(labelWithString: group.title)
        titleLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        titleLabel.textColor = .labelColor

        let stack = verticalStack(spacing: 2.5, views: [titleLabel])
        for item in group.items {
            let keysLabel = NSTextField(labelWithString: item.keys)
            keysLabel.font = .monospacedSystemFont(ofSize: 10.5, weight: .semibold)
            keysLabel.textColor = .labelColor
            keysLabel.setContentHuggingPriority(.required, for: .horizontal)
            keysLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            keysLabel.translatesAutoresizingMaskIntoConstraints = false

            let descriptionLabel = NSTextField(wrappingLabelWithString: item.description)
            descriptionLabel.font = .systemFont(ofSize: 11)
            descriptionLabel.textColor = .secondaryLabelColor
            descriptionLabel.alignment = .right
            descriptionLabel.preferredMaxLayoutWidth = max(60, width - ceil(keysLabel.fittingSize.width) - 8)
            descriptionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            descriptionLabel.translatesAutoresizingMaskIntoConstraints = false

            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(keysLabel)
            row.addSubview(descriptionLabel)
            NSLayoutConstraint.activate([
                row.widthAnchor.constraint(equalToConstant: width),
                keysLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                keysLabel.topAnchor.constraint(equalTo: row.topAnchor),
                keysLabel.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor),
                descriptionLabel.leadingAnchor.constraint(greaterThanOrEqualTo: keysLabel.trailingAnchor, constant: 8),
                descriptionLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                descriptionLabel.topAnchor.constraint(equalTo: row.topAnchor),
                descriptionLabel.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            ])
            stack.addArrangedSubview(row)
        }
        return stack
    }

    private func makeStepView(index: Int, step: Step, width: CGFloat) -> NSView {
        let heading = NSMutableAttributedString(
            string: "\(index). ",
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
        )
        heading.append(NSAttributedString(
            string: step.action,
            attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor]
        ))

        let titleField = NSTextField(wrappingLabelWithString: "")
        titleField.attributedStringValue = heading
        titleField.preferredMaxLayoutWidth = width
        let detailField = wrappingLabel(step.detail, font: .systemFont(ofSize: 12), color: .secondaryLabelColor, maxWidth: width)
        return verticalStack(spacing: 3, views: [titleField, detailField])
    }

    private func makeCalloutView(_ callout: Callout, width: CGFloat) -> NSView {
        let box = SurfaceBackgroundView(style: .callout)
        box.translatesAutoresizingMaskIntoConstraints = false
        let innerWidth = width - 24
        let bodyLabel = wrappingLabel(
            callout.body,
            font: .systemFont(ofSize: 11.5),
            color: .secondaryLabelColor,
            maxWidth: innerWidth
        )

        let headerView: NSView
        let topInset: CGFloat
        if let actionTitle = callout.actionTitle {
            let completedTitle = callout.actionCompletedTitle ?? actionTitle
            let button = NSButton(
                title: callout.actionCompleted ? completedTitle : actionTitle,
                target: self,
                action: #selector(performCalloutAction)
            )
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
            button.isEnabled = !callout.actionCompleted
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.translatesAutoresizingMaskIntoConstraints = false

            let titleLabel = wrappingLabel(
                callout.title,
                font: .systemFont(ofSize: 12, weight: .semibold),
                color: .labelColor,
                maxWidth: max(80, innerWidth - ceil(button.fittingSize.width) - 10)
            )
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let headerRow = NSView()
            headerRow.translatesAutoresizingMaskIntoConstraints = false
            headerRow.addSubview(titleLabel)
            headerRow.addSubview(button)
            NSLayoutConstraint.activate([
                headerRow.widthAnchor.constraint(equalToConstant: innerWidth),
                titleLabel.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
                titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -10),
                titleLabel.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
                titleLabel.topAnchor.constraint(greaterThanOrEqualTo: headerRow.topAnchor),
                titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: headerRow.bottomAnchor),
                button.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
                button.topAnchor.constraint(equalTo: headerRow.topAnchor),
                button.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
            ])
            calloutActionButton = button
            calloutBodyLabel = bodyLabel
            calloutCompletedTitle = completedTitle
            headerView = headerRow
            topInset = 9
        } else {
            headerView = wrappingLabel(callout.title, font: .systemFont(ofSize: 12, weight: .semibold), color: .labelColor, maxWidth: innerWidth)
            topInset = 10
        }

        let stack = verticalStack(spacing: 4, views: [headerView, bodyLabel])
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: width),
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: topInset),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -10),
        ])
        return box
    }

    private func verticalStack(spacing: CGFloat, views: [NSView] = []) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func separatorBox() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        return box
    }

    private func wrappingLabel(_ text: String, font: NSFont, color: NSColor, maxWidth: CGFloat) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.preferredMaxLayoutWidth = maxWidth
        return label
    }

    private func makeAppIcon() -> NSImage {
        if Bundle.main.bundleIdentifier != nil, let icon = NSApp.applicationIconImage {
            return icon
        }
        return NSImage(size: NSSize(width: 48, height: 48), flipped: false) { bounds in
            NSColor(white: 0.05, alpha: 1).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 11, yRadius: 11).fill()
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 12, dy: 12))
            ring.lineWidth = 3
            NSColor.white.setStroke()
            ring.stroke()
            return true
        }
    }

    private func showInfoPopover(for page: Page, relativeTo button: NSView) {
        if let popover, popover.isShown { return }
        let view = HoverPopoverContentView()
        view.onHoverChange = { [weak self] hovering in
            guard let self else { return }
            if hovering {
                self.cancelPendingPopoverClose()
            } else if !self.isPopoverPinned {
                self.schedulePopoverClose()
            }
        }

        let contentWidth = Self.popoverWidth - 28
        let header = NSTextField(labelWithString: page.infoTitle)
        header.font = .systemFont(ofSize: 11.5, weight: .semibold)
        header.textColor = .secondaryLabelColor
        let divider = separatorBox()
        let stack = verticalStack(spacing: 9, views: [header, divider])
        divider.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

        for permission in page.permissions {
            let item = verticalStack(spacing: 2, views: [
                wrappingLabel(permission.name, font: .systemFont(ofSize: 12, weight: .semibold), color: .labelColor, maxWidth: contentWidth),
                wrappingLabel(permission.description, font: .systemFont(ofSize: 11.5), color: .secondaryLabelColor, maxWidth: contentWidth),
            ])
            stack.addArrangedSubview(item)
        }

        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            stack.widthAnchor.constraint(equalToConstant: contentWidth),
        ])
        view.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.popoverWidth, height: ceil(view.fittingSize.height))
        view.frame = NSRect(origin: .zero, size: size)

        let controller = NSViewController()
        controller.view = view

        let created = NSPopover()
        created.behavior = .transient
        created.animates = true
        created.delegate = self
        created.contentSize = size
        created.contentViewController = controller
        popover = created
        created.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    func popoverDidClose(_ notification: Notification) {
        cancelPendingPopoverClose()
        isPopoverPinned = false
        popover = nil
    }

    private func schedulePopoverClose() {
        cancelPendingPopoverClose()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isPopoverPinned else { return }
            self.closePopover()
        }
        popoverCloseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    private func cancelPendingPopoverClose() {
        popoverCloseWork?.cancel()
        popoverCloseWork = nil
    }

    private func closePopover() {
        cancelPendingPopoverClose()
        isPopoverPinned = false
        popover?.close()
        popover = nil
    }

    private func close() {
        timer?.invalidate()
        timer = nil
        shownLevel = nil
        showedPermissionFlow = false
        primaryActionButton = nil
        calloutActionButton = nil
        calloutBodyLabel = nil
        calloutCompletedTitle = nil
        closePopover()
        window?.close()
        window = nil
    }
}

private final class SurfaceBackgroundView: NSView {
    enum Style {
        case window
        case rail
        case callout
    }

    var onCancel: (() -> Void)?
    private let style: Style

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let onCancel, event.charactersIgnoringModifiers == "\u{1b}" {
            onCancel()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func updateLayer() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        switch style {
        case .window:
            layer?.backgroundColor = (isDark ? NSColor(white: 0.155, alpha: 1) : NSColor(white: 0.925, alpha: 1)).cgColor
        case .rail:
            layer?.backgroundColor = (isDark ? NSColor(white: 0.125, alpha: 1) : NSColor(white: 0.894, alpha: 1)).cgColor
        case .callout:
            layer?.cornerRadius = 8
            layer?.borderWidth = 0.5
            layer?.backgroundColor = (isDark ? NSColor(white: 1, alpha: 0.045) : NSColor(white: 0, alpha: 0.035)).cgColor
            layer?.borderColor = (isDark ? NSColor(white: 1, alpha: 0.09) : NSColor(white: 0, alpha: 0.09)).cgColor
        }
    }
}

private final class HoverInfoButton: NSButton {
    var onHoverChange: ((Bool) -> Void)?
    var onClick: (() -> Void)?
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        bezelStyle = .inline
        title = ""
        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .regular)
        image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: "Permissions info")?
            .withSymbolConfiguration(config)
        imageScaling = .scaleProportionallyDown
        contentTintColor = .secondaryLabelColor
        target = self
        action = #selector(clicked)
        wantsLayer = true
        layer?.cornerRadius = 11
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        contentTintColor = .labelColor
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        contentTintColor = .secondaryLabelColor
        layer?.backgroundColor = nil
        onHoverChange?(false)
    }

    @objc private func clicked() { onClick?() }
}

private final class HoverPopoverContentView: NSView {
    var onHoverChange: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChange?(false)
    }
}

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
