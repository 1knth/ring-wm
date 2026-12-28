# Changelog

All notable changes to `ring` are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- `agent [@<slot>] borrow` command for borrowing an existing window (`[id=<window>]`) into a slot for hidden background automation with single-owner conflict protection, active-user window protection, popup restriction, and `borrowed_pids` reporting in `agent sessions`.
- `agent [@<slot>|all] done` command for slot-scoped agent teardown (cancelling in-flight launches and pending pointer/recording work, stopping active recordings, dropping synthetic focus, un-borrowing matching windows, and terminating matching launched apps with an asynchronous `SIGTERM` fallback).
- Lazy off-screen virtual display hosting for hidden agent and borrowed windows with automatic idle teardown after a 30-second grace window once no sessions, recordings, or windows remain on the virtual display.

### Changed

- Changed the default floating toggle shortcut from `Alt + Shift + Space` to `Alt + Shift + f` in starter TOML and i3 configs, docs, and the Keyboard Shortcuts guide.

### Fixed

- Preserved physical display modes, refresh rates, mirroring, and origins across virtual display creation, wake, teardown, and shutdown, waiting boundedly on shutdown for pending display restoration to settle.
- Hardened the self-updater with symlinked CLI version and bundle resolution, pre-redirect host checks with `/1knth/ring-wm/` path pinning, strict SHA-256 digest and staged bundle verification, non-`.app` staging, and session-isolated swap and rollback.

## [0.4] - 2026-12-26

### Added

- Native `~/.config/ring/ring.toml` configuration format as the default for fresh installs; existing `~/.config/ring/config` i3 files continue loading untouched.
- Horizontal AeroSpace-style Accordion layout (`layout accordion`, `layout toggle accordion tabbed`, `workspace_layout accordion`, and `accordion_padding` defaulting to `30` pt) with peeking immediate neighbors, `Alt + ,` default toggle binding, and **Layout ▸ Accordion** menu item.
- macOS 27.3+ support (live-tested on macOS 27.3.1): guided full-access onboarding, clean hidden-workspace switching, and fresh-PID restarts that keep the menu bar icon visible.
- Per-monitor workspaces (`workspace_scope = "output"`) with canonical 1-based monitor indexing, unplug/replug workspace preservation, and a one-handed `` Alt + ` `` (`mode "monitor"`) leader mode.
- Built-in GitHub Releases self-updater (`Misc ▸ Check for Updates…` and `ring update [--check]`).
- Bundled general agent skill (`skills/ring/SKILL.md` inside `ring.app`) and `ring skill [show|install|uninstall]` CLI command.
- Real-time paced 60 FPS hidden-workspace recording in `agent record` with a smooth synchronized virtual cursor and click ripple (`agent record raw` records at up to 60 FPS with no virtual cursor and instant pointer actions).
- Isolated multi-workspace agent sessions (`agent @<slot> launch`, `agent @<slot> windows`, `agent @<slot> release`, `agent release all`) and top-level session monitoring (`agent sessions`) so concurrent agents run in separate `agent-<slot>` workspaces without colliding.
- Consent-gated onboarding window with clearer setup pointers and a post-permission Keyboard Shortcuts guide (also reachable directly from `Keyboard Shortcuts…` in the Ring menu bar menu).

### Changed

- `hide_method auto` now defaults to `space` on macOS 15–27.2 to avoid menu bar tinting and auto-hide flicker (`hide_method stage` remains opt-in).
- Symmetric default layout shortcuts (`Alt + ,` accordion / tabbed, `Alt + /` tiled / toggle split, `Alt + Tab` previous workspace).
- Removed default top-level `Alt + Arrow` and `Alt + Shift + Arrow` focus/move bindings so macOS Option+Arrow word navigation and selection work normally in text fields (`Alt + h/j/k/l` and modal arrow bindings remain).
- Reorganized menu bar into native zones (`Appearance`, `Misc`, multi-monitor workspace groups and `Monitor` controls, wrapped warnings, and `Restart ring` in the main menu).
- Redesigned the experimental Window Borders panel (off by default in starter configs, fixed-height `Basic` / `Advanced` tabs, `Enable Borders` toggle, `1–4 pt` chips, 1-click accent presets, `Undo`, `Reset`, `Done`) and removed painted i3 title-bar overlays (including `tab_bars` title rows) while preserving full `ring-msg`, i3 IPC, and QuickZsh compatibility.

### Fixed

- Cross-monitor window drags, detached browser tab drags, and mouse-up drag races.
- Focused tiled windows raising cleanly over overlapping split siblings while strictly preserving split proportions and clamping overhanging minimum-width windows inside the display.
- Self-resizing apps (such as Terminal font zoom) snapping back to their tiled frame cleanly.
- Borders following window arrival immediately without waiting for a workspace switch, and hiding while an app is still unhiding.
- Menu bar extra-desktop warnings appearing only when managed windows are stranded on another desktop.
- `ring doctor` IPC diagnostics reporting live permissions, active `hide_method`, OS build, displays, and other tilers.

## [0.3] - 2026-12-24

### Fixed

- Eliminated focus flicker by keeping focused windows on their workspace Space instead of bouncing to the Dock's Space and skipping redundant Accessibility frame writes.
- Fixed native macOS full screen and browser video playback by keeping each display on its home Space and moving transitioning windows to home on demand.
- Added a lightweight crash and force-quit recovery watchdog that returns windows to each display's home Space, removes leftover Spaces, and restores native full screen after unclean exits without affecting clean stops or `ring restart`.
- Fixed taskbar minimize and unminimize for floating and tabbed windows, and prevented minimizing the focused window from jumping to another workspace.

## [0.2] - 2026-12-24

### Added

- Live `reserve` IPC command allowing status bars (such as QuickZsh 0.4.0+) to reserve screen edges without modifying user gaps, releasing space automatically when the bar closes or crashes.

### Changed

- Hid tabbed and stacked window title rows by default so containers use the full height (`tab_bars yes` restores them).

### Fixed

- Reopening `ring.app` after choosing **Stop ring** now starts `ring` again.

## [0.1] - 2026-12-24

### Added

- Initial universal (Apple silicon and Intel) macOS 15+ release of `ring`, an i3-compatible tiling window manager working with System Integrity Protection enabled.

[Unreleased]: https://github.com/1knth/ring-wm/compare/v0.4...HEAD
[0.4]: https://github.com/1knth/ring-wm/compare/v0.3...v0.4
[0.3]: https://github.com/1knth/ring-wm/releases/tag/v0.3
[0.2]: https://github.com/1knth/ring-wm/releases/tag/v0.2
[0.1]: https://github.com/1knth/ring-wm/releases/tag/v0.1
