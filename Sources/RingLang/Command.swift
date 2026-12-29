import RingModel
import Foundation

/// `enable`, `disable` or `toggle`.
public enum Toggle: String, Sendable, Equatable, CaseIterable {
    case enable, disable, toggle
}

/// `split vertical|horizontal|toggle`.
public enum SplitMode: String, Sendable, Equatable, CaseIterable {
    case vertical, horizontal, toggle
}

/// `layout <name>`. `stacking` and `stacked` are the same layout.
public enum LayoutName: String, Sendable, Equatable, CaseIterable {
    case `default`, stacked, tabbed, accordion, splitv, splith

    /// The spelling the user guide uses: `stacking` for stacked.
    public var keyword: String { self == .stacked ? "stacking" : rawValue }
}

/// What `layout toggle` cycles through.
public enum LayoutToggle: Sendable, Equatable {
    /// `layout toggle` or `layout toggle default`: stacked, tabbed, then the last split layout.
    case `default`
    /// `layout toggle all`: stacked, tabbed, splith, splitv.
    case all
    /// `layout toggle split`: splith and splitv.
    case split
    /// `layout toggle <layout> <layout>...`: the next layout in the list after the current one.
    case cycle([LayoutCycleItem])
}

public enum LayoutCycleItem: String, Sendable, Equatable, CaseIterable {
    /// The split layout other than the current one (or the last split layout).
    case split
    case stacked, tabbed, accordion, splitv, splith

    public var keyword: String { self == .stacked ? "stacking" : rawValue }
}

/// A display named in `focus output`, `move ... to output` and `move workspace to output`.
public enum OutputTarget: Sendable, Equatable, CustomStringConvertible {
    case direction(Direction)
    case current, next, prev, primary, nonprimary
    case name(String)

    /// The target a word names: a keyword (any case) or a display name.
    public init(word: String) {
        switch word.lowercased() {
        case "left": self = .direction(.left)
        case "right": self = .direction(.right)
        case "up": self = .direction(.up)
        case "down": self = .direction(.down)
        case "current": self = .current
        case "next": self = .next
        case "prev": self = .prev
        case "primary": self = .primary
        case "nonprimary": self = .nonprimary
        default: self = .name(word)
        }
    }

    public var description: String {
        switch self {
        case .direction(let direction): direction.rawValue
        case .current: "current"
        case .next: "next"
        case .prev: "prev"
        case .primary: "primary"
        case .nonprimary: "nonprimary"
        case .name(let name): CommandSyntax.word(name)
        }
    }
}

/// Where `workspace` and `move ... to workspace` go.
public enum WorkspaceTarget: Sendable, Equatable {
    case name(String)
    /// `number <n>` with whatever follows the number: "3" or "3: mail". The workspace whose name starts with
    /// that number, or a new one named after the whole string.
    case number(String)
    case next, prev
    case nextOnOutput, prevOnOutput
    /// Only for `move`: the focused workspace.
    case current
    case backAndForth
}

public enum FocusTarget: Sendable, Equatable {
    case direction(Direction)
    /// `focus next|prev`: the next container in the parent's layout order, wrapping through parents.
    case next, prev
    /// `focus next|prev sibling`: the next sibling only.
    case nextSibling, prevSibling
    case parent, child
    case floating, tiling, modeToggle
    case output([OutputTarget])
    /// Bare `focus`: the containers the criteria matched.
    case matched
}

/// `px` or `ppt` (percentage points).
public enum SizeUnit: String, Sendable, Equatable, CaseIterable {
    case px, ppt
}

public struct MoveAmount: Sendable, Equatable {
    public var value: Int
    public var unit: SizeUnit
    public init(_ value: Int, _ unit: SizeUnit = .px) {
        self.value = value
        self.unit = unit
    }
}

public enum MovePosition: Sendable, Equatable {
    /// `move [absolute] position center`: centred on the output, or on all outputs with `absolute`.
    case center(absolute: Bool)
    /// `move position mouse|cursor|pointer`.
    case mouse
    /// `move [absolute] position <x> [px|ppt] <y> [px|ppt]`.
    case coordinates(x: MoveAmount, y: MoveAmount, absolute: Bool)
}

public enum ResizeMode: String, Sendable, Equatable, CaseIterable {
    case grow, shrink
}

public enum ResizeDirection: String, Sendable, Equatable, CaseIterable {
    case width, height, left, right, up, down
}

