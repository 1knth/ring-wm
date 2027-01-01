import Foundation

enum AgentSkill {
    struct CLIError: Error, Equatable, CustomStringConvertible {
        let description: String
    }

    enum Action: Equatable {
        case show
        case install(dir: String?)
        case uninstall(dir: String?)
        case help
    }

    static let usage = "Usage: ring skill [show|install|uninstall] [--dir <path>]"

    static func load() -> String {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("SKILL.md"),
           let text = try? String(contentsOf: url, encoding: .utf8),
           !text.isEmpty {
            return text
        }
        return content
    }

    static func targetDirectories(
        home: String = NSHomeDirectory(),
        customDir: String? = nil,
        fileManager: FileManager = .default
    ) -> [String] {
        if let customDir {
            return [(ConfigLoader.absolute(customDir, home: home) as NSString).appendingPathComponent("ring")]
        }
        var directories = [(home as NSString).appendingPathComponent(".agents/skills/ring")]
        for parent in [".claude", ".codex"] {
            var isDirectory: ObjCBool = false
            let parentPath = (home as NSString).appendingPathComponent(parent)
            if fileManager.fileExists(atPath: parentPath, isDirectory: &isDirectory), isDirectory.boolValue {
                directories.append((parentPath as NSString).appendingPathComponent("skills/ring"))
            }
        }
        return directories
    }

