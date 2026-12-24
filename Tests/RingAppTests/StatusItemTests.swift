import AppKit
import Testing
@testable import RingApp

@MainActor
@Test func statusTitleReflectsRunState() {
    var running = StatusSnapshot(
        runState: .running,
        workspaces: [
            .init(name: "1", output: "Main", isVisible: true, isFocused: true, isUrgent: false),
            .init(name: "2", output: "Main", isVisible: false, isFocused: false, isUrgent: false),
        ],
        focusedOutput: "Main",
        mode: "resize",
        version: "1.0"
    )
    #expect(StatusItem.attributedTitle(for: running).string == "1 2  resize")

    running.runState = .stopped
    let stoppedTitle = StatusItem.attributedTitle(for: running)
    #expect(stoppedTitle.string == "ring")
    #expect((stoppedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) == .secondaryLabelColor)

    running.warnings = ["Another ring is already running"]
    #expect(StatusItem.attributedTitle(for: running).string == "ring !")

    running.runState = .stopping
    running.warnings = []
    #expect(StatusItem.attributedTitle(for: running).string == "ring")
}

@MainActor
@Test func statusMenuTogglesBetweenStopStoppingAndStart() throws {
    var state = StatusSnapshot(
        runState: .running,
        workspaces: [
            .init(name: "1", output: "Main", isVisible: true, isFocused: true, isUrgent: false),
        ],
        focusedOutput: "Main",
        configPath: "/tmp/config",
        version: "1.0"
    )
    var commands: [String] = []
    var toggleCalls = 0
    var quitCalls = 0

    let statusItem = StatusItem(
        snapshot: { state },
        run: { commands.append($0) },
        openBorders: { _ in },
        toggleRunning: { toggleCalls += 1 },
        quit: { quitCalls += 1 },
        attachToStatusBar: false
    )

    func trigger(_ item: NSMenuItem) throws {
        let target = try #require(item.target as? NSObject)
        let selector = try #require(item.action)
        _ = target.perform(selector, with: item)
    }

    let menu = NSMenu()
    statusItem.menuNeedsUpdate(menu)
    let runningTitles = menu.items.map(\.title)
    #expect(runningTitles.contains("Stop ring"))
    #expect(!runningTitles.contains("Start ring"))
    #expect(runningTitles.contains("Workspace 1"))
    #expect(runningTitles.contains("Layout"))
    #expect(runningTitles.contains("Customize Borders…"))
    #expect(runningTitles.contains("Restart ring"))
    #expect(runningTitles.contains("ring 1.0"))

    let stopItem = try #require(menu.items.first { $0.title == "Stop ring" })
    #expect(stopItem.isEnabled)
    try trigger(stopItem)
    #expect(toggleCalls == 1)
    #expect(commands.isEmpty)

    state.runState = .stopping
    statusItem.menuNeedsUpdate(menu)
    let stoppingTitles = menu.items.map(\.title)
    #expect(stoppingTitles.contains("Stopping ring…"))
    #expect(!stoppingTitles.contains("Stop ring"))
    #expect(!stoppingTitles.contains("Start ring"))
    #expect(!stoppingTitles.contains("Layout"))
    #expect(!stoppingTitles.contains("Workspace 1"))
    let stoppingItem = try #require(menu.items.first { $0.title == "Stopping ring…" })
    #expect(!stoppingItem.isEnabled)

    state.runState = .stopped
    state.warnings = ["Another ring is already running"]
    statusItem.menuNeedsUpdate(menu)
    let stoppedTitles = menu.items.map(\.title)
    #expect(stoppedTitles.contains("Another ring is already running"))
    #expect(stoppedTitles.contains("Start ring"))
    #expect(!stoppedTitles.contains("Stop ring"))
    #expect(!stoppedTitles.contains("Layout"))
    #expect(!stoppedTitles.contains("Workspace 1"))
    #expect(stoppedTitles.contains("Open Config"))
    #expect(stoppedTitles.contains("Show Log"))
    #expect(stoppedTitles.contains("ring 1.0 (stopped)"))

    let startItem = try #require(menu.items.first { $0.title == "Start ring" })
    #expect(startItem.isEnabled)
    try trigger(startItem)
    #expect(toggleCalls == 2)

    let quitItem = try #require(menu.items.first { $0.title == "Quit ring" })
    #expect(quitItem.isEnabled)
    try trigger(quitItem)
    #expect(quitCalls == 1)
    #expect(commands.isEmpty)
}