/// `<px> [px] [or <ppt> [ppt]]`. Floating containers resize by `px`; tiling ones by `ppt` when it is given
/// and by `px` otherwise.
public struct ResizeAmount: Sendable, Equatable {
    public var px: Int
    public var ppt: Int?
    public init(px: Int, ppt: Int? = nil) {
        self.px = px
        self.ppt = ppt
    }
}

public enum BorderChange: String, Sendable, Equatable, CaseIterable {
    case normal, pixel, none, toggle
}

public enum KillMode: String, Sendable, Equatable, CaseIterable {
    /// Close the window.
    case window
    /// Quit the app.
    case client
}

public enum MarkMode: String, Sendable, Equatable {
    case replace, add
}

public enum SwapTarget: Sendable, Equatable {
    case windowID(WindowID)
    case conID(ConID)
    case mark(String)
}

public enum GapsType: String, Sendable, Equatable, CaseIterable {
    case inner, outer, horizontal, vertical, top, right, bottom, left
}

public enum GapsScope: String, Sendable, Equatable, CaseIterable {
    case current, all
}

public enum GapsMode: String, Sendable, Equatable, CaseIterable {
    case set, plus, minus, toggle
}

public enum TitleWindowIcon: Sendable, Equatable {
    case on, off, toggle
    case padding(Int)
}

public enum BarModeChange: String, Sendable, Equatable, CaseIterable {
    case dock, hide, invisible, toggle
}

public enum BarHiddenStateChange: String, Sendable, Equatable, CaseIterable {
    case hide, show, toggle
}

public enum ShmlogArgument: Sendable, Equatable {
    case size(Int)
    case toggle, on, off
}

public enum DebuglogArgument: String, Sendable, Equatable, CaseIterable {
    case toggle, on, off
}

public enum AgentWindowsFilter: Sendable, Equatable {
    case all
    case pid(Int)
    case slot(String)
}

public enum AgentReleaseTarget: Sendable, Equatable {
    case defaultSlot
    case slot(String)
    case all
}

public enum AgentCommand: Sendable, Equatable, CustomStringConvertible {
    case launch(String, arguments: [String], slot: String? = nil)
    case windows(AgentWindowsFilter)
    case borrow(slot: String? = nil)
    case release(AgentReleaseTarget)
    case done(AgentReleaseTarget)
    case sessions
    case look(AgentLook)
    case act(AgentAction)

    public var description: String {
        switch self {
        case .launch(let app, let arguments, let slot):
            let prefix = slot.map { "agent @\($0)" } ?? "agent"
            let words = arguments.isEmpty ? [app] : [app, "--"] + arguments
            return "\(prefix) launch \(CommandSyntax.argument(words.joined(separator: " ")))"
        case .windows(.all):
            return "agent windows"
        case .windows(.pid(let pid)):
            return "agent windows \(pid)"
        case .windows(.slot(let slot)):
            return "agent @\(slot) windows"
        case .borrow(let slot):
            return slot.map { "agent @\($0) borrow" } ?? "agent borrow"
        case .release(.defaultSlot):
            return "agent release"
        case .release(.slot(let slot)):
            return "agent @\(slot) release"
        case .release(.all):
            return "agent release all"
        case .done(.defaultSlot):
            return "agent done"
        case .done(.slot(let slot)):
            return "agent @\(slot) done"
        case .done(.all):
            return "agent all done"
        case .sessions:
            return "agent sessions"
        case .look(.shot(let path, let native)):
            return "agent shot " + (native ? "native " : "") + CommandSyntax.argument(path, avoiding: ["native"])
        case .look(.record(let path, let raw)):
            return "agent record " + (raw ? "raw " : "") + CommandSyntax.argument(path, avoiding: raw ? [] : ["stop", "raw"])
        case .look(.stopRecording):
            return "agent record stop"
        case .act(.click(let x, let y, let right, let double)):
            return "agent click \(x) \(y)" + (right ? " right" : "") + (double ? " double" : "")
        case .act(.move(let x, let y)):
            return "agent move \(x) \(y)"
        case .act(.drag(let x1, let y1, let x2, let y2)):
            return "agent drag \(x1) \(y1) \(x2) \(y2)"
        case .act(.type(let text)):
            return "agent type \(CommandSyntax.argument(text))"
        case .act(.key(let combo)):
            return "agent key \(CommandSyntax.word(combo))"
        case .act(.scroll(let x, let y, let up, let lines)):
            return "agent scroll \(x) \(y) \(up ? "up" : "down") \(lines)"
        }
    }
}

