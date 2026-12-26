import AppKit
import RingAX
import Testing
@testable import RingApp

@MainActor
@Suite struct OnboardingTests {
    @Test func accessibilityPagesMatchOSVersionAndAccessLevel() {
        let overrideNone = Onboarding.accessibilityPage(
            level: .none,
            settingName: "System & App Protection Override",
            grantsPerApp: true,
            isStartup: true
        )
        #expect(overrideNone.title == "Allow ring to manage windows")
        #expect(overrideNone.status == .waiting("Waiting for permission"))
        #expect(overrideNone.railActionTitle == "Quit")
        #expect(overrideNone.pathHighlight == "System & App Protection Override")
        if case .steps(let steps) = overrideNone.body {
            #expect(steps.count == 3)
            #expect(steps[0].detail == "Pick ring under Recently Requested, or click Choose App and select ring.app in Applications. If it is already listed, remove it first.")
            #expect(steps[1].action == "Select Override System Protections")
        } else {
            Issue.record("expected steps body")
        }
        #expect(overrideNone.callout?.title == "ring is a local app")
        #expect(overrideNone.callout?.body.contains("red warning") == true)
        #expect(overrideNone.acknowledgmentTitle != nil)
        #expect(overrideNone.secondaryTitle == nil)
        #expect(overrideNone.permissions.count == 2)
        #expect(overrideNone.permissions[0].name.contains("System & App Protection Override"))

        let perApp = Onboarding.accessibilityPage(
            level: .perApp,
            settingName: "System & App Protection Override",
            grantsPerApp: true,
            isStartup: false
        )
        #expect(perApp.title == "ring needs access to every app")
        #expect(perApp.status == .warning("Limited to chosen apps"))
        #expect(perApp.railActionTitle == "Close")
        #expect(perApp.callout?.title == "ring is a local app")
        #expect(perApp.acknowledgmentTitle != nil)
        #expect(perApp.secondaryTitle == nil)
        if case .steps(let steps) = perApp.body {
            #expect(steps.count == 3)
            #expect(steps[0].action.contains("minus"))
            #expect(steps[1].detail == "Pick ring under Recently Requested, or click Choose App and select ring.app in Applications.")
        } else {
            Issue.record("expected steps body")
        }

        let macOS15 = Onboarding.accessibilityPage(
            level: .none,
            settingName: "Accessibility",
            grantsPerApp: false,
            isStartup: true
        )
        #expect(macOS15.pathHighlight == "Accessibility")
        #expect(macOS15.railNote.contains("Accessibility access"))
        #expect(macOS15.callout?.title == "ring is a local app")
        #expect(macOS15.callout?.body.contains("Accessibility access") == true)
        #expect(macOS15.callout?.body.contains("red warning") == false)
        #expect(macOS15.acknowledgmentTitle != nil)
        #expect(macOS15.secondaryTitle == nil)
        if case .steps(let steps) = macOS15.body {
            #expect(steps.count == 2)
            #expect(steps[0].detail == "This window continues automatically once access is granted.")
            #expect(steps[1].detail == "Click + and select ring.app from your Applications folder.")
        } else {
            Issue.record("expected steps body")
        }

        let macOS270 = Onboarding.accessibilityPage(
            level: .none,
            settingName: "Device Control and Data Access",
            grantsPerApp: false,
            isStartup: true
        )
        #expect(macOS270.pathHighlight == "Device Control and Data Access")
        #expect(!macOS270.railNote.contains("Access access"))
        #expect(macOS270.callout?.title == "ring is a local app")
        #expect(macOS270.callout?.body.contains("Device Control and Data Access") == true)
        #expect(macOS270.callout?.body.contains("Access access") == false)
        #expect(macOS270.acknowledgmentTitle != nil)
        #expect(macOS270.secondaryTitle == nil)
        #expect(macOS270.permissions[0].name == "Device Control and Data Access (Required)")
    }

    @Test func acknowledgmentCheckboxGatesOpenSystemSettingsButton() throws {
        let onboarding = Onboarding()
        let page = Onboarding.accessibilityPage(
            level: .none,
            settingName: "System & App Protection Override",
            grantsPerApp: true,
            isStartup: true
        )
        let view = onboarding.buildContentView(
            page: page,
            railAction: nil,
            secondaryAction: nil,
            primaryAction: #selector(NSObject.description)
        )
        let buttons = allButtons(in: view)
        let primary = try #require(buttons.first { $0.title == "Open System Settings" })
        let checkbox = try #require(buttons.first { $0.title == page.acknowledgmentTitle })
        #expect(!buttons.contains { $0.title == "Reveal App" })
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        view.layoutSubtreeIfNeeded()
        #expect(checkbox.frame.width <= 345)
        #expect(checkbox.frame.height >= 28)

        #expect(checkbox.state == .off)
        #expect(!primary.isEnabled)
        #expect(primary.keyEquivalent == "")

        checkbox.state = .on
        _ = checkbox.sendAction(checkbox.action, to: checkbox.target)
        #expect(primary.isEnabled)
        #expect(primary.keyEquivalent == "\r")

        checkbox.state = .off
        _ = checkbox.sendAction(checkbox.action, to: checkbox.target)
        #expect(!primary.isEnabled)
        #expect(primary.keyEquivalent == "")
    }