    private static func isSymbolicLink(atPath path: String, fileManager: FileManager) -> Bool {
        (try? fileManager.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    static func isInstalled(
        home: String = NSHomeDirectory(),
        customDir: String? = nil,
        fileManager: FileManager = .default
    ) -> Bool {
        targetDirectories(home: home, customDir: customDir, fileManager: fileManager).allSatisfy { directory in
            var isDirectory: ObjCBool = false
            let path = (directory as NSString).appendingPathComponent("SKILL.md")
            return fileManager.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
        }
    }

    static func install(
        home: String = NSHomeDirectory(),
        customDir: String? = nil,
        fileManager: FileManager = .default
    ) throws -> [String] {
        let skill = load()
        var installed: [String] = []
        for directory in targetDirectories(home: home, customDir: customDir, fileManager: fileManager) {
            if isSymbolicLink(atPath: directory, fileManager: fileManager) {
                try fileManager.removeItem(atPath: directory)
            }
            try fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true)
            let destination = (directory as NSString).appendingPathComponent("SKILL.md")
            try skill.write(toFile: destination, atomically: true, encoding: .utf8)
            installed.append(destination)
        }
        return installed
    }

    static func uninstall(
        home: String = NSHomeDirectory(),
        customDir: String? = nil,
        fileManager: FileManager = .default
    ) throws -> [String] {
        var removed: [String] = []
        for directory in targetDirectories(home: home, customDir: customDir, fileManager: fileManager) {
            if isSymbolicLink(atPath: directory, fileManager: fileManager) {
                try fileManager.removeItem(atPath: directory)
                removed.append(directory)
                continue
            }
            let destination = (directory as NSString).appendingPathComponent("SKILL.md")
            guard fileManager.fileExists(atPath: destination) else { continue }
            try fileManager.removeItem(atPath: destination)
            removed.append(destination)
            if (try? fileManager.contentsOfDirectory(atPath: directory))?.isEmpty == true {
                try? fileManager.removeItem(atPath: directory)
            }
        }
        return removed
    }

    static func parse(_ arguments: [String]) throws -> Action {
        guard let subcommand = arguments.first else { return .show }
        let rest = Array(arguments.dropFirst())
        switch subcommand {
        case "-h", "--help", "help":
            guard rest.isEmpty else {
                throw CLIError(description: "unexpected argument \(rest.joined(separator: " "))")
            }
            return .help
        case "show":
            guard rest.isEmpty else {
                throw CLIError(description: "unexpected argument \(rest.joined(separator: " "))")
            }
            return .show
        case "install":
            return .install(dir: try parseDirOption(rest))
        case "uninstall":
            return .uninstall(dir: try parseDirOption(rest))
        default:
            throw CLIError(description: "unknown subcommand \(subcommand)")
        }
    }

    private static func parseDirOption(_ arguments: [String]) throws -> String? {
        if arguments.isEmpty { return nil }
        if arguments.count == 2, arguments[0] == "--dir", !arguments[1].isEmpty {
            return arguments[1]
        }
        if arguments == ["--dir"] || arguments == ["--dir", ""] {
            throw CLIError(description: "--dir requires a path")
        }
        throw CLIError(description: "unknown option \(arguments.joined(separator: " "))")
    }

    static func runCLI(
        arguments: [String],
        home: String = NSHomeDirectory(),
        fileManager: FileManager = .default,
        write: (String) -> Void = { print($0) },
        writeError: (String) -> Void = { FileHandle.standardError.write(Data("\($0)\n".utf8)) }
    ) -> Int32 {
        let action: Action
        do {
            action = try parse(arguments)
        } catch {
            writeError("ring skill: \(error)\n\(usage)")
            return 1
        }
        do {
            switch action {
            case .help:
                write(usage)
            case .show:
                let text = load()
                write(text.hasSuffix("\n") ? String(text.dropLast()) : text)
            case .install(let dir):
                for path in try install(home: home, customDir: dir, fileManager: fileManager) {
                    write(path)
                }
            case .uninstall(let dir):
                let paths = try uninstall(home: home, customDir: dir, fileManager: fileManager)
                if paths.isEmpty {
                    write("no ring skill installed")
                } else {
                    for path in paths { write(path) }
                }
            }
            return 0
        } catch {
            writeError("ring skill: \(error.localizedDescription)")
            return 1
        }
    }

    static let content = #"""
---
name: ring
description: Control and configure Ring (macOS tiling window manager) via ring, ring-msg, ring.toml / i3 config, ring doctor, and Ring's hidden agent workspace (launch, screenshot, click, type, key, scroll, drag, record) without moving the user's pointer, focus, or visible workspace.
---

# Ring (macOS tiling window manager)

Ring is an i3-compatible tiling window manager for macOS 15+. It exposes an i3-compatible IPC socket via `ring` / `ring-msg` and includes hidden `agent` workspaces so agents can launch, inspect, and drive macOS apps without moving the user's pointer, focus, or visible workspace.

## CLI paths & safety

`ring` and `ring-msg` live inside the app bundle (add symlinks to `~/.local/bin` or invoke the bundle path if not on `PATH`):

```sh
ring        # /Applications/ring.app/Contents/MacOS/ring
ring-msg    # /Applications/ring.app/Contents/MacOS/ring-msg (~2 ms C client for scripts/bars)
```

- Use plain `ring agent @<slot> ...` commands in the shell so sessions clearly show each launched workspace.
- Quote everything after `ring` when a command includes ` -- `, `[id=…]`, quotes, `,`, or `;` (unquoted `ring` consumes ` -- ` and the launch fails).
- If `ring` reports `ring is not running`, stop and tell the user. Do not start, restart, or quit Ring unless the user asked.
- Never run `tccutil` while Ring is running: modifying Ring's Accessibility or event-tap grants mid-run can freeze input.

## Inspecting & controlling windows, workspaces, and monitors

Inspect state, diagnostics, updates, and skill management:

```sh
ring msg -t get_version
ring msg -t get_outputs
ring msg -t get_workspaces
ring msg -t get_tree
ring list-windows --all
ring doctor
ring update --check
ring update
ring skill show
ring skill install
ring skill uninstall
```

Common commands:

```sh
ring workspace 3
ring focus left
ring move right
ring join left
ring layout tabbed
ring layout accordion
ring layout toggle accordion tabbed
ring layout toggle split
ring floating toggle
ring fullscreen toggle
ring reload
ring restart
```

Target specific windows with criteria (`id`, `app_id`, `class`, `title`, `pid`, `workspace`, `con_mark`):

```sh
ring '[app_id="com.apple.Terminal"] focus'
ring '[id=1234] move container to workspace 2'
```

Per-monitor workspaces (`workspace_scope = "output"`): Monitor 1 uses `1`..`10`, Monitor 2 uses `2:1`..`2:10`, Monitor 3 uses `3:1`..`3:10`, and so on. Monitors are indexed 1-based (primary first, then left-to-right, top-to-bottom). When a monitor is unplugged, its windows join the same-numbered workspace on Monitor 1 (`2:3` joins `3`) and stay there when it is plugged back in:

```sh
ring focus output 2
ring move container to output 2
ring move workspace to output next
```

## Configuration

- Default config path for new installs: `~/.config/ring/ring.toml` (or `$XDG_CONFIG_HOME/ring/ring.toml`).
- Legacy i3-format `~/.config/ring/config` continues to work untouched when present.
- Always validate before reloading:

```sh
ring -C && ring reload
```

Key `ring.toml` options and sections:

- `mod = "Alt"`: default modifier (`Alt`/`Option`/`Mod1`, `Cmd`/`Super`/`Mod4`, `Ctrl`, `Shift`) referenced as `$mod` in bindings
- `start_at_login = true`: launch Ring automatically at macOS login
- `workspace_scope = "output"` (`"output"` for per-monitor workspaces, `"global"` for shared i3-style workspaces)
- `trackpad_swipe = "3-finger"` (`"3-finger"`, `"4-finger"`, or `"off"` for horizontal trackpad workspace switching on the focused monitor; also `trackpad_swipe_natural = true` and `trackpad_swipe_wrap = false`; use `"4-finger"` with macOS Three-Finger Drag)
- `accordion_padding = 30`: peeking strip width in points for `layout accordion` (`0` disables peeking)
- `animation_duration = 0`: experimental smooth glide duration in ms (`0`–`1000`; `0` jumps; also toggleable via **Appearance ▸ Window Animations (Experimental)**)
- `inherit_default_keys = true`: union Ring's built-in `[keys]` and `[mode.*]` defaults into `ring.toml` (override any key, unbind a key with `= false`, or disable a default mode with `mode.<name> = false`)
- `hide_method = "auto"` (`auto` uses `space` on macOS 15–27.2 and falls back to `corner` + app hiding on macOS 27.3+; `stage`, `space`, and `corner` can also be set explicitly)
- `[gaps]`: `inner`, `outer`, `top`, `right`, `bottom`, `left`
- `[borders]`: experimental, off by default (`style = "none"`, `floating_style = "none"`; enable with `style = "pixel"` and `width = 2`)
- `[output.<name>.reserve]`: reserve `top`/`right`/`bottom`/`left` pixels for status bars (`"*"`, `"primary"`, or a display name substring)
- `[workspace_output]`: pin workspaces to displays (e.g. `"1" = "primary"`)
- `[[rule]]`: match windows by `app_id`, `class`, `title`, `window_role`, or `window_type` to set `floating`, `workspace`, `output`, `border`, or `command`
- `[keys]`: default mode keybindings (e.g. `"$mod+h" = "focus left"`)
- `[mode.<name>]`: modal bindings (e.g. `[mode.resize]`, `[mode.monitor]`, `[mode.service]` on `$mod+Shift+semicolon` with `join`)

## Hidden `agent` workspace (computer use)

Ring holds Accessibility and Screen Recording permissions, so use Ring `agent` commands instead of AppleScript, System Events, `cliclick`, `CGEvent` scripts, or `screencapture`. Apps started with `agent launch` open on a hidden `agent` workspace while the user's pointer, front app, and visible workspace stay unchanged. Ring lazily hosts hidden agent and borrowed windows on a dedicated off-screen virtual display so all browsers and apps (including Firefox/Zen and Chromium/Electron) stay active and repaint at 60 FPS off-screen without moving your cursor, and tears down that virtual display automatically after a 30-second idle grace window once the last session finishes and its windows clear the display.

### Core loop

```sh
ring agent @<slot> launch Calculator
ring "agent @<slot> launch Chromium -- --user-data-dir=/tmp/ring-agent/profile --no-first-run https://example.com"
ring agent @<slot> windows
ring agent sessions
ring '[id=1234] agent @<slot> borrow'
ring '[id=1234] agent shot /tmp/agent-1.png'
ring '[id=1234] agent click 200 150'
ring '[id=1234] agent click 200 150 right'
ring '[id=1234] agent click 200 150 double'
ring '[id=1234] agent type "hello, world"'
ring '[id=1234] agent key Return'
ring '[id=1234] agent key cmd+shift+p'
ring '[id=1234] agent scroll 300 400 down 5'
ring '[id=1234] agent drag 30 96 200 96'
ring '[id=1234] agent shot native /tmp/agent-final.png'
ring '[id=1234] agent record /tmp/agent.mov'
ring '[id=1234] agent record raw /tmp/agent-raw.mov'
ring '[id=1234] agent record stop'
ring agent @<slot> release
ring agent @<slot> done
ring agent all done
```

### Practical rules

- **Name a short descriptive `@<slot>`:** pass a slot tied to your task (such as `@web`, `@qa`, or `@demo`; 1 to 48 characters of `A-Z`, `a-z`, `0-9`, `_`, or `-`) to `agent @<slot> launch`, `agent @<slot> borrow`, `agent @<slot> windows`, `agent @<slot> release`, and `agent @<slot> done`. Each slot isolates its apps on its own `agent-<slot>` workspace so concurrent agents never collide or split screen space, and a coordinator can inspect all active sessions (`slot`, `workspace`, `pids`, `borrowed_pids`, `window_ids`, `borrowed_window_ids`, `recording`, `visible`) with `ring agent sessions`.
- **Always launch via `agent [@<slot>] launch <app> [-- <args>]`**, passing an app name, bundle ID, or `.app` path (never `open` or a bare executable). Ring isolates only apps it launched; reuse one instance instead of relaunching in a loop.
- **Borrowing a user-opened window:** if an app is already running (such as a single-instance browser), `agent launch` reports the handover and tells you to borrow a specific window with `[id=<w>] agent [@<slot>] borrow` instead. Only borrow a window the user agreed to share. One slot owns a borrowed window at a time, input is refused while the user works in another window of that app, and `agent [@<slot>] release` releases it when done (never terminate the user's app).
- **Check `agent @<slot> windows` or `agent windows [pid]`** after launch to confirm every window reports `"visible": false`. Dialogs, sheets, dropdowns, and menus are separate windows (`level > 0`) with their own window IDs and local coordinates. Always target a single window with `[id=<w>]`.
- **Browsers and Electron apps:** Ring's off-screen virtual display keeps all browsers and apps (including Firefox/Zen and Chromium/Electron) active and repainting at 60 FPS off-screen without moving your cursor. For launched Chromium or Electron browsers, always pass a throwaway `--user-data-dir=/tmp/...` profile so you never touch the user's live profile, and keep `--disable-backgrounding-occluded-windows --disable-renderer-backgrounding --disable-background-timer-throttling --disable-features=CalculateNativeWinOcclusion` as recommended defense-in-depth (especially if "Displays have separate Spaces" is off and Ring falls back to hidden Spaces or corner parking).
- **Resize hidden windows** if needed with `ring '[id=<w>] floating enable'` then `ring '[id=<w>] resize set <width> <height>'`.
- **Key syntax:** modifiers first, joined with `+`, key last (`cmd+shift+p`, `alt+Tab`, `ctrl+alt+k`). Modifiers: `cmd` (`command`, `super`, `Mod4`), `ctrl`, `alt` (`option`), `shift`. Key names match `bindsym` (`Return`, `Escape`, `Tab`, `space`, `BackSpace`, `Delete`, `Left`, `Right`, `Up`, `Down`, `slash`, `comma`, `period`, `minus`, `equal`, or the character itself). Because `,` and `;` terminate a Ring command, use named keys (`cmd+comma`) or quote the argument (`ring 'agent key "cmd+,"'`, `ring 'agent launch "MyApp -- --disable-features=A,B"'`).
- **Click before `type`:** `agent type` sends characters to whichever control has keyboard focus inside the window; use `agent key` for keybindings or when the app listens for key-up events.
- **AppKit menus:** clicking an item directly in an AppKit menu closes it without selecting; right-click, then immediately send `agent key Down` and `agent key Return` to the main window in the same shell call.
- **Two screenshot modes:**
  - `agent shot /tmp/out.png` renders at 1 pixel per point; use these exact pixel coordinates for `click`, `scroll`, and `drag` without rescaling.
  - `agent shot native /tmp/out@2x.png` captures full display resolution; use it for visual inspection and evidence, never for click coordinates.
  - `shot` and `record` also work on windows you did not launch (`ring "agent windows <pid>"` then `ring '[id=<w>] agent shot native /tmp/out.png'`). If `shot` fails with a Screen Recording error, ask the user to grant Screen Recording to Ring in System Settings.
- **Two recording modes:**
  - `agent record /tmp/out.mov` records at up to 60 FPS (real-time paced) with a smooth virtual cursor synchronized to `click`, `move`, `drag`, and `scroll` (clicks wait for the cursor to arrive and land before firing).
  - `agent record raw /tmp/out.mov` records at up to 60 FPS (real-time paced) with no virtual cursor and instant pointer actions.
- **Save files under `/tmp`** with absolute paths so macOS does not prompt for Desktop/Documents/Downloads access on Ring's behalf.
- **Clean up when done:** run `ring agent @<slot> done` (or `ring agent done` for the default slot, or `ring agent all done` to finish every session) to cancel pending pointer work, stop active recordings, release borrowed windows, and terminate only the PIDs launched in that slot (leaving borrowed user apps running). Use `ring agent @<slot> release` (or `ring agent release all`) if you want to un-borrow windows and drop synthetic focus without terminating launched apps. Ring automatically tears down the virtual display after a 30-second idle grace window once the last session finishes (or its launched apps exit) and no windows remain on it. Delete temporary profiles, screenshots, and recordings in `/tmp`.

### Explicit limits & reporting

- **No desktop-wide hotkeys or global monitors:** agent input is delivered to one process; `NSEvent` global monitors, event taps, and global shortcuts never see it.
- **No hover:** `agent move` exists, but apps ignore synthetic hover (no tooltips or hover menus); click instead.
- **No input to unapproved user apps:** Ring refuses input to any app not started via `agent launch`, unless the target window was explicitly borrowed with `[id=<w>] agent [@<slot>] borrow`.
- **Hidden browser painting:** with "Displays have separate Spaces" enabled (macOS default), Ring's off-screen virtual display keeps hidden agent and borrowed browsers repainting at 60 FPS off-screen. Only if separate Spaces are disabled and Ring falls back to hidden Spaces or corner parking may a browser pause painting while hidden.
- **macOS 27.3+:** Ring hosts hidden agent, borrowed, and stray unmanaged agent popup windows on the off-screen virtual display when separate Spaces are enabled (falling back to corner parking if disabled), verifies app hiding with corner-park fallback, and validates `agent launch` app bundle targets.
- **`"success": true` only means the event was sent**, not that the UI responded. Wait briefly and verify every important step with a screenshot or app state check (e.g. `agent windows` title or CDP).
- **Report synthetic input honestly:** describe actions as synthetic input sent to a hidden window (never as physical user input), and state any behavior that hidden-window automation could not verify.

"""#
}