public enum AgentLook: Sendable, Equatable {
    /// `agent shot [native] <path>`
    case shot(String, native: Bool)
    case record(String, raw: Bool)
    case stopRecording
}

public enum AgentAction: Sendable, Equatable {
    /// `agent click <x> <y> [right] [double]`
    case click(x: Int, y: Int, right: Bool, double: Bool)
    /// `agent move <x> <y>`
    case move(x: Int, y: Int)
    /// `agent drag <x1> <y1> <x2> <y2>`
    case drag(x1: Int, y1: Int, x2: Int, y2: Int)
    /// `agent type <text>`
    case type(String)
    /// `agent key <combo>`: `Return`, `cmd+a`, `ctrl+shift+Tab`
    case key(String)
    /// `agent scroll <x> <y> up|down <lines>`
    case scroll(x: Int, y: Int, up: Bool, lines: Int)
}

/// One i3 command, with every option resolved.
public enum Command: Sendable, Equatable {
    case exec(String, noStartupID: Bool)
    case split(SplitMode)
    case layout(LayoutName)
    case layoutToggle(LayoutToggle)
    case focus(FocusTarget)
    /// `move left|right|up|down [<amount> [px|ppt]]`. A nil amount is i3's default of 10 px.
    case moveDirection(Direction, MoveAmount?)
    case join(Direction)
    case moveToWorkspace(WorkspaceTarget, noAutoBackAndForth: Bool)
    case moveToOutput([OutputTarget])
    case moveToMark(String)
    case moveToScratchpad
    case moveWorkspaceToOutput([OutputTarget])
    case movePosition(MovePosition)
    case scratchpadShow
    case workspace(WorkspaceTarget, noAutoBackAndForth: Bool)
    /// `rename workspace [<from>] to <to>`. A nil `from` renames the focused workspace.
    case renameWorkspace(from: String?, to: String)
    /// `resize grow|shrink <direction> [<amount>]`. A nil amount is i3's default of 10 px or 10 ppt.
    case resize(ResizeMode, ResizeDirection, ResizeAmount?)
    /// `resize set [width] <w> [px|ppt] [height] <h> [px|ppt]`. Nil leaves that dimension alone.
    case resizeSet(width: MoveAmount?, height: MoveAmount?)
    case floating(Toggle)
    case fullscreen(Toggle, global: Bool)
    case sticky(Toggle)
    /// `border normal|pixel|toggle [<width>]` or `border none`. A nil width keeps the current or default one.
    case border(BorderChange, width: Int?)
    case kill(KillMode)
    case mark(String, mode: MarkMode, toggle: Bool)
    case unmark(String?)
    case mode(String)
    case reload
    case restart
    case exit
    case open
    case swap(SwapTarget)
    case gaps(GapsType, GapsScope, GapsMode, Int)
    case reserve(Gaps)
    case titleFormat(String)
    case titleWindowIcon(TitleWindowIcon)
    case barMode(BarModeChange, barID: String?)
    case barHiddenState(BarHiddenStateChange, barID: String?)
    case nop(String?)
    case appendLayout(String)
    case shmlog(ShmlogArgument)
    case debuglog(DebuglogArgument)
    case agent(AgentCommand)
}

/// The commands between two `;`, or after a new `[criteria]`: they share the criteria.
public struct CommandGroup: Sendable, Equatable, CustomStringConvertible {
    /// Nil: the commands apply to the focused container.
    public var criteria: Criteria?
    public var commands: [Command]

    public init(criteria: Criteria? = nil, commands: [Command]) {
        self.criteria = criteria
        self.commands = commands
    }

    public var description: String {
        let commandText = commands.map(\.description).joined(separator: ", ")
        guard let criteria else { return commandText }
        return commandText.isEmpty ? criteria.description : "\(criteria) \(commandText)"
    }
}

/// A parsed command line: what `CommandParser.parse` returns.
public struct CommandList: Sendable, Equatable, CustomStringConvertible {
    public var groups: [CommandGroup]

    public init(_ groups: [CommandGroup]) { self.groups = groups }

    /// Every command, in order, ignoring criteria.
    public var commands: [Command] { groups.flatMap(\.commands) }

