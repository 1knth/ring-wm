public let defaultTomlConfig = #"""
# ring configuration (~/.config/ring/ring.toml)
# Existing i3-style ~/.config/ring/config files continue to work untouched.
# Modifiers: Alt (Option / Mod1), Cmd (Command / Mod4), Shift, Ctrl.

mod = "Alt"
floating_modifier = "$mod"
focus_follows_mouse = false

# Keep workspaces scoped per monitor (Monitor 1: 1..10, Monitor 2: 2:1..2:10, ...).
workspace_scope = "output"

# Horizontal trackpad swipe switches workspaces on the focused monitor ("3-finger", "4-finger", or "off").
# trackpad_swipe = "3-finger"
# trackpad_swipe_natural = true
# trackpad_swipe_wrap = false

[gaps]
inner = 8

# Window borders are experimental and off by default (e.g. style = "pixel", width = 2).
[borders]
style = "none"
floating_style = "none"

[keys]
# Terminal & window lifecycle
"$mod+Return" = "exec open -na Terminal"
"$mod+Shift+q" = "kill"

# Focus windows
"$mod+h" = "focus left"
"$mod+j" = "focus down"
"$mod+k" = "focus up"
"$mod+l" = "focus right"

# Move windows
"$mod+Shift+h" = "move left"
"$mod+Shift+j" = "move down"
"$mod+Shift+k" = "move up"
"$mod+Shift+l" = "move right"

# Splits & layouts
"$mod+b" = "split h"
"$mod+v" = "split v"
"$mod+f" = "fullscreen toggle"
"$mod+comma" = "layout toggle accordion tabbed"
"$mod+slash" = "layout toggle split"
"$mod+Shift+f" = "floating toggle"
"$mod+space" = "focus mode_toggle"
"$mod+a" = "focus parent"

# Workspaces
"$mod+1" = "workspace number 1"
"$mod+2" = "workspace number 2"
"$mod+3" = "workspace number 3"
"$mod+4" = "workspace number 4"
"$mod+5" = "workspace number 5"
"$mod+6" = "workspace number 6"
"$mod+7" = "workspace number 7"
"$mod+8" = "workspace number 8"
"$mod+9" = "workspace number 9"
"$mod+0" = "workspace number 10"
"$mod+Tab" = "workspace back_and_forth"

# Move container to workspace
"$mod+Shift+1" = "move container to workspace number 1"
"$mod+Shift+2" = "move container to workspace number 2"
"$mod+Shift+3" = "move container to workspace number 3"
"$mod+Shift+4" = "move container to workspace number 4"
"$mod+Shift+5" = "move container to workspace number 5"
"$mod+Shift+6" = "move container to workspace number 6"
"$mod+Shift+7" = "move container to workspace number 7"
"$mod+Shift+8" = "move container to workspace number 8"
"$mod+Shift+9" = "move container to workspace number 9"
"$mod+Shift+0" = "move container to workspace number 10"

# Scratchpad
"$mod+Shift+minus" = "move scratchpad"
"$mod+minus" = "scratchpad show"

# Modes & ring lifecycle
"$mod+r" = 'mode "resize"'
"$mod+grave" = 'mode "monitor"'
"$mod+Shift+semicolon" = 'mode "service"'
"$mod+Shift+c" = "reload"
"$mod+Shift+r" = "restart"
"$mod+Shift+e" = "exit"

[mode.resize]
"h" = "resize shrink width 10 px or 10 ppt"
"j" = "resize grow height 10 px or 10 ppt"
"k" = "resize shrink height 10 px or 10 ppt"
"l" = "resize grow width 10 px or 10 ppt"
"Left" = "resize shrink width 10 px or 10 ppt"
"Down" = "resize grow height 10 px or 10 ppt"
"Up" = "resize shrink height 10 px or 10 ppt"
"Right" = "resize grow width 10 px or 10 ppt"
"Return" = 'mode "default"'
"Escape" = 'mode "default"'
"$mod+r" = 'mode "default"'

# One-handed monitor leader mode ($mod+grave)
[mode.monitor]
"1" = ["focus output 1", 'mode "default"']
"2" = ["focus output 2", 'mode "default"']
"3" = ["focus output 3", 'mode "default"']
"4" = ["focus output 4", 'mode "default"']

"Shift+1" = ["move container to output 1", 'mode "default"']
"Shift+2" = ["move container to output 2", 'mode "default"']
"Shift+3" = ["move container to output 3", 'mode "default"']
"Shift+4" = ["move container to output 4", 'mode "default"']

"Tab" = ["focus output next", 'mode "default"']
"Shift+Tab" = ["move workspace to output next", 'mode "default"']

"h" = ["focus output left", 'mode "default"']
"j" = ["focus output down", 'mode "default"']
"k" = ["focus output up", 'mode "default"']
"l" = ["focus output right", 'mode "default"']
"Left" = ["focus output left", 'mode "default"']
"Down" = ["focus output down", 'mode "default"']
"Up" = ["focus output up", 'mode "default"']
"Right" = ["focus output right", 'mode "default"']

