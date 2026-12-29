# ring

A fast, i3-compatible tiling window manager for macOS 15+ that works with System Integrity Protection (SIP) enabled.

<a href="https://x.com/CloudCe1l"><img src="docs/images/x.svg" width="24" align="absmiddle" alt="X"></a> [@CloudCe1l](https://x.com/CloudCe1l)

![Animated demo of Ring running coding agents in hidden workspaces while you keep working](docs/images/ring-demo.webp)

> **Note:** macOS 15 and macOS 27.3+ have been live-tested on hardware; macOS 26 has not been tested on a real Mac yet. Issues and PRs are appreciated.

`ring` speaks i3's config language and IPC protocol, hides inactive workspaces on a native macOS Space by default (with opt-in per-workspace `stage` Spaces for sub-frame multi-window switching up to macOS 27.2), ships a pure-C `ring-msg` client for ~2 ms bar and script queries, and includes a live menu bar border customizer.

## Highlights

- **Native TOML & i3 config + IPC**: clean `~/.config/ring/ring.toml` config out of the box alongside full compatibility with existing `~/.config/ring/config` i3 files (`bindsym`, `mode`, `for_window`, `assign`, `scratchpad`, `gaps`, `smart_borders`), `i3-ipc` socket (`$RINGSOCK` / `$I3SOCK`), and event hooks.
- **Flicker-free workspace switching (macOS 15–27.3+)**: `hide_method auto` defaults to `space` on macOS 15–27.2 to avoid menu bar tinting and flicker (with opt-in `hide_method stage` for single-call per-workspace sliding), and switches to app hiding and corner parking on [macOS 27.3+](docs/usage.md#macos-273-and-later), all with System Integrity Protection enabled.
- **Per-monitor workspaces & monitor leader mode**: `workspace_scope = "output"` gives each display its own numbered workspaces (`1`–`10`, `2:1`–`2:10`, …) with canonical 1-based monitor indexing, windows that join the same-numbered workspace when a monitor is unplugged, and a one-handed `` ⌥ ` `` leader mode.
- **Built-in self-updater & diagnostics**: check and install GitHub Releases from **Misc ▸ Check for Updates…** or `ring update [--check]`, and verify live permissions, active `hide_method`, displays, and conflicting tilers with `ring doctor`.
- **Horizontal Accordion & symmetric layouts**: toggle peeking Accordion and full-width Tabbed with `⌥ ,`, or horizontal and vertical splits with `⌥ /`, with configurable `accordion_padding`.
- **Isolated `agent` workspaces, 60 FPS recording & bundled skill**: run parallel agents in `@<slot>` workspaces on a lazy off-screen virtual display with `agent borrow`, `agent record`, and `ring skill install` (see [below](#isolated-agent-workspaces)).
- **Experimental Window Borders & Window Animations**: both off by default; open **Appearance ▸ Borders (Experimental)…** to live-edit border styles and colors, or toggle **Appearance ▸ Window Animations (Experimental)** (or set `animation_duration` in `ring.toml`) for smooth display-rate spring glides with flicker-free WindowServer border tracking.
- **Built-in `join` command, `service` mode & automatic default binds**: merge windows into a neighbor's split with `⌥ ⇧ ;` then `H/J/K/L` (or `join left|right|up|down`), and automatically inherit new Ring default keybindings in `ring.toml` unless overridden or unbound with `= false`.
- **Fast C `ring-msg` client**: standalone C binary with no Swift or AppKit startup overhead (~2 ms end-to-end CLI round-trip for status bars and scripts).
- **Session persistence**: restarting `ring` (`ring restart` or `ring --replace`) restores your tiling tree, workspaces, and parked windows in place.

## Isolated agent workspaces

Give each coding agent its own `@<slot>` workspace (`agent @demo`, `agent @qa`, …) hosted on a lazy off-screen virtual display so browsers and native apps keep repainting at 60 FPS without moving your cursor. Input is scoped to launched apps or explicitly borrowed windows (`agent borrow`), with 60 FPS recording (`agent record`), full session cleanup (`agent done`), and a bundled skill for Claude Code and Codex (`ring skill install`).

![Browsing in one workspace while an agent tests a website in its own hidden workspace, captioned "Your agents work uninterrupted"](docs/images/agent-workspace.webp)

## Status bar & Workspace dock

Pair `ring` with [quickzsh](https://github.com/1knth/quickzsh) for a native macOS bar and **Workspace dock** that connects to `ring` automatically over `i3-ipc`—showing each monitor's workspaces, clickable app icons, `@agent` workspaces, and an **Arrange** menu for switching layouts and fullscreen, while keeping tiled windows clear of your bar.

![QuickZsh Workspace dock paired with ring, showing per-monitor workspaces, an @web agent workspace, and the Arrange layout menu](docs/images/workspace-dock.webp)

## Benchmarks

Measured on an **Apple M2 MacBook Air (macOS 15.7.7)** against upstream Dinky `0.31` and AeroSpace `0.21.3-Beta` (lower is faster / lighter):

| Benchmark | Ring (`5c7fb2f`) | Dinky `0.31` | AeroSpace `0.21.3` | Ring vs. others |
| --- | ---: | ---: | ---: | --- |
| **Switch workspace (6 windows, hotkey)** | **8.5 ms**\* | 80.5 ms | 46.2 ms | **9.5×** vs Dinky · **5.4×** vs AeroSpace |
| **Switch workspace (2 windows, hotkey)** | **7.5 ms**\* | 79.1 ms | 23.9 ms | **10.5×** vs Dinky · **3.2×** vs AeroSpace |
| **Status bar / CLI query** (`get_workspaces`) | **1.97 ms** | 15.7 ms | 11.4 ms | **8.0×** vs Dinky · **5.8×** vs AeroSpace |
| **Switch window focus** (hotkey) | **6.6 ms**\* | 8.6 ms | 9.4 ms | **1.3×** vs Dinky · **1.4×** vs AeroSpace |
| **Swap / move window** (settled) | **13.6 ms**\* | 22.4 ms | 27.9 ms | **1.6×** vs Dinky · **2.1×** vs AeroSpace |
| **Open new window → tiled** | 28.0 ms\* | **9.3 ms** | 48.2 ms | Dinky leads · **1.7×** vs AeroSpace |
| **Close window → reflowed** | 27.4 ms\* | **11.8 ms** | 31.2 ms | Dinky leads · **1.1×** vs AeroSpace |
| **Cold startup to tiled desktop** | 233 ms\* | **198 ms** | 326 ms | Dinky leads · **1.4×** vs AeroSpace |
| **Idle resident RAM (RSS)** | **7.3 MB** | 42.5 MB | 61.7 MB | **5.8×** vs Dinky · **8.5×** vs AeroSpace |
| **Idle memory footprint** | **12.0 MB** | 16.1 MB | 21.0 MB | **1.3×** vs Dinky · **1.8×** vs AeroSpace |
| **150-window state JSON dump** (`Release -O`) | **0.19 ms** | 3.06 ms† | 1.20 ms† | **16.3×** vs dinky/main · **6.4×** vs AeroSpace |

- **60 Hz frame budget**: a single display refresh is `16.7 ms` (`8.3 ms` at 120 Hz). `ring` completes 2-window and 6-window workspace switches inside a single frame.
- **Measurement notes**: CLI query (`1.97 ms` median over 40 runs; full `get_tree` is `2.13 ms`), idle memory (`11.97 MB` footprint / `7.27 MB` RSS, `0.00/s` package-idle wakeups), and the 150-window `Release -O` microbenchmark (`188.3 µs`) were measured live on installed `ring` (`5c7fb2f`). \*Live desktop window timings come from the M2 `stages-2` `wmbench` capture using `hide_method stage` (`0.4+` defaults to `hide_method space`, with `hide_method stage` opt-in), taken before PR #2 slimmed `ring`'s AX open/close paths, so current `main` is at least as fast on switches and faster on open/close. †150-window microbenchmark baselines use `dinky/main` (`5dfcaca`) and AeroSpace `v0.19.2-Beta` compiled in `Release -O` on Swift 6.1.2.

## Getting Started

Needs macOS 15.0 or later, on Apple silicon or Intel. Quit any other tiling window manager first.

### Install

1. Download the DMG from the [latest release](https://github.com/1knth/ring-wm/releases/latest), open it and drag **ring** into **Applications**.
2. Eject the DMG, so only one copy of `ring.app` is on your system.
3. Open ring. The release is not notarized by Apple, so macOS blocks the first launch: go to **System Settings → Privacy & Security**, click **Open Anyway** and confirm.
4. Grant **Accessibility** access when asked, in **System Settings → Privacy & Security → Accessibility** (**Device Control and Data Access** on macOS 27.0 to 27.2). On macOS 27.3 or later the setting is **System & App Protection Override**: add ring there and choose **Override System Protections**, not **Choose Apps**.

### First keys

Your windows now tile themselves. The default modifier is Option (`⌥`):

| Keys | What they do |
| --- | --- |
| `⌥ Return` | Open Terminal |
| `⌥ H` `J` `K` `L` | Focus the window to the left, below, above or right |
| `⌥ ⇧ H` `J` `K` `L` | Move the window |
| `⌥ 1` to `⌥ 0` | Switch to workspace 1 to 10 |
| `⌥ ⇧ 1` to `⌥ ⇧ 0` | Send the window to a workspace |
| `⌥ Tab` | Switch to the previous workspace |
| `⌥ ,` / `⌥ /` | Accordion / tabbed toggle, or tiled / toggle split layout |
| `` ⌥ ` `` | Enter monitor leader mode (`1`–`4`, `Tab`, `H/J/K/L`, plus `⇧` to move) |
| `⌥ ⇧ ;` | Enter service mode (`H/J/K/L` or `⌥ ⇧ H/J/K/L` to join with a neighbor, `R` to flatten, `Esc` to reload) |
| `⌥ F` | Toggle fullscreen |
| `⌥ ⇧ F` | Float or tile the window |
| `⌥ ⇧ Q` | Close the window |
| `⌥ ⇧ E` | Exit ring and put windows back where they were |

The rest are in the [usage guide](docs/usage.md#default-keybindings).

### Make it yours

On first launch, `ring` writes a starter config to `~/.config/ring/ring.toml` (existing i3-format `~/.config/ring/config` files continue to work untouched). Edit it, then press `⌥ ⇧ C` to reload. To start ring at login, add:

```toml
start_at_login = true
```

For the command line, link the bundled tools into a directory on your `PATH` and check your setup:

```sh
mkdir -p ~/.local/bin
ln -sf /Applications/ring.app/Contents/MacOS/ring ~/.local/bin/ring
ln -sf /Applications/ring.app/Contents/MacOS/ring-msg ~/.local/bin/ring-msg
ring doctor
```

To install the bundled agent skill for coding agents (`~/.agents/skills/ring`, plus `~/.claude/skills/ring` and `~/.codex/skills/ring` when present), run `ring skill install`.

### Build from source

Needs Xcode with the Swift 6 toolchain.

```sh
# Build a local arm64/native release bundle (set UNIVERSAL=1 for arm64 + x86_64)
UNIVERSAL=0 scripts/bundle.sh

# Install the app bundle (move instead of copy to avoid duplicate LaunchServices entries)
rm -rf /Applications/ring.app && mv build/ring.app /Applications/ring.app
mkdir -p ~/.local/bin
ln -sf /Applications/ring.app/Contents/MacOS/ring ~/.local/bin/ring
ln -sf /Applications/ring.app/Contents/MacOS/ring-msg ~/.local/bin/ring-msg
```

> **Tip:** To keep macOS Accessibility permissions across rebuilds, create a self-signed code-signing certificate named `Ring Local Signing` in your login keychain. `scripts/bundle.sh` automatically signs with it when present. See [docs/development.md](docs/development.md#local-code-signing-and-reinstalling) for details.

## Documentation

- **[Usage Guide](docs/usage.md):** configuration, keybindings, ring-specific directives, CLI & `ring-msg`, IPC, and troubleshooting.
- **[Changelog](CHANGELOG.md):** release history and notable changes.
- **[Development Guide](docs/development.md):** architecture, module map, building, running headless/live/soak tests, local signing, and debugging.
- **[Contributing](CONTRIBUTING.md):** code style, testing requirements, PR workflow, and macOS/SIP design rules.

## License

[MIT](LICENSE). Portions come from [Dinky](https://github.com/mikker/Dinky), also MIT.