    public var description: String { groups.map(\.description).joined(separator: "; ") }
}

/// Quoting for printing commands back so that they parse to the same value.
enum CommandSyntax {
    /// A double-quoted string with `\` and `"` escaped.
    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            + "\""
    }

    /// `text` bare when the command parser reads it back unchanged as a `string` (or `word`) token in a state
    /// that also offers `literals`, quoted otherwise.
    static func argument(_ text: String, word: Bool = false, avoiding literals: [String] = []) -> String {
        guard let first = text.unicodeScalars.first, let last = text.unicodeScalars.last else { return quoted(text) }
        let blanks: Set<Unicode.Scalar> = [" ", "\t", "\n", "\r"]
        if blanks.contains(first) || blanks.contains(last) || first == "\"" { return quoted(text) }
        let forbidden: Set<Unicode.Scalar> = word
            ? [" ", "\t", "\n", "\r", "]", ",", ";", "\\", "\""]
            : ["\n", "\r", ",", ";", "\\", "\""]
        if text.unicodeScalars.contains(where: forbidden.contains) { return quoted(text) }
        let lowered = text.lowercased()
        if literals.contains(where: { lowered.hasPrefix($0.lowercased()) }) { return quoted(text) }
        return text
    }

    static func word(_ text: String, avoiding literals: [String] = []) -> String {
        argument(text, word: true, avoiding: literals)
    }
}

extension MoveAmount: CustomStringConvertible {
    public var description: String { "\(value) \(unit.rawValue)" }
}

