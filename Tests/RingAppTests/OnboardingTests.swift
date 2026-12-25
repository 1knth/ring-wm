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
            #expect(steps[1].action == "Select Override System Protections")
        } else {
            Issue.record("expected steps body")
        }
        #expect(overrideNone.callout?.title == "ring is a local app")
        #expect(overrideNone.callout?.body.contains("red warning") == true)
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
        if case .steps(let steps) = perApp.body {
            #expect(steps.count == 3)
            #expect(steps[0].action.contains("minus"))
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
        if case .steps(let steps) = macOS15.body {
            #expect(steps.count == 2)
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
        #expect(macOS270.permissions[0].name == "Device Control and Data Access (Required)")
    }

    @Test func swooshPageExplainsMacOSSpaceSwitching() {
        let page = Onboarding.swooshPage()
        #expect(page.title == "Turn off macOS Space switching?")
        #expect(page.status == nil)
        #expect(page.railActionTitle == nil)
        #expect(page.callout == nil)
        #expect(page.secondaryTitle == "Keep On")
        #expect(page.secondaryEscapes)
        #expect(page.primaryTitle == "Turn Off")
        #expect(page.permissions.count == 1)
    }

    @Test func contentViewFitsLandscapeDimensionsWithoutOverflow() {
        let onboarding = Onboarding()
        let pages = [
            Onboarding.accessibilityPage(level: .none, settingName: "System & App Protection Override", grantsPerApp: true, isStartup: true),
            Onboarding.accessibilityPage(level: .perApp, settingName: "System & App Protection Override", grantsPerApp: true, isStartup: false),
            Onboarding.accessibilityPage(level: .none, settingName: "Accessibility", grantsPerApp: false, isStartup: true),
            Onboarding.accessibilityPage(level: .none, settingName: "Device Control and Data Access", grantsPerApp: false, isStartup: true),
            Onboarding.swooshPage(),
        ]
        for page in pages {
            let view = onboarding.buildContentView(
                page: page,
                railAction: nil,
                secondaryAction: #selector(NSObject.description),
                primaryAction: #selector(NSObject.description)
            )
            view.layoutSubtreeIfNeeded()
            let size = view.fittingSize
            #expect(size.width == 576)
            #expect(size.height >= 268)
            #expect(size.height <= 480)
        }
    }
}
