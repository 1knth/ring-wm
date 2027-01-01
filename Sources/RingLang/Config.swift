import CoreGraphics
import RingModel
import Foundation

/// Where something came from in the config: a file and a 1-based line.
public struct SourceLocation: Sendable, Equatable, Hashable, CustomStringConvertible {
    public var file: String
    public var line: Int
    public init(file: String, line: Int) {
        self.file = file
        self.line = line
    }
    public var description: String { "\(file):\(line)" }
}

/// A colour from the config: `#rrggbb` or `#rrggbbaa`.
public struct Color: Sendable, Equatable, Hashable, CustomStringConvertible {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8
    public var alpha: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// Parses `#rrggbb` or `#rrggbbaa`, as i3 does. Nil for anything else.
    public init?(hex: String) {
        let digits = Array(hex.utf8)
        guard digits.first == UInt8(ascii: "#"), digits.count == 7 || digits.count == 9,
              let value = UInt32(String(decoding: digits.dropFirst(), as: UTF8.self), radix: 16) else { return nil }
        if digits.count == 9 {
            self.init(red: UInt8(value >> 24), green: UInt8(value >> 16 & 0xFF), blue: UInt8(value >> 8 & 0xFF),
                      alpha: UInt8(value & 0xFF))
        } else {
            self.init(red: UInt8(value >> 16), green: UInt8(value >> 8 & 0xFF), blue: UInt8(value & 0xFF))
        }
    }

    public var description: String {
        let rgb = String(format: "#%02x%02x%02x", red, green, blue)
        return alpha == 255 ? rgb : rgb + String(format: "%02x", alpha)
    }

    /// For literals in this package, which are always valid.
    static func hex(_ text: String) -> Color { Color(hex: text) ?? Color(red: 0, green: 0, blue: 0) }
}

/// The colours of one `client.*` class.
public struct ColorClass: Sendable, Equatable {
    public var border: Color
    public var background: Color
    public var text: Color
    /// Where the next window will open.
    public var indicator: Color
    public var childBorder: Color

    public init(border: Color, background: Color, text: Color, indicator: Color, childBorder: Color? = nil) {
        self.border = border
        self.background = background
        self.text = text
        self.indicator = indicator
        self.childBorder = childBorder ?? background
    }

    init(_ border: String, _ background: String, _ text: String, _ indicator: String) {
        self.init(border: .hex(border), background: .hex(background), text: .hex(text), indicator: .hex(indicator))
    }
}

/// The `client.*` colours, with i3's defaults.
public struct ClientColors: Sendable, Equatable {
    public var focused = ColorClass("#4c7899", "#285577", "#ffffff", "#2e9ef4")
    public var focusedInactive = ColorClass("#333333", "#5f676a", "#ffffff", "#484e50")
    /// `client.focused_tab_title`. Nil uses `focused`.
    public var focusedTabTitle: ColorClass?
    public var unfocused = ColorClass("#333333", "#222222", "#888888", "#292d2e")
    public var urgent = ColorClass("#2f343a", "#900000", "#ffffff", "#900000")
    public var placeholder = ColorClass("#000000", "#0c0c0c", "#ffffff", "#000000")
    public var background = Color.hex("#000000")

    public init() {}
}

/// The modifier keys of a binding, as macOS has them. i3's `Mod1` is Option and `Mod4` is Command.
public struct ModifierSet: OptionSet, Sendable, Hashable, CustomStringConvertible {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let shift = ModifierSet(rawValue: 1 << 0)
    public static let control = ModifierSet(rawValue: 1 << 1)
    /// i3's `Mod1`.
    public static let option = ModifierSet(rawValue: 1 << 2)
    /// i3's `Mod4`.
    public static let command = ModifierSet(rawValue: 1 << 3)

    /// Why a modifier name was not accepted.
    public enum NameError: Error, Equatable {
        case unavailable(String)
        case unknown(String)

        public var message: String {
            switch self {
            case .unavailable(let name):
                "macOS has no \(name) modifier (use Mod1/Option, Mod4/Command, Shift or Control)"
            case .unknown(let name):
                name.hasPrefix("$")
                    ? "Unknown modifier \"\(name)\": the variable is not defined"
                    : "Unknown modifier \"\(name)\" (use Mod1/Option, Mod4/Command, Shift or Control)"
            }
        }
    }

    /// The modifier a name stands for. i3's names, plus the macOS and PC names people also write.
    public static func named(_ name: String) throws(NameError) -> ModifierSet {
        switch name.lowercased() {
        case "shift": return .shift
        case "control", "ctrl": return .control
        case "mod1", "alt", "option", "opt": return .option
        case "mod4", "cmd", "command", "super", "win": return .command
        case "mod2", "mod3", "mod5", "mode_switch", "group1", "group2", "group3", "group4":
            throw .unavailable(name)
        default: throw .unknown(name)
        }
    }