    @Test func swooshPageExplainsMacOSSpaceSwitching() {
        let page = Onboarding.swooshPage()
        #expect(page.title == "Turn off macOS Space switching?")
        #expect(page.status == nil)
        #expect(page.railActionTitle == nil)
        #expect(page.callout == nil)
        #expect(page.acknowledgmentTitle == nil)
        #expect(page.secondaryTitle == "Keep On")
        #expect(page.secondaryEscapes)
        #expect(page.primaryTitle == "Turn Off")
        #expect(page.permissions.count == 1)
    }

    @Test func keybindsPageShowsDefaultShortcutsAfterPermission() {
        let page = Onboarding.keybindsPage()
        #expect(page.title == "You're all set")
        #expect(page.railNote.contains("Option"))
        #expect(page.status == .ready("Permission granted"))
        #expect(page.railActionTitle == nil)
        #expect(page.acknowledgmentTitle == nil)
        #expect(page.pathPrefix == "Quick start > ")
        #expect(page.pathHighlight == "Default Shortcuts")
        #expect(page.secondaryTitle == "Open Config")
        #expect(!page.secondaryEscapes)
        #expect(page.primaryTitle == "Done")
        #expect(page.primaryEscapes)
        #expect(page.infoTitle == "Customizing shortcuts")

        if case .shortcuts(let groups) = page.body {
            #expect(groups.count == 4)
            let allKeys = groups.flatMap { $0.items.map(\.keys) }
            #expect(allKeys.contains { $0.contains("Alt + ,") })
            #expect(allKeys.contains { $0.contains("Alt + .") })
            #expect(allKeys.contains { $0.contains("Alt + /") })
            #expect(!allKeys.contains { $0.contains("Alt + e") })
            #expect(allKeys.contains { $0.contains("Alt + `") && $0.contains("1..4") })
            #expect(allKeys.contains { $0.contains("Alt + `") && $0.contains("Shift + 1..4") })
            let layouts = groups.first { $0.title == "Layouts" }?.items ?? []
            #expect(layouts == [
                Onboarding.ShortcutItem(keys: "Alt + ,", description: "Tabbed"),
                Onboarding.ShortcutItem(keys: "Alt + .", description: "Toggle accordion / split"),
                Onboarding.ShortcutItem(keys: "Alt + /", description: "Tiled / toggle split"),
                Onboarding.ShortcutItem(keys: "Alt + Shift + Space", description: "Float"),
            ])
        } else {
            Issue.record("expected shortcuts body")
        }
    }

    @Test func contentViewFitsLandscapeDimensionsWithoutOverflow() {
        let onboarding = Onboarding()
        let pages = [
            Onboarding.accessibilityPage(level: .none, settingName: "System & App Protection Override", grantsPerApp: true, isStartup: true),
            Onboarding.accessibilityPage(level: .perApp, settingName: "System & App Protection Override", grantsPerApp: true, isStartup: false),
            Onboarding.accessibilityPage(level: .none, settingName: "Accessibility", grantsPerApp: false, isStartup: true),
            Onboarding.accessibilityPage(level: .none, settingName: "Device Control and Data Access", grantsPerApp: false, isStartup: true),
            Onboarding.swooshPage(),
            Onboarding.keybindsPage(),
        ]
        for page in pages {
            let view = onboarding.buildContentView(
                page: page,
                railAction: nil,
                secondaryAction: page.secondaryTitle == nil ? nil : #selector(NSObject.description),
                primaryAction: #selector(NSObject.description)
            )
            view.layoutSubtreeIfNeeded()
            let size = view.fittingSize
            #expect(size.width == 576)
            #expect(size.height >= 268)
            #expect(size.height <= 480)
        }
    }

    private func allButtons(in view: NSView) -> [NSButton] {
        var result: [NSButton] = []
        if let button = view as? NSButton { result.append(button) }
        for subview in view.subviews { result += allButtons(in: subview) }
        return result
    }
}
