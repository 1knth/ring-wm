# Changelog

All notable changes to `ring` are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.6.2] - 2026-12-31

### Added

- Built-in horizontal trackpad swipe workspace switching on the focused monitor: 3-finger swipe works out of the box (`trackpad_swipe = "3-finger"`, `"4-finger"`, or `"off"`), with configurable direction (`trackpad_swipe_natural = true`) and edge wrapping (`trackpad_swipe_wrap = false`) in both `ring.toml` and legacy i3 `config`. Gesture listening runs on a dedicated listen-only event tap isolated from keyboard and mouse bindings (stopped when `trackpad_swipe = "off"`). Swipes follow Ring's canonical workspace order, skip internal and `agent` workspaces, leave native macOS fullscreen Spaces, vertical Mission Control swipes, and macOS Three-Finger Drag untouched, and never swallow gesture events from apps.

### Fixed

- On macOS 27.3+ and with `hide_method corner`, switching workspaces rapidly before an app finishes hiding or unhiding no longer triggers hide/unhide flicker loops or drops windows from their workspace.

## [0.6.1] - 2026-12-29

### Changed

- Updated the bundled Ring agent skill (`skills/ring/SKILL.md` and `ring skill install`) to use plain `ring agent @<slot> ...` commands instead of `$M` / `$R` shell variables so coding agent chat histories clearly show launched apps and isolated workspaces.

## [0.6] - 2026-12-29

### Added

- Experimental smooth window move animations: turn on **Appearance ▸ Window Animations (Experimental)** in the menu bar or set `animation_duration` (`0`–`1000` ms, default `0`) in `ring.toml` or legacy `config`. Moved and dropped tiled windows glide on a persistent paused `CADisplayLink` using a critically damped spring that preserves momentum across mid-flight reversals, with WindowServer border tracking (`SLSMoveWindow`) so borders stay locked to moving windows without flicker. Plain resizes, workspace switches, cross-monitor moves, and macOS Reduce Motion stay instant.
- Native `join left|right|up|down` command to merge the focused window into its neighbor's split or branch.
- Default `service` mode on `$mod+Shift+semicolon` (`⌥ ⇧ ;`): press `h/j/k/l`, arrow keys, or `$mod+Shift+h/j/k/l` to join with a neighbor, `r` to flatten the workspace, and `Escape` to reload config.
- Automatic default-bind unioning for `ring.toml`: existing `ring.toml` configs automatically inherit Ring's default keys and modes (using your configured `mod`) unless you override a chord, explicitly unbind it with `= false`, disable a mode with `mode.<name> = false`, or set `inherit_default_keys = false`.

### Fixed

- Hardened macOS 27.3+ workspace switching and app hiding: verify that hidden apps actually hid after a short grace window and fall back to corner parking when an app ignores `hide()`, keep focus tracking across slow `Cmd+Tab` / Dock unhides without re-hiding the app, immediately host new and stray unmanaged agent windows on the virtual agent display (or corner-park them when unavailable), and validate `agent launch` targets so non-`.app` paths fail cleanly instead of opening Terminal.
- Restacked borders after async window raises and window reorder events so focusing overlapping windows in the same workspace keeps the focused border on top.
- Unregistered temporary DMG `mount/ring.app` and zip `unpack/ring.app` paths and resolved `/var` symlinks before calling `lsregister -u` in the self-updater so updates leave no stale LaunchServices records.

## [0.5.1] - 2026-12-28

### Fixed

- Windows no longer get stuck on unreachable workspaces such as `2:1` after a monitor is unplugged or the lid is closed with `workspace_scope = "output"`: they join the same-numbered workspace on the monitor that is left (`2:1` joins `1`), where the usual number shortcuts reach them. Plugging a monitor back in no longer moves them again.

## [0.5] - 2026-12-28

### Added

- `agent [@<slot>] borrow` to borrow an existing window into an agent slot for hidden background automation without disturbing your other windows or closing the app.
- `agent [@<slot>|all] done` for one-command slot cleanup: stops recordings, releases borrowed windows, and quits only the apps launched in that slot.
- Lazy off-screen virtual display hosting for hidden agent and borrowed windows so browsers and apps stay active and repaint at 60 FPS off-screen, tearing down automatically after 30 seconds idle.
- Optional one-click **Install Skill** card on the onboarding shortcuts screen to install the bundled agent skill.

### Changed

- Changed the default floating toggle shortcut from `Alt + Shift + Space` to `Alt + Shift + f` in starter configs, docs, and the Keyboard Shortcuts guide.

### Fixed

- Preserved physical display resolutions, refresh rates, mirroring, and layout across virtual display setup, wake, teardown, and shutdown.
- Hardened the self-updater (`ring update` and **Check for Updates…**): fixed version and app detection when invoked through a symlinked CLI, and added stricter download, SHA-256 checksum, bundle verification, and rollback checks.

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

[0.6.2]: https://github.com/1knth/ring-wm/compare/v0.6.1...v0.6.2
[0.6.1]: https://github.com/1knth/ring-wm/compare/v0.6...v0.6.1
[0.6]: https://github.com/1knth/ring-wm/compare/v0.5.1...v0.6
[0.5.1]: https://github.com/1knth/ring-wm/compare/v0.5...v0.5.1
[0.5]: https://github.com/1knth/ring-wm/compare/v0.4...v0.5
[0.4]: https://github.com/1knth/ring-wm/compare/v0.3...v0.4
[0.3]: https://github.com/1knth/ring-wm/releases/tag/v0.3
[0.2]: https://github.com/1knth/ring-wm/releases/tag/v0.2
[0.1]: https://github.com/1knth/ring-wm/releases/tag/v0.1
