import AppKit
import CoreText

struct StatusSnapshot: Equatable {
    enum RunState: Equatable {
        case running
        case stopping
        case stopped
    }

    struct Workspace: Equatable {
        var name: String
        var output: String
        var isVisible: Bool
        var isFocused: Bool
        var isUrgent: Bool
    }

    struct Output: Equatable {
        var index: Int
        var name: String
        var isFocused: Bool
    }

    var runState: RunState = .running
    var outputs: [Output] = []
    var workspaces: [Workspace] = []
    var focusedOutput = ""
    /// The binding mode, "default" unless a `mode` command changed it.
    var mode = "default"
    var configPath = ""
    var configErrors: [String] = []
    /// Things the user should know about: no Accessibility, another tiling window manager running, secure input.
    var warnings: [String] = []
    var needsAccessibility = false
    var version = ""
    var updateState: UpdateState = .idle
    var animationsEnabled = false
}

final class StatusItem: NSObject, NSMenuDelegate {
    enum ViewMode: String, CaseIterable, Equatable {
        case allWorkspaces = "all-workspaces"
        case activeWorkspace = "active-workspace"
        case workspaceBadge = "workspace-badge"
        case dots = "dots"
        case iconOnly = "icon-only"

        var title: String {
            switch self {
            case .allWorkspaces: return "All Workspaces"
            case .activeWorkspace: return "Active Workspace"
            case .workspaceBadge: return "Workspace Badge"
            case .dots: return "Dots"
            case .iconOnly: return "Icon Only"
            }
        }
    }

    struct Presentation {
        var image: NSImage?
        var attributedTitle: NSAttributedString
    }

    private static let viewModeKey = "status-item-view-mode"

    private let item: NSStatusItem?
    private let snapshot: () -> StatusSnapshot
    private let run: (String) -> Void
    private let openBorders: (NSStatusBarButton?) -> Void
    private let toggleAnimations: () -> Void
    private let toggleRunning: () -> Void
    private let grantAccess: () -> Void
    private let showShortcuts: () -> Void
    private let updateAction: () -> Void
    private let quit: () -> Void
    private let defaults: UserDefaults
    private(set) var viewMode: ViewMode
    private var drawn: StatusSnapshot?
    private var drawnViewMode: ViewMode?