    /// i3's spelling, for IPC and messages: `Mod4+Mod1+Control+Shift` order as i3 prints them.
    public var names: [String] {
        var names: [String] = []
        if contains(.command) { names.append("Mod4") }
        if contains(.option) { names.append("Mod1") }
        if contains(.control) { names.append("Control") }
        if contains(.shift) { names.append("Shift") }
        return names
    }

    public var description: String { names.joined(separator: "+") }
}

/// A `bindsym` or `bindcode` line.
public struct Binding: Sendable, Equatable {
    public enum Trigger: Sendable, Equatable, Hashable, CustomStringConvertible {
        /// `bindsym`: an X keysym name as written (`Return`, `q`, `XF86AudioMute`). Another package turns it
        /// into a key code.
        case keysym(String)
        /// `bindcode`: a macOS virtual key code.
        case keycode(Int)
        /// `buttonN`, from either `bindsym` or `bindcode`.
        case button(Int)

        public var description: String {
            switch self {
            case .keysym(let name): name
            case .keycode(let code): String(code)
            case .button(let number): "button\(number)"
            }
        }
    }

    public struct Options: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        /// `--release`: run on key up.
        public static let release = Options(rawValue: 1 << 0)
        /// `--border`: mouse bindings also fire on the window border.
        public static let border = Options(rawValue: 1 << 1)
        /// `--whole-window`: mouse bindings fire anywhere on the window.
        public static let wholeWindow = Options(rawValue: 1 << 2)
        /// `--exclude-titlebar`: mouse bindings do not fire on the title bar.
        public static let excludeTitlebar = Options(rawValue: 1 << 3)
        /// sway's `--locked`: also while the screen is locked.
        public static let locked = Options(rawValue: 1 << 4)
        /// sway's `--to-code`: resolve the keysym to a key code once, in the current layout.
        public static let toCode = Options(rawValue: 1 << 5)
        /// sway's `--no-repeat`: ignore key repeat.
        public static let noRepeat = Options(rawValue: 1 << 6)
    }

    public var trigger: Trigger
    public var modifiers: ModifierSet
    public var options: Options
    /// The command as written.
    public var command: String
    /// The command, parsed.
    public var commands: CommandList
    public var location: SourceLocation

    public init(trigger: Trigger, modifiers: ModifierSet, options: Options = [], command: String,
                commands: CommandList, location: SourceLocation) {
        self.trigger = trigger
        self.modifiers = modifiers
        self.options = options
        self.command = command
        self.commands = commands
        self.location = location
    }

    public var isMouse: Bool { if case .button = trigger { true } else { false } }

    /// `Mod4+Shift+q` style, as i3 shows bindings.
    public var keyDescription: String { (modifiers.names + [trigger.description]).joined(separator: "+") }
}

/// A binding mode: `default` holds the top-level bindings, every `mode "name" { ... }` block adds one.
public struct BindingMode: Sendable, Equatable {
    public static let defaultName = "default"

    public var name: String
    /// `mode --pango_markup`.
    public var pangoMarkup: Bool
    public var bindings: [Binding]

    public init(name: String, pangoMarkup: Bool = false, bindings: [Binding] = []) {
        self.name = name
        self.pangoMarkup = pangoMarkup
        self.bindings = bindings
    }
}

/// `for_window <criteria> <command>`.
public struct ForWindowRule: Sendable, Equatable {
    public var criteria: Criteria
    public var command: String
    public var commands: CommandList
    public var location: SourceLocation
}

/// `assign <criteria> [→] [workspace] [number] <workspace>` or `assign <criteria> [→] output <output>`.
public struct Assignment: Sendable, Equatable {
    public enum Target: Sendable, Equatable {
        case workspace(String)
        /// `number <n>`: the workspace whose name starts with that number.
        case workspaceNumber(String)
        case output(String)
    }
    public var criteria: Criteria
    public var target: Target
    public var location: SourceLocation
}

/// `exec` or `exec_always`.
public struct ExecEntry: Sendable, Equatable {
    public var command: String
    public var noStartupID: Bool
    /// `exec_always`: also on restart.
    public var always: Bool
    public var location: SourceLocation
}

/// ring's `on <event> exec <command>`: a shell command run on every IPC event of that type.
public struct EventHook: Sendable, Equatable {
    public enum Event: String, Sendable, Equatable, CaseIterable {
        case workspace, window, output, mode, binding, shutdown, tick
    }
    public var event: Event
    public var command: String
    public var location: SourceLocation
}

public enum MouseWarping: String, Sendable, Equatable {
    case output, none
}

public enum FocusOnWindowActivation: String, Sendable, Equatable, CaseIterable {
    case smart, urgent, focus, none
}