"Shift+h" = ["move container to output left", 'mode "default"']
"Shift+j" = ["move container to output down", 'mode "default"']
"Shift+k" = ["move container to output up", 'mode "default"']
"Shift+l" = ["move container to output right", 'mode "default"']
"Shift+Left" = ["move container to output left", 'mode "default"']
"Shift+Down" = ["move container to output down", 'mode "default"']
"Shift+Up" = ["move container to output up", 'mode "default"']
"Shift+Right" = ["move container to output right", 'mode "default"']

"Return" = 'mode "default"'
"Escape" = 'mode "default"'
"$mod+grave" = 'mode "default"'

[mode.service]
"h" = ["join left", 'mode "default"']
"j" = ["join down", 'mode "default"']
"k" = ["join up", 'mode "default"']
"l" = ["join right", 'mode "default"']
"Left" = ["join left", 'mode "default"']
"Down" = ["join down", 'mode "default"']
"Up" = ["join up", 'mode "default"']
"Right" = ["join right", 'mode "default"']
"$mod+Shift+h" = ["join left", 'mode "default"']
"$mod+Shift+j" = ["join down", 'mode "default"']
"$mod+Shift+k" = ["join up", 'mode "default"']
"$mod+Shift+l" = ["join right", 'mode "default"']
"r" = ["[workspace=__focused__ tiling] move container to workspace flatten", '[workspace="^flatten$"] move container to workspace current', 'mode "default"']
"Escape" = ["reload", 'mode "default"']
"Return" = 'mode "default"'
"$mod+Shift+semicolon" = 'mode "default"'

# Float utility apps that do not resize well, by bundle identifier.
[[rule]]
app_id = [
    "com.apple.systempreferences",
    "com.apple.calculator",
    "com.apple.archiveutility",
    "com.apple.installer",
    "com.apple.DigitalColorMeter",
    "com.apple.print.PrinterProxy",
]
floating = true
"""#

public let defaultConfig = #"""
# This is ring's config file. ring reads standard i3 configs as well, so the i3
# User's Guide applies: https://i3wm.org/docs/userguide.html
#
# Modifiers: Alt (Option / Mod1), Cmd (Command / Mod4), Shift, and Ctrl all work.

set $mod Alt

# Use Mouse+$mod to drag floating windows to their wanted position.
floating_modifier $mod

# Gaps. Window borders are experimental and off by default (e.g. `default_border pixel 2`).
default_border none
default_floating_border none
gaps inner 8

# Focus does not follow the mouse, as elsewhere on macOS.
focus_follows_mouse no

# Keep workspaces scoped per monitor (Monitor 1: 1..10, Monitor 2: 2:1..2:10, ...).
workspace_scope output

# Horizontal trackpad swipe switches workspaces on the focused monitor (`3-finger`, `4-finger`, or `off`).
# trackpad_swipe 3-finger
# trackpad_swipe_natural yes
# trackpad_swipe_wrap no

# start a terminal
bindsym $mod+Return exec open -na Terminal

# kill focused window
bindsym $mod+Shift+q kill

# change focus
bindsym $mod+h focus left
bindsym $mod+j focus down
bindsym $mod+k focus up
bindsym $mod+l focus right

# move focused window
bindsym $mod+Shift+h move left
bindsym $mod+Shift+j move down
bindsym $mod+Shift+k move up
bindsym $mod+Shift+l move right

# split in horizontal orientation
bindsym $mod+b split h

# split in vertical orientation
bindsym $mod+v split v

# enter fullscreen mode for the focused container
bindsym $mod+f fullscreen toggle

# change container layout (accordion/tabbed or tiled splits)
bindsym $mod+comma layout toggle accordion tabbed
bindsym $mod+slash layout toggle split

# toggle tiling / floating
bindsym $mod+Shift+f floating toggle

# change focus between tiling / floating windows
bindsym $mod+space focus mode_toggle

# focus the parent container
bindsym $mod+a focus parent

# Define names for default workspaces for which we configure key bindings later on.
# We use variables to avoid repeating the names in multiple places.
set $ws1 "1"
set $ws2 "2"
set $ws3 "3"
set $ws4 "4"
set $ws5 "5"
set $ws6 "6"
set $ws7 "7"
set $ws8 "8"
set $ws9 "9"
set $ws10 "10"

# switch to workspace
bindsym $mod+1 workspace number $ws1
bindsym $mod+2 workspace number $ws2
bindsym $mod+3 workspace number $ws3
bindsym $mod+4 workspace number $ws4
bindsym $mod+5 workspace number $ws5
bindsym $mod+6 workspace number $ws6
bindsym $mod+7 workspace number $ws7
bindsym $mod+8 workspace number $ws8
bindsym $mod+9 workspace number $ws9
bindsym $mod+0 workspace number $ws10
bindsym $mod+Tab workspace back_and_forth