extension Command: CustomStringConvertible {
    /// The command in canonical i3 syntax. Parsing it gives back the same value.
    public var description: String {
        switch self {
        case .exec(let command, let noStartupID):
            let argument = CommandSyntax.argument(command, avoiding: ["--no-startup-id"])
            return noStartupID ? "exec --no-startup-id \(argument)" : "exec \(argument)"
        case .split(let mode):
            return "split \(mode.rawValue)"
        case .layout(let name):
            return "layout \(name.keyword)"
        case .layoutToggle(let toggle):
            switch toggle {
            case .default: return "layout toggle"
            case .all: return "layout toggle all"
            case .split: return "layout toggle split"
            case .cycle(let items):
                return "layout toggle " + items.map(\.keyword).joined(separator: " ")
            }
        case .focus(let target):
            switch target {
            case .direction(let direction): return "focus \(direction.rawValue)"
            case .next: return "focus next"
            case .prev: return "focus prev"
            case .nextSibling: return "focus next sibling"
            case .prevSibling: return "focus prev sibling"
            case .parent: return "focus parent"
            case .child: return "focus child"
            case .floating: return "focus floating"
            case .tiling: return "focus tiling"
            case .modeToggle: return "focus mode_toggle"
            case .output(let outputs): return "focus output " + outputs.map(\.description).joined(separator: " ")
            case .matched: return "focus"
            }
        case .moveDirection(let direction, let amount):
            guard let amount else { return "move \(direction.rawValue)" }
            return "move \(direction.rawValue) \(amount)"
        case .join(let direction):
            return "join \(direction.rawValue)"
        case .moveToWorkspace(let target, let noAutoBackAndForth):
            let flag = noAutoBackAndForth ? "--no-auto-back-and-forth " : ""
            let literals = ["to ", "next_on_output", "prev_on_output", "next", "prev", "current", "back_and_forth",
                            "number"]
            return "move \(flag)container to workspace " + Self.workspaceTarget(target, avoiding: literals)
        case .moveToOutput(let outputs):
            return "move container to output " + outputs.map(\.description).joined(separator: " ")
        case .moveToMark(let mark):
            return "move container to mark \(CommandSyntax.argument(mark))"
        case .moveToScratchpad:
            return "move scratchpad"
        case .moveWorkspaceToOutput(let outputs):
            return "move workspace to output " + outputs.map(\.description).joined(separator: " ")
        case .movePosition(let position):
            switch position {
            case .center(let absolute): return absolute ? "move absolute position center" : "move position center"
            case .mouse: return "move position mouse"
            case .coordinates(let x, let y, let absolute):
                return "move \(absolute ? "absolute " : "")position \(x) \(y)"
            }
        case .scratchpadShow:
            return "scratchpad show"
        case .workspace(let target, let noAutoBackAndForth):
            let flag = noAutoBackAndForth ? "--no-auto-back-and-forth " : ""
            let literals = ["--no-auto-back-and-forth", "next_on_output", "prev_on_output", "next", "prev",
                            "back_and_forth", "number"]
            return "workspace \(flag)" + Self.workspaceTarget(target, avoiding: literals)
        case .renameWorkspace(let from, let to):
            guard let from else { return "rename workspace to \(CommandSyntax.argument(to, avoiding: ["to "]))" }
            return "rename workspace \(CommandSyntax.word(from, avoiding: ["to"])) to \(CommandSyntax.argument(to))"
        case .resize(let mode, let direction, let amount):
            var text = "resize \(mode.rawValue) \(direction.rawValue)"
            if let amount {
                text += " \(amount.px) px"
                if let ppt = amount.ppt { text += " or \(ppt) ppt" }
            }
            return text
        case .resizeSet(let width, let height):
            var parts = ["resize set"]
            if let width { parts.append("width \(width)") }
            if let height { parts.append("height \(height)") }
            return parts.joined(separator: " ")
        case .floating(let toggle):
            return "floating \(toggle.rawValue)"
        case .fullscreen(let toggle, let global):
            return "fullscreen \(toggle.rawValue)" + (global ? " global" : "")
        case .sticky(let toggle):
            return "sticky \(toggle.rawValue)"
        case .border(let change, let width):
            guard let width else { return "border \(change.rawValue)" }
            return "border \(change.rawValue) \(width)"
        case .kill(let mode):
            return mode == .window ? "kill" : "kill client"
        case .mark(let mark, let mode, let toggle):
            var text = "mark"
            if mode == .add { text += " --add" }
            if toggle { text += " --toggle" }
            return text + " " + CommandSyntax.argument(mark, avoiding: ["--add", "--replace", "--toggle"])
        case .unmark(let mark):
            return mark.map { "unmark \(CommandSyntax.argument($0))" } ?? "unmark"
        case .mode(let name):
            return "mode \(CommandSyntax.argument(name))"
        case .reload: return "reload"
        case .restart: return "restart"
        case .exit: return "exit"
        case .open: return "open"
        case .swap(let target):
            switch target {
            case .windowID(let id): return "swap container with id \(id)"
            case .conID(let id): return "swap container with con_id \(id)"
            case .mark(let mark): return "swap container with mark \(CommandSyntax.argument(mark))"
            }
        case .gaps(let type, let scope, let mode, let pixels):
            return "gaps \(type.rawValue) \(scope.rawValue) \(mode.rawValue) \(pixels)"
        case .reserve(let space):
            return "reserve top \(space.top) right \(space.right) bottom \(space.bottom) left \(space.left)"
        case .titleFormat(let format):
            return "title_format \(CommandSyntax.argument(format))"
        case .titleWindowIcon(let icon):
            switch icon {
            case .on: return "title_window_icon on"
            case .off: return "title_window_icon off"
            case .toggle: return "title_window_icon toggle"
            case .padding(let pixels): return "title_window_icon padding \(pixels) px"
            }
        case .barMode(let mode, let barID):
            return "bar mode \(mode.rawValue)" + (barID.map { " " + CommandSyntax.word($0) } ?? "")
        case .barHiddenState(let state, let barID):
            return "bar hidden_state \(state.rawValue)" + (barID.map { " " + CommandSyntax.word($0) } ?? "")
        case .nop(let comment):
            return comment.map { "nop \(CommandSyntax.argument($0))" } ?? "nop"
        case .appendLayout(let path):
            return "append_layout \(CommandSyntax.argument(path))"
        case .shmlog(let argument):
            switch argument {
            case .size(let size): return "shmlog \(size)"
            case .toggle: return "shmlog toggle"
            case .on: return "shmlog on"
            case .off: return "shmlog off"
            }
        case .debuglog(let argument):
            return "debuglog \(argument.rawValue)"
        case .agent(let agent):
            return agent.description
        }
    }

    private static func workspaceTarget(_ target: WorkspaceTarget, avoiding literals: [String]) -> String {
        switch target {
        case .name(let name): CommandSyntax.argument(name, avoiding: literals)
        case .number(let number): "number \(CommandSyntax.argument(number))"
        case .next: "next"
        case .prev: "prev"
        case .nextOnOutput: "next_on_output"
        case .prevOnOutput: "prev_on_output"
        case .current: "current"
        case .backAndForth: "back_and_forth"
        }
    }
}