    init(
        snapshot: @escaping () -> StatusSnapshot,
        run: @escaping (String) -> Void,
        openBorders: @escaping (NSStatusBarButton?) -> Void,
        toggleAnimations: @escaping () -> Void = {},
        toggleRunning: @escaping () -> Void,
        grantAccess: @escaping () -> Void = {},
        showShortcuts: @escaping () -> Void = {},
        updateAction: @escaping () -> Void = {},
        quit: @escaping () -> Void,
        defaults: UserDefaults = .standard,
        attachToStatusBar: Bool = true
    ) {
        self.snapshot = snapshot
        self.run = run
        self.openBorders = openBorders
        self.toggleAnimations = toggleAnimations
        self.toggleRunning = toggleRunning
        self.grantAccess = grantAccess
        self.showShortcuts = showShortcuts
        self.updateAction = updateAction
        self.quit = quit
        self.defaults = defaults
        self.viewMode = defaults.string(forKey: Self.viewModeKey).flatMap(ViewMode.init(rawValue:)) ?? .allWorkspaces
        self.item = attachToStatusBar ? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) : nil
        super.init()
        if let item {
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            refresh()
        }
    }

    private static let regularFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    private static let boldFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold)
    private static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)
    private static let activeRingIcon = makeRingIcon(alpha: 1)
    private static let dimmedRingIcon = makeRingIcon(alpha: 0.38)

    func refresh() {
        let state = snapshot()
        guard state != drawn || viewMode != drawnViewMode else { return }
        drawn = state
        drawnViewMode = viewMode
        guard let button = item?.button else { return }
        let presentation = Self.presentation(for: state, viewMode: viewMode)
        button.image = presentation.image
        button.attributedTitle = presentation.attributedTitle
        if presentation.image == nil {
            button.imagePosition = .noImage
        } else if presentation.attributedTitle.length == 0 {
            button.imagePosition = .imageOnly
        } else {
            button.imagePosition = .imageLeft
        }
    }

    static func presentation(for state: StatusSnapshot, viewMode: ViewMode) -> Presentation {
        let font = Self.regularFont
        let bold = Self.boldFont
        let title = NSMutableAttributedString()

        if state.runState != .running {
            let image: NSImage?
            switch viewMode {
            case .allWorkspaces, .activeWorkspace:
                image = nil
                title.append(NSAttributedString(string: "ring", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
            case .workspaceBadge, .dots, .iconOnly:
                image = dimmedRingIcon
            }
            if !state.warnings.isEmpty || state.needsAccessibility {
                title.append(NSAttributedString(string: " !", attributes: [.font: bold, .foregroundColor: NSColor.systemRed]))
            }
            return Presentation(image: image, attributedTitle: title)
        }

        let shown = state.workspaces.filter {
            $0.output == state.focusedOutput && ($0.isVisible || $0.isFocused || !WindowManager.isAgentWorkspace($0.name))
        }
        let active = shown.first(where: \.isFocused) ?? shown.first(where: \.isVisible)
        let image: NSImage?

        switch viewMode {
        case .allWorkspaces:
            image = nil
            for (index, workspace) in shown.enumerated() {
                if index > 0 { title.append(NSAttributedString(string: " ", attributes: [.font: font])) }
                var attributes: [NSAttributedString.Key: Any] = [.font: workspace.isVisible ? bold : font]
                if workspace.isUrgent {
                    attributes[.foregroundColor] = NSColor.systemRed
                } else if !workspace.isVisible {
                    attributes[.foregroundColor] = NSColor.secondaryLabelColor
                }
                title.append(NSAttributedString(string: workspace.name, attributes: attributes))
            }
            if shown.isEmpty { title.append(NSAttributedString(string: "ring", attributes: [.font: font])) }
        case .activeWorkspace:
            image = nil
            if let active {
                var attributes: [NSAttributedString.Key: Any] = [.font: bold]
                if active.isUrgent { attributes[.foregroundColor] = NSColor.systemRed }
                title.append(NSAttributedString(string: active.name, attributes: attributes))
            } else {
                title.append(NSAttributedString(string: "ring", attributes: [.font: font]))
            }
        case .workspaceBadge:
            image = active.map { badgeImage(text: $0.name) } ?? activeRingIcon
        case .dots:
            image = shown.isEmpty ? activeRingIcon : dotsImage(for: shown)
        case .iconOnly:
            image = activeRingIcon
        }

        if state.mode != "default" {
            let prefix = image == nil ? "  " : " "
            title.append(NSAttributedString(string: "\(prefix)\(state.mode)", attributes: [.font: bold, .foregroundColor: NSColor.systemOrange]))
        }
        if !state.configErrors.isEmpty || !state.warnings.isEmpty || state.needsAccessibility {
            title.append(NSAttributedString(string: " !", attributes: [.font: bold, .foregroundColor: NSColor.systemRed]))
        }
        return Presentation(image: image, attributedTitle: title)
    }

    private static func makeRingIcon(alpha: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { bounds in
            let diameter: CGFloat = 12.5
            let inset = (bounds.width - diameter) / 2
            let path = NSBezierPath(ovalIn: NSRect(x: inset, y: inset, width: diameter, height: diameter))
            path.lineWidth = 1.6
            NSColor.black.withAlphaComponent(alpha).setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func badgeImage(text: String) -> NSImage {
        let attributed = NSAttributedString(string: text, attributes: [
            .font: badgeFont,
            .foregroundColor: NSColor.black,
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let height: CGFloat = 16
        let badgeHeight: CGFloat = 15
        let badgeWidth = max(badgeHeight, ceil(glyphBounds.width) + 7)
        let image = NSImage(size: NSSize(width: badgeWidth, height: height), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let badgeRect = NSRect(
                x: 0,
                y: (bounds.height - badgeHeight) / 2,
                width: badgeWidth,
                height: badgeHeight
            )
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            NSColor.black.setFill()
            NSBezierPath(roundedRect: badgeRect, xRadius: 3.5, yRadius: 3.5).fill()
            context.setBlendMode(.destinationOut)
            let x = badgeRect.minX + (badgeRect.width - glyphBounds.width) / 2 - glyphBounds.origin.x
            let y = badgeRect.minY + (badgeRect.height - glyphBounds.height) / 2 - glyphBounds.origin.y
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, context)
            context.endTransparencyLayer()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func dotsImage(for workspaces: [StatusSnapshot.Workspace]) -> NSImage {
        let height: CGFloat = 16
        let step: CGFloat = 10
        let padding: CGFloat = 2
        let width = CGFloat(workspaces.count) * step + padding * 2
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { bounds in
            for (index, workspace) in workspaces.enumerated() {
                let centerX = padding + CGFloat(index) * step + step / 2
                let centerY = bounds.midY
                if workspace.isUrgent {
                    let diameter: CGFloat = 6.5
                    let rect = NSRect(x: centerX - diameter / 2, y: centerY - diameter / 2, width: diameter, height: diameter)
                    let ring = NSBezierPath(ovalIn: rect)
                    ring.lineWidth = 1.5
                    NSColor.black.setStroke()
                    ring.stroke()
                } else {
                    let diameter: CGFloat = workspace.isVisible ? 6 : 4.5
                    let alpha: CGFloat = workspace.isVisible ? 1 : 0.35
                    let rect = NSRect(x: centerX - diameter / 2, y: centerY - diameter / 2, width: diameter, height: diameter)
                    NSColor.black.withAlphaComponent(alpha).setFill()
                    NSBezierPath(ovalIn: rect).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let state = snapshot()

        for warning in state.warnings { menu.addItem(wrappedNote(warning)) }
        if state.needsAccessibility {
            menu.addItem(action("Grant Access…", #selector(openGrantAccess)))
        }
        if !state.configErrors.isEmpty {
            menu.addItem(note("\(state.configErrors.count) config \(state.configErrors.count == 1 ? "error" : "errors"):"))
            for error in state.configErrors.prefix(8) { menu.addItem(wrappedNote("  " + error)) }
            if state.configErrors.count > 8 { menu.addItem(note("  and \(state.configErrors.count - 8) more, see `ring -C`")) }
        }
        if !state.warnings.isEmpty || state.needsAccessibility || !state.configErrors.isEmpty { menu.addItem(.separator()) }

        if state.runState != .running {
            menu.addItem(state.runState == .stopped ? action("Start ring", #selector(toggleRing)) : note("Stopping ring…"))
            menu.addItem(.separator())
            menu.addItem(action("Keyboard Shortcuts…", #selector(openShortcuts)))
            menu.addItem(appearanceMenu(isRunning: false, animationsEnabled: state.animationsEnabled))
            menu.addItem(miscMenu(for: state))
            if let updateItem = activeUpdateMenuItem(for: state.updateState) {
                menu.addItem(updateItem)
            }
            menu.addItem(.separator())
            menu.addItem(action("Quit ring", #selector(quitRing)))
            return
        }

        func addWorkspace(_ workspace: StatusSnapshot.Workspace, title: String, outputIndex: Int? = nil) {
            let switchCommand = "workspace --no-auto-back-and-forth \(quoted(workspace.name))"
            let fullCommand = outputIndex.map { "focus output \($0), \(switchCommand)" } ?? switchCommand
            let entry = command("Workspace \(title)", fullCommand)
            entry.state = workspace.isFocused ? .on : workspace.isVisible ? .mixed : .off
            menu.addItem(entry)
        }

        if state.outputs.count > 1 {
            for (offset, output) in state.outputs.enumerated() {
                if offset > 0 { menu.addItem(.separator()) }
                menu.addItem(note("Monitor \(output.index) — \(output.name)"))
                for workspace in state.workspaces where workspace.output == output.name {
                    addWorkspace(workspace, title: workspace.name, outputIndex: output.index)
                }
            }
            menu.addItem(.separator())
        } else {
            let multipleOutputs = Set(state.workspaces.map(\.output)).count > 1
            for workspace in state.workspaces {
                addWorkspace(workspace, title: multipleOutputs ? "\(workspace.name)  (\(workspace.output))" : workspace.name)
            }
            if !state.workspaces.isEmpty { menu.addItem(.separator()) }
        }

        menu.addItem(submenu("Layout", [
            ("Split Horizontally", "split h"), ("Split Vertically", "split v"), nil,
            ("Tabbed", "layout tabbed"), ("Accordion", "layout accordion"), ("Toggle Split", "layout toggle split"),
        ]))
        var windowEntries: [(String, String)?] = [
            ("Toggle Floating", "floating toggle"), ("Toggle Fullscreen", "fullscreen toggle"), ("Toggle Sticky", "sticky toggle"), nil,
            ("Move to Scratchpad", "move scratchpad"), ("Show Scratchpad", "scratchpad show"), nil,
            ("Focus Parent", "focus parent"), ("Focus Child", "focus child"), nil,
            ("Close", "kill"),
        ]
        if state.outputs.count > 1 {
            windowEntries.append(nil)
            for output in state.outputs {
                windowEntries.append(("Move to Monitor \(output.index) (\(output.name))", "move container to output \(output.index)"))
            }
        }
        menu.addItem(submenu("Window", windowEntries))
        if state.outputs.count > 1 {
            var monitorEntries: [(String, String)?] = state.outputs.map {
                ("Focus Monitor \($0.index) (\($0.name))", "focus output \($0.index)")
            }
            monitorEntries.append(nil)
            monitorEntries += state.outputs.map {
                ("Move Workspace to Monitor \($0.index) (\($0.name))", "move workspace to output \($0.index)")
            }
            menu.addItem(submenu("Monitor", monitorEntries))
        }
        if state.mode != "default" {
            menu.addItem(command("Leave Mode \"\(state.mode)\"", "mode \"default\""))
        }
        menu.addItem(.separator())

        menu.addItem(action("Keyboard Shortcuts…", #selector(openShortcuts)))
        menu.addItem(appearanceMenu(isRunning: true, animationsEnabled: state.animationsEnabled))
        menu.addItem(miscMenu(for: state))
        if let updateItem = activeUpdateMenuItem(for: state.updateState) {
            menu.addItem(updateItem)
        }
        menu.addItem(.separator())
        menu.addItem(action("Pause Tiling", #selector(toggleRing)))
        menu.addItem(command("Restart ring", "restart"))
        menu.addItem(action("Quit ring", #selector(quitRing)))
    }

    private func appearanceMenu(isRunning: Bool, animationsEnabled: Bool) -> NSMenuItem {
        let menu = NSMenu()
        menu.addItem(action("Borders (Experimental)…", #selector(customizeBorders)))
        let animations = action("Window Animations (Experimental)", #selector(toggleWindowAnimations))
        animations.state = animationsEnabled ? .on : .off
        menu.addItem(animations)
        menu.addItem(viewModeMenu())
        menu.addItem(.separator())
        menu.addItem(action("Open Config", #selector(openConfig)))
        if isRunning {
            menu.addItem(command("Reload Config", "reload"))
        }
        let parent = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        parent.submenu = menu
        return parent
    }

    private func miscMenu(for state: StatusSnapshot) -> NSMenuItem {
        let menu = NSMenu()
        menu.addItem(updateMenuItem(for: state.updateState))
        menu.addItem(action("Show Log", #selector(openLog)))
        menu.addItem(.separator())
        menu.addItem(note(state.runState == .stopped ? "ring \(state.version) (stopped)" : "ring \(state.version)"))
        let parent = NSMenuItem(title: "Misc", action: nil, keyEquivalent: "")
        parent.submenu = menu
        return parent
    }

    private func updateMenuItem(for updateState: UpdateState) -> NSMenuItem {
        switch updateState {
        case .checking:
            return note("Checking for Updates…")
        case .available(let release):
            return action("Update to \(release.tagName)…", #selector(performUpdate))
        case .downloading(let release):
            return note("Downloading \(release.tagName)…")
        case .installing(let release):
            return note("Installing \(release.tagName)…")
        case .idle, .upToDate, .failed:
            return action("Check for Updates…", #selector(performUpdate))
        }
    }

    private func activeUpdateMenuItem(for updateState: UpdateState) -> NSMenuItem? {
        switch updateState {
        case .available, .downloading, .installing:
            return updateMenuItem(for: updateState)
        case .idle, .checking, .upToDate, .failed:
            return nil
        }
    }

    // MARK: Items

    private func note(_ text: String) -> NSMenuItem {
        let entry = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        entry.isEnabled = false
        return entry
    }

    private func wrappedNote(_ text: String) -> NSMenuItem {
        let entry = note(text)
        let width: CGFloat = 260
        let horizontalInset: CGFloat = 14
        let verticalInset: CGFloat = 4
        let contentWidth = width - horizontalInset * 2

        let label = NSTextField(wrappingLabelWithString: text)
        label.font = NSFont.menuFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.preferredMaxLayoutWidth = contentWidth

        let textHeight = ceil(label.sizeThatFits(NSSize(width: contentWidth, height: .greatestFiniteMagnitude)).height)
        label.frame = NSRect(x: horizontalInset, y: verticalInset, width: contentWidth, height: textHeight)

        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: textHeight + verticalInset * 2))
        container.addSubview(label)
        entry.view = container
        return entry
    }

    private func command(_ title: String, _ command: String) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: #selector(runCommand(_:)), keyEquivalent: "")
        entry.target = self
        entry.representedObject = command
        entry.toolTip = command
        return entry
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        entry.target = self
        return entry
    }

    private func submenu(_ title: String, _ entries: [(String, String)?]) -> NSMenuItem {
        let menu = NSMenu()
        for entry in entries {
            menu.addItem(entry.map { command($0.0, $0.1) } ?? .separator())
        }
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parent.submenu = menu
        return parent
    }

    private func viewModeMenu() -> NSMenuItem {
        let menu = NSMenu()
        for mode in ViewMode.allCases {
            let entry = action(mode.title, #selector(selectViewMode(_:)))
            entry.representedObject = mode
            entry.state = mode == viewMode ? .on : .off
            menu.addItem(entry)
        }
        let parent = NSMenuItem(title: "Menu Bar", action: nil, keyEquivalent: "")
        parent.submenu = menu
        return parent
    }

    /// A workspace name as an i3 command argument.
    private func quoted(_ name: String) -> String {
        "\"" + name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    @objc private func runCommand(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? String else { return }
        run(command)
    }

    @objc private func customizeBorders() {
        openBorders(item?.button)
    }

    @objc private func toggleWindowAnimations() {
        toggleAnimations()
    }

    @objc private func selectViewMode(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? ViewMode, mode != viewMode else { return }
        viewMode = mode
        defaults.set(mode.rawValue, forKey: Self.viewModeKey)
        refresh()
    }

    @objc private func toggleRing() {
        toggleRunning()
    }

    @objc private func openGrantAccess() {
        grantAccess()
    }

    @objc private func openShortcuts() {
        showShortcuts()
    }

    @objc private func performUpdate() {
        updateAction()
    }

    @objc private func quitRing() {
        quit()
    }

    @objc private func openConfig() {
        let path = snapshot().configPath
        guard !path.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func openLog() {
        NSWorkspace.shared.open(Log.logURL)
    }
}