# move focused container to workspace
bindsym $mod+Shift+1 move container to workspace number $ws1
bindsym $mod+Shift+2 move container to workspace number $ws2
bindsym $mod+Shift+3 move container to workspace number $ws3
bindsym $mod+Shift+4 move container to workspace number $ws4
bindsym $mod+Shift+5 move container to workspace number $ws5
bindsym $mod+Shift+6 move container to workspace number $ws6
bindsym $mod+Shift+7 move container to workspace number $ws7
bindsym $mod+Shift+8 move container to workspace number $ws8
bindsym $mod+Shift+9 move container to workspace number $ws9
bindsym $mod+Shift+0 move container to workspace number $ws10

# move the focused window to the scratchpad, and show or hide it
bindsym $mod+Shift+minus move scratchpad
bindsym $mod+minus scratchpad show

# reload the configuration file
bindsym $mod+Shift+c reload
# restart ring inplace (preserves your layout/session)
bindsym $mod+Shift+r restart
# exit ring (windows go back to where they were)
bindsym $mod+Shift+e exit

# resize window (you can also use the mouse for that)
mode "resize" {
        # These bindings trigger as soon as you enter the resize mode

        # Pressing left will shrink the window's width.
        # Pressing right will grow the window's width.
        # Pressing up will shrink the window's height.
        # Pressing down will grow the window's height.
        bindsym h resize shrink width 10 px or 10 ppt
        bindsym j resize grow height 10 px or 10 ppt
        bindsym k resize shrink height 10 px or 10 ppt
        bindsym l resize grow width 10 px or 10 ppt

        # same bindings, but for the arrow keys
        bindsym Left resize shrink width 10 px or 10 ppt
        bindsym Down resize grow height 10 px or 10 ppt
        bindsym Up resize shrink height 10 px or 10 ppt
        bindsym Right resize grow width 10 px or 10 ppt

        # back to normal: Enter or Escape or $mod+r
        bindsym Return mode "default"
        bindsym Escape mode "default"
        bindsym $mod+r mode "default"
}

bindsym $mod+r mode "resize"

# monitor leader mode (one-handed via $mod+grave)
mode "monitor" {
        bindsym 1 focus output 1, mode "default"
        bindsym 2 focus output 2, mode "default"
        bindsym 3 focus output 3, mode "default"
        bindsym 4 focus output 4, mode "default"

        bindsym Shift+1 move container to output 1, mode "default"
        bindsym Shift+2 move container to output 2, mode "default"
        bindsym Shift+3 move container to output 3, mode "default"
        bindsym Shift+4 move container to output 4, mode "default"

        bindsym Tab focus output next, mode "default"
        bindsym Shift+Tab move workspace to output next, mode "default"

        bindsym h focus output left, mode "default"
        bindsym j focus output down, mode "default"
        bindsym k focus output up, mode "default"
        bindsym l focus output right, mode "default"

        bindsym Left focus output left, mode "default"
        bindsym Down focus output down, mode "default"
        bindsym Up focus output up, mode "default"
        bindsym Right focus output right, mode "default"

        bindsym Shift+h move container to output left, mode "default"
        bindsym Shift+j move container to output down, mode "default"
        bindsym Shift+k move container to output up, mode "default"
        bindsym Shift+l move container to output right, mode "default"

        bindsym Shift+Left move container to output left, mode "default"
        bindsym Shift+Down move container to output down, mode "default"
        bindsym Shift+Up move container to output up, mode "default"
        bindsym Shift+Right move container to output right, mode "default"

        bindsym Return mode "default"
        bindsym Escape mode "default"
        bindsym $mod+grave mode "default"
}

bindsym $mod+grave mode "monitor"

mode "service" {
        bindsym h join left, mode "default"
        bindsym j join down, mode "default"
        bindsym k join up, mode "default"
        bindsym l join right, mode "default"
        bindsym Left join left, mode "default"
        bindsym Down join down, mode "default"
        bindsym Up join up, mode "default"
        bindsym Right join right, mode "default"
        bindsym $mod+Shift+h join left, mode "default"
        bindsym $mod+Shift+j join down, mode "default"
        bindsym $mod+Shift+k join up, mode "default"
        bindsym $mod+Shift+l join right, mode "default"
        bindsym r [workspace=__focused__ tiling] move container to workspace flatten; [workspace="^flatten$"] move container to workspace current; mode "default"
        bindsym Escape reload, mode "default"
        bindsym Return mode "default"
        bindsym $mod+Shift+semicolon mode "default"
}

bindsym $mod+Shift+semicolon mode "service"

# Float utility apps that do not resize well, by bundle identifier.
for_window [app_id="^com\.apple\.systempreferences$"] floating enable
for_window [app_id="^com\.apple\.calculator$"] floating enable
for_window [app_id="^com\.apple\.archiveutility$"] floating enable
for_window [app_id="^com\.apple\.installer$"] floating enable
for_window [app_id="^com\.apple\.DigitalColorMeter$"] floating enable
for_window [app_id="^com\.apple\.print\.PrinterProxy$"] floating enable
"""#