public enum TilingDragMode: String, Sendable, Equatable, CaseIterable {
    case modifier, titlebar
}

/// ring's `hide_method`: how windows of hidden workspaces are taken off screen.
public enum HideMethod: String, Sendable, Equatable, CaseIterable {
    case auto
    /// Every workspace on a Space of its own; a switch slides two Spaces.
    case stage
    /// One hidden Space for all hidden windows; a switch moves windows to it and from it.
    case space
    /// No Spaces: hidden windows are parked at a corner of their display.
    case corner
}

public enum TrackpadSwipe: String, Sendable, Equatable, CaseIterable {
    case off
    case threeFinger = "3-finger"
    case fourFinger = "4-finger"

    public var fingers: Int {
        switch self {
        case .off: 0
        case .threeFinger: 3
        case .fourFinger: 4
        }
    }
}

public struct BarColorClass: Sendable, Equatable {
    public var border: Color
    public var background: Color
    public var text: Color

    public init(border: Color, background: Color, text: Color) {
        self.border = border
        self.background = background
        self.text = text
    }

    init(_ border: String, _ background: String, _ text: String) {
        self.init(border: .hex(border), background: .hex(background), text: .hex(text))
    }
}

/// A bar block's `colors { ... }`, with i3bar's defaults.
public struct BarColors: Sendable, Equatable {
    public var background = Color.hex("#000000")
    public var statusline = Color.hex("#ffffff")
    public var separator = Color.hex("#666666")
    /// The `focused_*` colours apply on the output that has focus. Nil uses the unfocused colour.
    public var focusedBackground: Color?
    public var focusedStatusline: Color?
    public var focusedSeparator: Color?
    public var focusedWorkspace = BarColorClass("#4c7899", "#285577", "#ffffff")
    public var activeWorkspace = BarColorClass("#333333", "#5f676a", "#ffffff")
    public var inactiveWorkspace = BarColorClass("#333333", "#222222", "#888888")
    public var urgentWorkspace = BarColorClass("#2f343a", "#900000", "#ffffff")
    public var bindingMode = BarColorClass("#2f343a", "#900000", "#ffffff")

    public init() {}
}

/// A `bar { ... }` block. ring does not draw a bar itself; the block is kept for IPC clients that ask for
/// bar configs (`GET_BAR_CONFIG`) and for a bar process started from `i3bar_command`.
public struct BarConfig: Sendable, Equatable {
    public enum Mode: String, Sendable, Equatable, CaseIterable { case dock, hide, invisible }
    public enum HiddenState: String, Sendable, Equatable, CaseIterable { case hide, show }
    public enum Position: String, Sendable, Equatable, CaseIterable { case top, bottom }

    /// A `bindsym [--release] buttonN <command>` inside the bar block.
    public struct ButtonBinding: Sendable, Equatable {
        public var button: Int
        public var release: Bool
        public var command: String
    }

    /// `padding`: top, right, bottom, left in pixels.
    public struct Padding: Sendable, Equatable {
        public var top: Int
        public var right: Int
        public var bottom: Int
        public var left: Int
    }

    /// `id`, or `bar-<n>` in order of appearance when the block sets none, as i3 names them.
    public var id: String
    public var i3barCommand: String?
    public var statusCommand: String?
    public var socketPath: String?
    public var mode: Mode = .dock
    public var hiddenState: HiddenState = .hide
    /// The key that shows a hidden bar. Empty for `modifier none`.
    public var modifier: ModifierSet = .command
    public var position: Position = .bottom
    /// Empty: every output.
    public var outputs: [String] = []
    /// `tray_output`, possibly `none` or `primary`.
    public var trayOutputs: [String] = []
    public var trayPadding = 2
    public var font: String?
    public var separatorSymbol: String?
    public var workspaceButtons = true
    public var workspaceMinWidth = 0
    public var stripWorkspaceNumbers = false
    public var stripWorkspaceName = false
    public var bindingModeIndicator = true
    public var verbose = false
    public var height: Int?
    public var padding: Padding?
    public var bindings: [ButtonBinding] = []
    public var colors = BarColors()
    public var location: SourceLocation

    public init(id: String, location: SourceLocation) {
        self.id = id
        self.location = location
    }
}

/// `floating_minimum_size` and `floating_maximum_size`: `<width> x <height>`.
public struct SizeSetting: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// `default_border` and friends: a style and, for `normal` and `pixel`, a width in points.
public struct BorderSetting: Sendable, Equatable {
    public var style: BorderStyle
    public var width: Int
    public init(style: BorderStyle, width: Int) {
        self.style = style
        self.width = width
    }
}

