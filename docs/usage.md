# Using ring

`ring` is an i3-compatible tiling window manager for macOS 15+. If you already know i3, most of the [i3 User's Guide](https://i3wm.org/docs/userguide.html) applies directly.

## Installation and permissions

1. Install `ring.app` into `/Applications/ring.app` (see [Getting Started](../README.md#getting-started) or [docs/development.md](development.md#local-code-signing-and-reinstalling)).
2. Optional: symlink the CLI binaries into your `PATH`:

   ```sh
   mkdir -p ~/.local/bin
   ln -sf /Applications/ring.app/Contents/MacOS/ring ~/.local/bin/ring
   ln -sf /Applications/ring.app/Contents/MacOS/ring-msg ~/.local/bin/ring-msg
   ```

3. Launch `/Applications/ring.app` and grant **Accessibility** access in **System Settings → Privacy & Security → Accessibility** (**Device Control and Data Access** on macOS 27.0 to 27.2).
   - On **macOS 27.3 or later** the setting is **System & App Protection Override**. Add ring there and choose **Override System Protections**. **Choose Apps** is not enough: key bindings need access to every app.
   - **Screen Recording** is only needed if you use `ring agent shot` / `ring agent record`.
4. With `ring` running, run `ring doctor` to verify permissions, config parsing, and macOS Space capabilities.

> **Important:** Keep only one copy of `ring.app` registered on your system. Duplicate `.app` copies under the same bundle identifier (`com.knth.ring`) can confuse macOS LaunchServices and break Accessibility/event-tap grants.

## Updating

`ring` includes a built-in updater backed by GitHub Releases:

- **Menu bar:** click the `ring` icon → **Misc ▸ Check for Updates…** to check for a newer release, download it, and install it in place.
- **CLI:** run `ring update --check` to see whether a newer release is available, or `ring update` to download and install it. This works both directly from `/Applications/ring.app/Contents/MacOS/ring` and through a symlinked CLI (such as `~/.local/bin/ring`), verifying release integrity before swapping the app bundle in place.

Your config stays intact across updates.

## Configuration

`ring` looks for `$XDG_CONFIG_HOME/ring/ring.toml` (default `~/.config/ring/ring.toml`) first, then falls back to an existing `$XDG_CONFIG_HOME/ring/config` (`~/.config/ring/config`, i3 format). If neither exists on first launch, `ring` writes a starter `ring.toml` automatically. Existing i3 configs continue to work untouched.

Check your config at any time without reloading:

```sh
ring -C
ring -C -c /path/to/ring.toml
```

Apply edits live:

- **Reload config:** `ring reload` (default `$mod+Shift+c`)
- **Restart in place (preserves layout):** `ring restart` (default `$mod+Shift+r`)
- **Menu bar Appearance controls:** Window borders and window move animations are experimental and off by default. Click the `ring` menu bar icon → **Appearance** → **Borders (Experimental)…** (or set `style = "pixel"` and `width = 2` under `[borders]` in `ring.toml`) to open the **Basic** / **Advanced** panel with an **Enable Borders** switch, `1–4 pt` width chips, 1-click accent presets, floating/edge/smart rules, and **Undo**, **Reset**, and **Done** controls. Toggle **Appearance** → **Window Animations (Experimental)** (or set `animation_duration = 160` in `ring.toml` / `config`) to glide moved and dropped tiled windows smoothly at your display refresh rate with flicker-free border tracking. Both controls patch your active config in place without disturbing comments or bindings.
- **Default keybinding inheritance (`ring.toml`):** Every `ring.toml` automatically unions Ring's built-in `[keys]` and `[mode.*]` defaults (resolved to your `mod`) with your own bindings so new defaults like `service` mode work immediately on updates. Override any chord normally, unbind a default key with `= false` (for example `"$mod+Shift+q" = false`), disable a default mode with `monitor = false` under `[mode]`, or opt out completely with `inherit_default_keys = false`. Legacy i3 `config` files remain strictly explicit.

### Example `ring.toml`

```toml
mod = "Alt"
floating_modifier = "$mod"
focus_follows_mouse = false
workspace_scope = "output"
trackpad_swipe = "3-finger"       # "3-finger", "4-finger", or "off"
trackpad_swipe_natural = true     # true: swipe left for next workspace, right for previous
trackpad_swipe_wrap = false       # true: wrap from last workspace to first and vice versa
accordion_padding = 30
animation_duration = 0   # try 150: milliseconds a moved window takes to glide; 0 jumps
start_at_login = true
hide_method = "auto"

[gaps]
inner = 8

[borders]
style = "none"
floating_style = "none"

[output."DELL C2422HE".reserve]
top = 34

[workspace_output]
"1" = "primary"

[keys]
"$mod+Return" = "exec open -na Terminal"
"$mod+h" = "focus left"
"$mod+comma" = "layout toggle accordion tabbed"
"$mod+slash" = "layout toggle split"
"$mod+r" = 'mode "resize"'

[mode.resize]
"h" = "resize shrink width 10 px or 10 ppt"
"Escape" = 'mode "default"'

[[rule]]
app_id = ["com.apple.systempreferences", "com.apple.calculator"]
floating = true

[[rule]]
app_id = "com.mitchellh.ghostty"
workspace = "1"
```

Plain bundle identifiers in `[[rule]]` `app_id` (such as `"com.apple.calculator"`) are automatically dot-escaped and anchored as exact matches; values containing regex operators or `^`/`$` are treated as raw regular expressions.

### Modifiers

macOS modifiers map onto i3 names as follows:

| Config name | Aliases | macOS key |
| --- | --- | --- |
| `Mod1` | `Alt`, `Option`, `Opt` | Option (`⌥`) |
| `Mod4` | `Cmd`, `Command`, `Super`, `Win` | Command (`⌘`) |
| `Shift` | - | Shift (`⇧`) |
| `Control` | `Ctrl` | Control (`⌃`) |

The default config sets `mod = "Alt"` (or `set $mod Alt` in i3 `config`).

### Default keybindings

| Shortcut | Action |
| --- | --- |
| `$mod+Return` | Open Terminal |
| `$mod+Shift+q` | Close focused window |
| `$mod+h / j / k / l` | Focus left / down / up / right |
| `$mod+Shift+h / j / k / l` | Move window left / down / up / right |
| `$mod+b` / `$mod+v` | Split horizontal / vertical |
| `$mod+f` | Toggle fullscreen |
| `$mod+comma` / `$mod+slash` | Toggle accordion / tabbed, or tiled / toggle split layout |
| `$mod+Shift+f` | Toggle floating |
| `$mod+space` | Toggle focus between tiling and floating |
| `$mod+a` | Focus parent container |
| `$mod+1` .. `$mod+0` | Switch to workspace 1–10 (on the focused monitor with `workspace_scope output`) |
| `$mod+Shift+1` .. `$mod+Shift+0` | Move container to workspace 1–10 (on its monitor with `workspace_scope output`) |
| `$mod+Tab` | Switch to the previously focused workspace (`back_and_forth`) |
| `$mod+Shift+minus` / `$mod+minus` | Move to / toggle scratchpad |
| `$mod+r` | Enter `resize` mode (`h/j/k/l` or arrows; `Enter`/`Esc` to exit) |
| `$mod+grave` (`Alt+\``) | Enter `monitor` mode (`1`–`4` focus monitor, `Shift+1`–`4` move window to monitor, `Tab` next monitor, `Shift+Tab` move workspace to next monitor, `h/j/k/l` or arrows + `Shift` for directional monitor focus/move; `Enter`/`Esc`/`$mod+grave` to exit) |
| `$mod+Shift+semicolon` (`Alt+Shift+;`) | Enter `service` mode (`h/j/k/l`, arrows, or `$mod+Shift+h/j/k/l` to `join` with a neighbor, `r` to flatten the workspace, `Esc` to reload config, `Enter`/`$mod+Shift+semicolon` to exit) |
| `$mod+Shift+c` | Reload config |
| `$mod+Shift+r` | Restart `ring` in place |
| `$mod+Shift+e` | Exit `ring` (restores windows cleanly) |

Mouse dragging: hold `floating_modifier` (default `$mod`) and drag floating windows, or drag tiled windows to swap/drop them when `tiling_drag` includes `modifier` or `titlebar`.

Trackpad swipe: swipe horizontally with 3 fingers (default `trackpad_swipe = "3-finger"`; also supports `"4-finger"` or `"off"`) to switch to the next or previous user workspace on the focused monitor, skipping internal and `agent` workspaces. Swipe direction defaults to natural (`trackpad_swipe_natural = true`: fingers left → next, right → previous) and stops at the first and last workspace (`trackpad_swipe_wrap = false`). Native macOS fullscreen Spaces keep macOS's own swipe gesture so `ring` does not switch tiled workspaces behind a fullscreen app. With macOS **Three-Finger Drag** enabled, 3 fingers stay reserved for dragging, so use `trackpad_swipe = "4-finger"` (or `"off"`). On macOS 15–27.2 (or on macOS 27.3+ whenever multiple macOS Desktops or a native fullscreen Space exist and macOS's built-in Space swipe is enabled), set **System Settings → Trackpad → More Gestures → Swipe between full-screen applications** to **Off** (or **4 fingers** when using `trackpad_swipe = "3-finger"`) so macOS does not compete with `ring`; to use `trackpad_swipe = "4-finger"`, turn macOS's Space swipe **Off** because macOS keeps 4-finger Space swipe active whenever Space swipe is enabled. You can also disable Ring's gesture with `trackpad_swipe = "off"`.

### Ring-specific config directives

In addition to standard i3 directives (`bindsym`, `bindcode`, `mode`, `gaps`, `default_border`, `default_floating_border`, `smart_borders`, `smart_gaps`, `hide_edge_borders`, `client.*`, `for_window`, `assign`, `no_focus`, `exec`, `exec_always`, `include`, `bar`, `workspace ... output`, `focus_follows_mouse`, `mouse_warping`, `workspace_auto_back_and_forth`), `ring` adds macOS-specific directives:

```conf
# Scope numbered workspaces per monitor (`output`) or share them globally (`global`, i3 default).
# In `output` scope, Monitor 1 uses `1`..`10`, Monitor 2 uses `2:1`..`2:10`, Monitor 3 uses `3:1`..`3:10`, etc.
# When a monitor is unplugged, its windows join the same-numbered workspace on Monitor 1 (`2:3` joins `3`)
# and stay there when it is plugged back in.
# Output commands (`focus output`, `move container to output`, `move workspace to output`) also accept
# 1-based monitor indices ordered primary first, then left-to-right, then top-to-bottom.
workspace_scope output

# Horizontal trackpad swipe workspace switching on the focused monitor:
#   3-finger (default), 4-finger, or off
trackpad_swipe 3-finger
# Match macOS natural direction (fingers left -> next, fingers right -> previous).
trackpad_swipe_natural yes
# Stop at the first/last user workspace on the monitor (`no`, default) or wrap around (`yes`).
trackpad_swipe_wrap no

# Horizontal peeking strip width (in points) for `layout accordion` (and `workspace_layout accordion`).
# Default is 30; set to 0 to hide peeking neighbors.
accordion_padding 30

# Experimental smooth window move glide duration in milliseconds (0-1000, default 0).
# Plain resizes, workspace switches, cross-monitor moves, and macOS Reduce Motion stay instant.
animation_duration 0

# Start ring automatically at macOS login.
start_at_login yes

# How hidden workspaces are taken off screen:
#   auto   - `space` on macOS 15–27.2 (avoids menu bar tint/flicker), falling back to app hiding + `corner` on macOS 27.3+
#   stage  - opt-in per-workspace native Spaces ("stages") for faster multi-window switches (may tint/flicker the menu bar)
#   space  - one hidden Space for all inactive workspaces
#   corner - park hidden windows at a screen corner (no private Space APIs)
# On macOS 27.3 and later every method hides fully off-workspace apps and parks remaining hidden windows at the corner; see "macOS 27.3 and later" below.
hide_method auto

# Reserve screen edges for custom status bars (e.g. SketchyBar).
# Use `*` for all displays, `primary`, or a substring of the display name.
output * reserve bottom 30
output dell reserve top 34

# Run a shell command whenever an IPC event fires:
# events: workspace, window, output, mode, binding, shutdown, tick
# Hook environment variables: RING_EVENT, RING_CHANGE, RING_WORKSPACE, RING_PREV_WORKSPACE, RING_OUTPUT
on workspace exec sketchybar --trigger ring_workspace
```

### Window rules and criteria

Use `for_window`, `assign`, and `no_focus` with regular-expression criteria. On macOS, `app_id` matches the app's bundle identifier (for example `com.apple.systempreferences`) and `class` matches the application name:

```conf
for_window [app_id="^com\.apple\.systempreferences$"] floating enable
for_window [title="Picture-in-Picture"] floating enable, sticky enable
assign [app_id="^com\.mitchellh\.ghostty$"] workspace number 1
no_focus [window_role="AXSheet"]
```

Supported criteria keys: `app_id`, `class`, `instance`, `title`, `window_role`, `window_type`, `workspace`, `id`, `con_id`, `pid`, `con_mark`, `tiling`, `floating`, `floating_from`, `tiling_from`, `urgent`, `machine`.

Find bundle IDs and window IDs of open windows with:

```sh
ring list-windows --all
```

## CLI, `ring-msg`, and IPC

### `ring` commands

```sh
ring [-c <config>] [-V]      # Start the window manager
ring --replace               # Replace a running ring, preserving layout
ring <command>               # Send an i3 command to the running ring (e.g. `ring workspace 3`)
ring doctor [-c <config>]    # Check config, Accessibility, and macOS Space support
ring update [--check]        # Check for a newer GitHub release, or download and install it
ring skill [show|install|uninstall] [--dir <path>]  # Show, install, or remove the Ring agent skill
ring -C [-c <config>]        # Validate config syntax and keybindings
ring --get-socketpath        # Print the active IPC socket path
ring --version
```

Formatted listing helpers (useful in scripts and fuzzy pickers):

```sh
ring list-workspaces [--all | --focused | --visible] [--output <name>] [--empty yes|no] [--format <format>]
ring list-windows [--all | --focused] [--workspace <name>|focused|visible]... [--output <name>] [--app-id <bundle-id>] [--scratchpad] [--format <format>]
ring list-outputs [--focused] [--format <format>]
```

### `ring-msg` (fast C IPC client)

Prefer `ring-msg` over `ring msg` inside status bars, keybinding helpers, and tight loops. `ring-msg` is a standalone C binary with no Swift or AppKit startup cost (~2 ms end-to-end):

```sh
ring-msg [-q] [-v] [-h] [-s <socket>] [-t <type>] [-m] [-r] [<message>...]

# Examples
ring-msg workspace number 2
ring-msg -t get_workspaces
ring-msg -t get_tree
ring-msg -t subscribe -m '["workspace", "window", "mode"]'
```

Supported IPC types: `command`, `get_workspaces`, `get_outputs`, `get_tree`, `get_marks`, `get_bar_config`, `get_version`, `get_binding_modes`, `get_config`, `send_tick`, `subscribe`, `get_binding_state`, `sync`.

Socket resolution order: `$RINGSOCK`, then `$I3SOCK`, then `<TMPDIR>/ring-<uid>/ipc.sock`.

### Reserving space for a bar (`reserve`)

A bar that keeps an IPC connection open can keep windows clear of itself without touching your gaps or config:

```text
reserve top 0 bottom 30
```

- It applies to every output. Sides are `top`, `right`, `bottom` and `left`, in pixels. Each `reserve` replaces the connection's previous one, sides left out are 0, and `reserve` alone clears it.
- It lasts until the connection closes. It survives `reload`; after `restart` the bar has to reconnect and send it again.
- When several bars, or `output ... reserve` in the config, ask for the same side, the largest value counts, not the sum.
- From a key binding or the config it fails with an error. `ring reserve ...` and `ring-msg reserve ...` succeed but have no lasting effect, because they disconnect as soon as they have the reply.
- Versions of `ring` without `reserve` reply `"success": false` with `"parse_error": true`.

### QuickZsh

[QuickZsh](https://github.com/1knth/quickzsh) finds and connects to `ring` by itself; neither side needs any config. Bars should reserve their space with `reserve`, not `gaps`, which overwrites your own gaps and stays behind if the bar crashes.

### Isolated agent workspaces (`agent` commands)

`ring` includes built-in `agent` commands for launching and driving apps off-screen without disturbing your active workspace or pointer. When "Displays have separate Spaces" is enabled, `ring` lazily hosts hidden agent and borrowed windows on a dedicated off-screen virtual display so all browsers and apps (including Firefox/Zen and Chromium/Electron) stay active and repaint at 60 FPS off-screen without moving your cursor. Once the last agent or borrowed session finishes (or its launched apps exit) and no windows remain on the virtual display, `ring` tears down the virtual display automatically after a 30-second idle grace window while preserving your physical displays' modes, refresh rates, mirroring, and layout. If separate Spaces are disabled, `ring` falls back to hidden Spaces or corner parking (for launched Chromium or Electron browsers, passing `--disable-backgrounding-occluded-windows --disable-renderer-backgrounding --disable-background-timer-throttling --disable-features=CalculateNativeWinOcclusion` remains recommended defense-in-depth). Input goes only to apps `agent launch` started, and to a window of your own that `[id=1234] agent [@<slot>] borrow` names, until `agent [@<slot>] release` (or `agent release all`) or `agent [@<slot>|all] done`. Input to a borrowed window is refused while you are working in another window of that app. Install the bundled agent skill for coding assistants with `ring skill install` (or inspect it with `ring skill show`):

```sh
ring-msg 'agent launch com.apple.TextEdit'
ring-msg 'agent windows'
ring-msg '[id=1234] agent borrow'
ring-msg '[id=1234] agent shot /tmp/window.png'
ring-msg '[id=1234] agent record /tmp/window.mov'
ring-msg '[id=1234] agent click 200 120'
ring-msg '[id=1234] agent type "hello"'
ring-msg '[id=1234] agent record stop'
ring-msg '[id=1234] agent record raw /tmp/window-raw.mov'
ring-msg 'agent release'
ring-msg 'agent done'
```

For concurrent agents, add a `@<slot>` prefix (1 to 48 characters of `A-Z`, `a-z`, `0-9`, `_`, or `-`) so each session gets its own `agent-<slot>` workspace instead of splitting the shared `agent` workspace, and tracks ownership under that slot when borrowing user-opened windows:

```sh
ring-msg 'agent @demo launch com.apple.Calculator'
ring-msg '[id=1234] agent @demo borrow'
ring-msg 'agent @demo windows'
ring-msg 'agent sessions'
ring-msg 'agent @demo release'
ring-msg 'agent release all'
ring-msg 'agent @demo done'
ring-msg 'agent all done'
```

`agent release` drops synthetic focus and un-borrows borrowed windows in the default `agent` slot without terminating launched apps, `agent @<slot> release` does the same for `@<slot>`, and `agent release all` (or `agent all release`) releases every active session. `agent done`, `agent @<slot> done`, and `agent all done` (or `agent done all`) perform full slot cleanup: cancelling in-flight launches and pending pointer work, stopping active recordings on matching windows, dropping synthetic focus, un-borrowing matching borrowed windows, and terminating only the apps launched in that target (never apps whose windows were borrowed). When no active sessions, recordings, or windows (including minimized windows still assigned to the display) remain on the virtual display, `ring` tears down the virtual display automatically after a 30-second idle grace window. `agent sessions` returns every active session (including borrow-only slots) with its `slot`, `workspace`, `pids`, `borrowed_pids`, `window_ids`, `borrowed_window_ids`, `recording`, and `visible` state.

`agent record <path>` writes a real-time paced up to 60 FPS QuickTime movie with a smooth virtual cursor synchronized to `click`, `move`, `drag`, and `scroll` actions. Use `agent record raw <path>` for up to 60 FPS recording without a virtual cursor or pointer glide delays.

## macOS 27.3 and later

macOS 27.3 blocks the private calls that move windows between Spaces, so `ring` keeps every workspace on one desktop, hides apps whose windows are all on hidden workspaces, and parks any remaining hidden windows (such as multi-window apps spanning visible and hidden workspaces) at the screen corner with one point showing.

- **Keep one desktop per display.** `ring` cannot show windows on other desktops. Move them onto one desktop and remove the rest in Mission Control, including any an older `ring` left behind. `ring doctor` notes extra desktops, while the menu bar warns only when managed windows are stranded on another desktop.
- **After a crash or force quit,** hidden apps stay hidden and corner-parked windows stay at the corner. Open `ring` again and switch back to their workspace (or quit `ring`) to bring them back.
- **Apps that ignore `hide()` and slow unhides:** `ring` verifies that hidden apps actually hid and falls back to corner parking for any app that refuses, and keeps focus tracking active while an app finishes unhiding from `Cmd+Tab` or the Dock.
- **Agent windows** (including newly appeared and stray unmanaged popups) are immediately hosted on the off-screen virtual display when "Displays have separate Spaces" is enabled (falling back to corner parking if disabled) and restored when you visit the agent workspace or release the session.

## Troubleshooting

- **Run diagnostics first:** `ring doctor` checks config syntax, Accessibility permission, active socket, and available SkyLight capabilities.
- **Check logs:** When launched as an app bundle, `ring` writes logs to `~/Library/Logs/ring.log` (keeping the previous log alongside it).
- **Verbose logging:** Run from a terminal with `ring -V` or set `RING_DEBUG=1` in the environment.
- **Permission broke after a rebuild:** Ensure you signed with the same certificate (`Ring Local Signing`) and have no stale duplicate `ring.app` copies registered in LaunchServices (see [docs/development.md](development.md#local-code-signing-and-reinstalling)).
- **Other tiling WMs:** Disable AeroSpace, yabai, or Amethyst while running `ring` so two managers do not fight over window frames.
