import AppKit

// The menu bar item: ring's stand-in for i3bar's workspace buttons and binding mode indicator. The title lists
// the focused output's workspaces with the visible one emphasised; the menu runs commands exactly as a key
// binding or `ring msg` would.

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

    var runState: RunState = .running
    var workspaces: [Workspace] = []
    var focusedOutput = ""
    /// The binding mode, "default" unless a `mode` command changed it.
    var mode = "default"
    var configPath = ""
    var configErrors: [String] = []
    /// Things the user should know about: no Accessibility, another tiling window manager running, secure input.
    var warnings: [String] = []
    var version = ""
}

final class StatusItem: NSObject, NSMenuDelegate {
    private let item: NSStatusItem?
    private let snapshot: () -> StatusSnapshot
    private let run: (String) -> Void
    private let openBorders: (NSStatusBarButton?) -> Void
    private let toggleRunning: () -> Void
    private let quit: () -> Void
    /// What the title was last drawn from.
    private var drawn: StatusSnapshot?

    init(
        snapshot: @escaping () -> StatusSnapshot,
        run: @escaping (String) -> Void,
        openBorders: @escaping (NSStatusBarButton?) -> Void,
        toggleRunning: @escaping () -> Void,
        quit: @escaping () -> Void,
        attachToStatusBar: Bool = true
    ) {
        self.snapshot = snapshot
        self.run = run
        self.openBorders = openBorders
        self.toggleRunning = toggleRunning
        self.quit = quit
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

    func refresh() {
        let state = snapshot()
        guard state != drawn else { return }
        drawn = state
        item?.button?.attributedTitle = Self.attributedTitle(for: state)
    }

    static func attributedTitle(for state: StatusSnapshot) -> NSAttributedString {
        let font = Self.regularFont
        let bold = Self.boldFont
        let title = NSMutableAttributedString()
        if state.runState != .running {
            title.append(NSAttributedString(string: "ring", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
            if !state.warnings.isEmpty {
                title.append(NSAttributedString(string: " !", attributes: [.font: bold, .foregroundColor: NSColor.systemRed]))
            }
            return title
        }
        let shown = state.workspaces.filter { $0.output == state.focusedOutput }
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
        if state.mode != "default" {
            title.append(NSAttributedString(string: "  \(state.mode)", attributes: [.font: bold, .foregroundColor: NSColor.systemOrange]))
        }
        if !state.configErrors.isEmpty || !state.warnings.isEmpty {
            title.append(NSAttributedString(string: " !", attributes: [.font: bold, .foregroundColor: NSColor.systemRed]))
        }
        return title
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let state = snapshot()

        for warning in state.warnings { menu.addItem(note(warning)) }
        if !state.configErrors.isEmpty {
            menu.addItem(note("\(state.configErrors.count) config \(state.configErrors.count == 1 ? "error" : "errors"):"))
            for error in state.configErrors.prefix(8) { menu.addItem(note("  " + error)) }
            if state.configErrors.count > 8 { menu.addItem(note("  and \(state.configErrors.count - 8) more, see `ring -C`")) }
        }
        if !state.warnings.isEmpty || !state.configErrors.isEmpty { menu.addItem(.separator()) }

        if state.runState != .running {
            menu.addItem(state.runState == .stopped ? action("Start ring", #selector(toggleRing)) : note("Stopping ring…"))
            menu.addItem(.separator())
            menu.addItem(action("Open Config", #selector(openConfig)))
            menu.addItem(action("Show Log", #selector(openLog)))
            menu.addItem(.separator())
            menu.addItem(note(state.runState == .stopped ? "ring \(state.version) (stopped)" : "ring \(state.version)"))
            menu.addItem(action("Quit ring", #selector(quitRing)))
            return
        }

        let multipleOutputs = Set(state.workspaces.map(\.output)).count > 1
        for workspace in state.workspaces {
            let title = multipleOutputs ? "\(workspace.name)  (\(workspace.output))" : workspace.name
            let entry = command("Workspace \(title)", "workspace \(quoted(workspace.name))")
            entry.state = workspace.isFocused ? .on : workspace.isVisible ? .mixed : .off
            menu.addItem(entry)
        }
        if !state.workspaces.isEmpty { menu.addItem(.separator()) }

        menu.addItem(submenu("Layout", [
            ("Split Horizontally", "split h"), ("Split Vertically", "split v"), nil,
            ("Tabbed", "layout tabbed"), ("Stacking", "layout stacking"), ("Toggle Split", "layout toggle split"),
        ]))
        menu.addItem(submenu("Window", [
            ("Toggle Floating", "floating toggle"), ("Toggle Fullscreen", "fullscreen toggle"), ("Toggle Sticky", "sticky toggle"), nil,
            ("Move to Scratchpad", "move scratchpad"), ("Show Scratchpad", "scratchpad show"), nil,
            ("Focus Parent", "focus parent"), ("Focus Child", "focus child"), nil,
            ("Close", "kill"),
        ]))
        if state.mode != "default" {
            menu.addItem(command("Leave Mode \"\(state.mode)\"", "mode \"default\""))
        }
        menu.addItem(.separator())

        menu.addItem(action("Customize Borders…", #selector(customizeBorders)))
        menu.addItem(action("Open Config", #selector(openConfig)))
        menu.addItem(command("Reload Config", "reload"))
        menu.addItem(command("Restart ring", "restart"))
        menu.addItem(action("Stop ring", #selector(toggleRing)))
        menu.addItem(action("Show Log", #selector(openLog)))
        menu.addItem(.separator())
        menu.addItem(note("ring \(state.version)"))
        menu.addItem(action("Quit ring", #selector(quitRing)))
    }

    // MARK: Items

    private func note(_ text: String) -> NSMenuItem {
        let entry = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        entry.isEnabled = false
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

    @objc private func toggleRing() {
        toggleRunning()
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