/// The whole parsed config. Every property starts at ring's default, which is i3's except where macOS
/// differs (noted on the property).
public struct Config: Sendable, Equatable {
    /// `font`. Nil uses the system font.
    public var font: String?
    /// The default mode first, then the `mode` blocks in order.
    public var modes: [BindingMode] = [BindingMode(name: BindingMode.defaultName)]
    /// `floating_modifier`. Empty: none, i3's default.
    public var floatingModifier: ModifierSet = []
    /// `floating_minimum_size`. A 0 component keeps i3's default, -1 means no limit.
    public var floatingMinimumSize = SizeSetting(width: 75, height: 50)
    /// `floating_maximum_size`. 0 means the output's size, -1 no limit.
    public var floatingMaximumSize = SizeSetting(width: 0, height: 0)
    public var defaultOrientation: TreeSettings.DefaultOrientation = .auto
    public var workspaceLayout: WorkspaceLayout = .default
    public var workspaceScope: WorkspaceScope = .global
    public var titleAlign: TreeSettings.TitleAlign = .left
    /// `default_border`. ring's default is `pixel 2` (i3's is `normal 2`).
    public var defaultBorder = BorderSetting(style: .pixel, width: 2)
    /// `default_floating_border`. ring's default is `pixel 2`.
    public var defaultFloatingBorder = BorderSetting(style: .pixel, width: 2)
    public var hideEdgeBorders: TreeSettings.HideEdgeBorders = .none
    public var smartBorders: TreeSettings.SmartBorders = .off
    public var smartGaps: TreeSettings.SmartGaps = .off
    public var gaps: Gaps = .zero
    /// `workspace <name> gaps ...`: only the sides each line names, by workspace name as written.
    public var workspaceGaps: [WorkspaceGaps] = []
    /// `workspace <name> output <outputs...>`.
    public var workspaceOutputs: [TreeSettings.WorkspaceAssignment] = []
    public var forWindow: [ForWindowRule] = []
    public var noFocus: [Criteria] = []
    public var assignments: [Assignment] = []
    public var exec: [ExecEntry] = []
    public var colors = ClientColors()
    /// `focus_follows_mouse`. ring's default is `no` (i3's is `yes`).
    public var focusFollowsMouse = false
    public var mouseWarping: MouseWarping = .output
    public var popupDuringFullscreen: TreeSettings.PopupDuringFullscreen = .smart
    public var focusWrapping: TreeSettings.FocusWrapping = .yes
    public var workspaceAutoBackAndForth = false
    /// `force_display_urgency_hint`, in milliseconds.
    public var forceDisplayUrgencyHint = 500
    public var focusOnWindowActivation: FocusOnWindowActivation = .smart
    public var showMarks = true
    /// `tiling_drag`. Empty: off.
    public var tilingDrag: [TilingDragMode] = [.modifier, .titlebar]
    public var ipcSocket: String?
    /// `ipc_kill_timeout`, in milliseconds.
    public var ipcKillTimeout = 10_000
    public var restartState: String?
    public var bars: [BarConfig] = []
    /// ring's `output <name> reserve <side> <px>`, by output name; `*` is every output.
    public var reserved: [String: Gaps] = [:]
    /// ring's `on <event> exec <command>`.
    public var eventHooks: [EventHook] = []
    /// ring's `start_at_login`.
    public var startAtLogin = false
    /// ring's `hide_method`.
    public var hideMethod: HideMethod = .auto
    /// ring's `tab_bars`.
    public var tabBars = false
    public var accordionPadding: Int = 30
    public var animationDuration = 0
    public var trackpadSwipe: TrackpadSwipe = .threeFinger
    public var trackpadSwipeNatural = true
    public var trackpadSwipeWrap = false
    /// Every file read, the main one first: what a config watcher should watch.
    public var files: [String] = []

    public init() {}

    /// The mode with that name.
    public func mode(named name: String) -> BindingMode? { modes.first { $0.name == name } }

    /// The default mode's bindings.
    public var bindings: [Binding] { modes[0].bindings }
}

/// One `workspace <name> gaps <side> <px>` line's worth of per-workspace gaps: the sides that were set.
public struct WorkspaceGaps: Sendable, Equatable {
    public var workspace: String
    public var inner: Int?
    public var top: Int?
    public var right: Int?
    public var bottom: Int?
    public var left: Int?

    public init(workspace: String, inner: Int? = nil, top: Int? = nil, right: Int? = nil, bottom: Int? = nil,
                left: Int? = nil) {
        self.workspace = workspace
        self.inner = inner
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
    }

    /// `base` with the sides this entry sets replaced.
    public func applied(to base: Gaps) -> Gaps {
        Gaps(inner: inner ?? base.inner, top: top ?? base.top, right: right ?? base.right,
             bottom: bottom ?? base.bottom, left: left ?? base.left)
    }
}
