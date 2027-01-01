// swift-tools-version:6.0
import PackageDescription

// ring, an i3-style window manager for macOS.
//
// Targets above RingPrivate in the list are pure Swift and test without a screen. RingPrivate, RingAX,
// RingInput and RingOverlay talk to macOS; their tests drive real windows and are run with `just test-live`.

let swift: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "ring",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "ring", targets: ["ring"]),
        .executable(name: "ring-msg", targets: ["ring-msg"]),
    ],
    targets: [
        // The tree and what is decided about it.
        .target(name: "RingModel", swiftSettings: swift),
        .target(name: "RingTree", dependencies: ["RingModel"], swiftSettings: swift),
        .target(name: "RingRender", dependencies: ["RingModel"], swiftSettings: swift),
        .target(name: "RingLang", dependencies: ["RingModel"], swiftSettings: swift),
        .target(name: "RingPolicy", swiftSettings: swift),
        .target(name: "RingIPC", swiftSettings: swift),
        .target(name: "RingTrace", swiftSettings: swift),

        // macOS.
        .target(
            name: "RingPrivate",
            linkerSettings: [
                .unsafeFlags(["-F/System/Library/PrivateFrameworks", "-framework", "SkyLight"]),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AppKit"),
            ]
        ),
        .target(name: "RingAX", dependencies: ["RingPolicy"], swiftSettings: swift),
        .target(name: "RingInput", dependencies: ["RingPrivate", "RingTrace"], swiftSettings: swift),
        .target(name: "RingOverlay", swiftSettings: swift),

        // The app.
        .target(
            name: "RingApp",
            dependencies: ["RingModel", "RingTree", "RingRender", "RingLang", "RingPolicy", "RingIPC",
                           "RingPrivate", "RingAX", "RingInput", "RingOverlay", "RingTrace"],
            swiftSettings: swift
        ),
        .executableTarget(name: "ring", dependencies: ["RingApp"], swiftSettings: swift),
        // `ring msg` without the app around it: plain C, so that a script's command starts in a millisecond.
        .executableTarget(name: "ring-msg"),

        // Tools for looking at the machine by hand, and the app the Accessibility tests drive.
        .executableTarget(name: "AXTestHost", swiftSettings: swift),
        .executableTarget(name: "InputProbe", dependencies: ["RingInput"], swiftSettings: swift),
        .executableTarget(name: "OverlayDemo", dependencies: ["RingOverlay"], swiftSettings: swift),

        // Tests.
        .testTarget(name: "RingModelTests", dependencies: ["RingModel"], swiftSettings: swift),
        .testTarget(name: "RingTreeTests", dependencies: ["RingTree", "RingModel"], swiftSettings: swift),
        .testTarget(name: "RingRenderTests", dependencies: ["RingRender", "RingModel"], swiftSettings: swift),
        .testTarget(name: "RingLangTests", dependencies: ["RingLang", "RingModel"], swiftSettings: swift),
        .testTarget(name: "RingPolicyTests", dependencies: ["RingPolicy"], swiftSettings: swift),
        .testTarget(name: "RingIPCTests", dependencies: ["RingIPC"], swiftSettings: swift),
        .testTarget(name: "RingAppTests", dependencies: ["RingApp"], swiftSettings: swift),
        .testTarget(name: "RingPrivateTests", dependencies: ["RingPrivate", "RingAX"], swiftSettings: swift),
        .testTarget(name: "RingAXTests", dependencies: ["RingAX", "AXTestHost"], swiftSettings: swift),
        .testTarget(name: "RingInputTests", dependencies: ["RingInput"], swiftSettings: swift),
        .testTarget(name: "RingInputLiveTests", dependencies: ["RingInput"], swiftSettings: swift),
        .testTarget(name: "RingOverlayTests", dependencies: ["RingOverlay"], swiftSettings: swift),
    ]
)
