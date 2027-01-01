# Developing ring

## Prerequisites

- **macOS 15.0+** (Apple Silicon or Intel)
- **Xcode / Swift 6 toolchain** (`swift-tools-version:6.0`, compiling in Swift 5 language mode)
- Optional: [`just`](https://github.com/casey/just) for running the recipes in `Justfile`

## Architecture

`Package.swift` intentionally splits `ring` into three layers so almost all logic compiles and tests without a screen:

```text
Pure Swift Core (headless, deterministic)
├── RingModel     Container tree types, geometry, settings, border/gap models
├── RingTree      Tree mutations (manage, split, focus, move, resize, float, scratchpad, workspaces)
├── RingRender    Single-pass layout engine, border geometry, hit targets, I3JSON streaming
├── RingLang      TOML (`TomlParser`/`TomlConfigParser`) & i3 config parsers, command parser, criteria matcher, default config
├── RingPolicy    Pure decision logic: Stages (Spaces), Placement, FocusPolicy, FrameLedger, WindowClassifier
├── RingIPC       i3-ipc binary framing, Unix domain socket server/client, socket resolution
└── RingTrace     Lightweight latency instrumentation

macOS Integration (live desktop / WindowServer / AX)
├── RingPrivate   Objective-C bridge to SkyLight / CoreGraphics private APIs (probed dynamically)
├── RingAX        Accessibility client, per-app queues, frame writes, window observers
├── RingInput     CGEventTap hotkey/mouse matcher, trackpad swipes, keymap translation, secure-input detection
└── RingOverlay   Click-through border NSPanels

Application & Binaries
├── RingApp       WindowManager orchestration, AppKit lifecycle, menu bar status item, BorderCustomizer, CLI
├── ring          Main executable entry point
├── ring-msg      Standalone plain-C i3-msg compatible IPC client (~1–2 ms startup)
└── Dev tools     AXTestHost (window fixture app), InputProbe, OverlayDemo
```

### Key runtime concepts

- **Stages (`Sources/RingPolicy/Stages.swift`):** With opt-in `hide_method stage` (`auto` defaults to `space` on macOS 15–27.2 and `corner` on 27.3+), each workspace gets its own native macOS Space (`stage`). Switching workspaces slides the outgoing stage off-screen and the incoming stage on-screen in a single WindowServer operation. Each display also has a `home` Space (the Dock's user Space), a `backstage` Space (hidden tabs/scratchpad), a pre-warmed `spare` Space, and an `anchor` Space drawn last so sticky/all-Spaces panels (like Spotlight or launchers) stay visible.
- **Commit cycle (`Sources/RingApp/WM/WindowManager+Commit.swift`):** Mutations update `Tree` and schedule one coalesced `commit()`: render layout → assign/direct Spaces → move windows & write changed frames via `FrameLedger` → apply focus → update overlays → emit IPC events.
- **FrameLedger (`Sources/RingPolicy/FrameLedger.swift`):** Tracks requested vs. settled frames per window so `ring` distinguishes its own async AX writes from apps clamping sizes or users dragging windows.
- **FakeDesktop (`Tests/RingAppTests/Support/FakeDesktop.swift`):** Simulates WindowServer Spaces, async AX delays, hung apps, overlays, and mouse drags so `WindowManagerTests` exercises full end-to-end scenarios headlessly in milliseconds.

## Common commands

| Task | `just` recipe | Raw command |
| --- | --- | --- |
| Debug build | `just build` | `swift build` |
| Headless tests (fast, no screen) | `just test` | `swift test --skip RingPrivateTests --skip RingAXTests --skip RingInputLiveTests` |
| Live desktop tests | `just test-live` | `swift test --filter RingPrivateTests && swift test --filter RingAXTests && swift test --filter RingInputLiveTests` |
| Tree invariant soak test | `just soak 200` | `RING_SOAK=200 swift test --filter everyOperationKeepsTheTreeSound` |
| Run debug build attached to terminal | `just run` | `scripts/bundle.sh --debug && ./build/ring.app/Contents/MacOS/ring` |
| Build local release bundle (native arch) | - | `UNIVERSAL=0 scripts/bundle.sh` |
| Build universal release bundle | `just bundle` | `scripts/bundle.sh` |
| Build + notarize release zip | `just package 0.1` | `scripts/package-release.sh 0.1` |
| Build unnotarized universal DMG | `just dmg 0.2` | `scripts/package-dmg.sh 0.2` |

Run a single test quickly:

```sh
swift test --filter BorderCustomizerTests
swift test --filter WindowManagerTests/aWindowTheUserFloatedComesBackFloatingWhereItWas
```

### Live tests (`just test-live`)

`RingPrivateTests`, `RingAXTests`, and `RingInputLiveTests` interact with the real macOS WindowServer, Accessibility API, and event taps:

- Requires an unlocked screen.
- Requires **Accessibility** permission for your terminal app.
- Stop any running tiling window manager first (including installed `ring`) so it does not interfere with `AXTestHost` windows.

## Local code signing and reinstalling

macOS ties Accessibility and Screen Recording grants to an app's code-signing identity. Ad-hoc (`-`) builds change identity on every compile, forcing you to re-grant Accessibility every time.

1. Create a self-signed code-signing certificate named **`Ring Local Signing`** in Keychain Access (Certificate Assistant → Create a Certificate → Code Signing).
2. `scripts/bundle.sh` automatically detects `"Ring Local Signing"` in your keychain and signs `build/ring.app` and `ring-msg` with it (override with `IDENTITY="..."`).
3. When replacing `/Applications/ring.app` locally, unregister the temporary build copy from LaunchServices before deleting it so macOS only ever tracks `/Applications/ring.app`:

```sh
UNIVERSAL=0 scripts/bundle.sh
ditto -c -k --keepParent /Applications/ring.app build/ring-previous.zip
rm -rf /Applications/ring.app
ditto build/ring.app /Applications/ring.app
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$PWD/build/ring.app"
rm -rf build/ring.app
/Applications/ring.app/Contents/MacOS/ring-msg restart
```

Once verified running (`ps -eo pid,lstart,command | grep ring.app` and `tail ~/Library/Logs/ring.log`), remove `build/ring-previous.zip`. Verify only one bundle is registered:

```sh
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -dump \
  | grep -B12 "identifier: *com\.knth\.ring" | grep "^path:"
```

## Debugging and profiling

- **Verbose logs:** run `./build/ring.app/Contents/MacOS/ring -V` or set `RING_DEBUG=1`. Detached app launches log to `~/Library/Logs/ring.log`.
- **Commit/input tracing:** set `RING_TRACE=1` to write per-stage timings (`tap`, `binding`, `command`, `render`, `place`, `focus`, `draw`, `events`) to stderr.
- **Interactive dev tools:**
  - `swift run InputProbe`: inspect raw `CGEventTap` keycodes, modifiers, and mouse events.
  - `swift run OverlayDemo`: inspect border rendering standalone.
  - `swift run AXTestHost`: lightweight Cocoa window fixture used by `RingAXTests` and desktop benchmarks.

## Release packaging

`scripts/package-release.sh X.Y[.Z]` builds a universal (`arm64` + `x86_64`) binary, verifies architectures with `scripts/check-universal.sh`, signs with a `Developer ID Application` certificate (`--options runtime --timestamp`), notarizes via `xcrun notarytool` (`NOTARYTOOL_PROFILE`), staples, and outputs `dist/ring.app.zip`.
