import RingModel
import Foundation

/// Why a command line did not parse, in i3's words: "Expected one of these tokens: ...", or what was wrong
/// with a value, with where it happened.
public struct CommandParseError: Error, Sendable, Equatable, CustomStringConvertible {
    public var message: String
    /// The whole command line.
    public var input: String
    /// Where the problem starts, in characters from the start of `input`.
    public var position: Int
    /// How many characters the problem spans. A token error spans the rest of the line, as i3 shows it.
    public var length: Int

    public init(message: String, input: String, position: Int, length: Int) {
        self.message = message
        self.input = input
        self.position = position
        self.length = length
    }

    init(input: String, error: ScanError, scanner: Scanner) {
        let start = scanner.column(ofByte: error.position)
        let end = error.length.map { scanner.column(ofByte: error.position + $0) } ?? input.count
        self.init(message: error.message, input: input, position: start, length: max(1, end - start))
    }

    /// i3's `errorposition`: blanks under the part that parsed, carets under the part that did not.
    public var pointer: String {
        String(repeating: " ", count: position) + String(repeating: "^", count: length)
    }

    public var description: String {
        "\(message)\nYour command: \(input)\n              \(pointer)"
    }
}

/// i3's command language: `[criteria] command, command; [criteria] command ...`.
public enum CommandParser {
    /// Parses a command line. `,` chains commands that share criteria, `;` starts over with no criteria, and a
    /// new `[criteria]` replaces the current ones. The first error ends parsing, as in i3, where a command
    /// line either runs or is rejected whole.
    public static func parse(_ input: String) throws(CommandParseError) -> CommandList {
        var reader = CommandReader(Scanner(input, flavor: .command))
        do throws(ScanError) {
            return try reader.run()
        } catch {
            throw CommandParseError(input: input, error: error, scanner: reader.scanner)
        }
    }
}

/// The states of i3's `commands.spec`, one function per command.
struct CommandReader {
    var scanner: Scanner

    init(_ scanner: Scanner) { self.scanner = scanner }

    static let commandKeywords = [
        "move", "exec", "exit", "restart", "reload", "shmlog", "debuglog", "border", "layout", "append_layout",
        "workspace", "focus", "kill", "open", "fullscreen", "sticky", "split", "floating", "mark", "unmark",
        "resize", "rename", "reserve", "nop", "scratchpad", "swap", "title_format", "title_window_icon", "mode", "bar",
        "gaps", "agent", "join",
    ]
    static let initial: [Token] = [.end, .literal("[")] + Token.literals(commandKeywords)

    private static let stringTokens: [Token] = [.string]
    private static let numberTokens: [Token] = [.number]
    private static let wordTokens: [Token] = [.word]
    private static let endOrStringTokens: [Token] = [.end, .string]
    private static let stringOrEndTokens: [Token] = [.string, .end]
    private static let endOrNumberTokens: [Token] = [.end, .number]
    private static let numberOrEndTokens: [Token] = [.number, .end]
    private static let pxOrPptOrEndTokens: [Token] = Token.literals("px", "ppt") + [.end]
    private static let toggleTokens: [Token] = Token.literals("enable", "disable", "toggle")
    private static let splitTokens: [Token] = Token.literals("horizontal", "vertical", "toggle", "v", "h", "t")
    private static let directionTokens: [Token] = Token.literals("left", "right", "up", "down")
    private static let killTokens: [Token] = Token.literals("window", "client") + [.end]
    private static let borderTokens: [Token] = Token.literals("normal", "pixel", "toggle", "none", "1pixel")
    private static let layoutTokens: [Token] = Token.literals("default", "stacked", "stacking", "tabbed", "accordion", "splitv", "splith", "toggle")
    private static let workspaceTokens: [Token] = Token.literals(
        "--no-auto-back-and-forth", "next_on_output", "prev_on_output", "next", "prev", "back_and_forth", "number"
    ) + [.string]
    private static let focusTokens: [Token] = Token.literals(
        "left", "right", "up", "down", "prev", "next", "output", "tiling", "floating", "mode_toggle", "parent", "child"
    ) + [.end]
    private static let siblingOrEndTokens: [Token] = [.literal("sibling"), .end]
    private static let moveTokens: [Token] = Token.literals(
        "window", "container", "to", "--no-auto-back-and-forth", "workspace", "output", "mark",
        "scratchpad", "left", "right", "up", "down", "position", "absolute"
    )
    private static let moveWorkspaceTokens: [Token] = Token.literals(
        "to ", "next_on_output", "prev_on_output", "next", "prev", "current", "back_and_forth", "number"
    ) + [.string]
    private static let fullscreenTokens: [Token] = Token.literals("disable", "enable", "toggle", "")
    private static let globalOrEndTokens: [Token] = [.literal("global"), .end]
    private static let execTokens: [Token] = [.literal("--no-startup-id"), .string]
    private static let markTokens: [Token] = Token.literals("--add", "--replace", "--toggle") + [.string]
    private static let resizeWayTokens: [Token] = Token.literals("grow", "shrink", "set")
    private static let resizeDirTokens: [Token] = Token.literals("up", "down", "left", "right", "width", "height")
    private static let pxOrOrEndTokens: [Token] = Token.literals("px", "or") + [.end]
    private static let pptOrEndTokens: [Token] = [.literal("ppt"), .end]
    private static let positionTokens: [Token] = [.literal("position")]
    private static let showTokens: [Token] = [.literal("show")]

    mutating func run() throws(ScanError) -> CommandList {
        var groups: [CommandGroup] = []
        var current = CommandGroup(commands: [])
        func flush() {
            if current.criteria != nil || !current.commands.isEmpty { groups.append(current) }
            current = CommandGroup(commands: [])
        }
        while true {
            scanner.consumedEnd = nil
            switch try scanner.next(Self.initial) {
            case .literal("["):
                let criteria = try Criteria.parseCriteria(&scanner)
                flush()
                current.criteria = criteria
                continue
            case .literal(let keyword):
                current.commands.append(try command(keyword))
            default:
                break
            }
            switch scanner.consumedEnd {
            case Byte.semicolon?: flush()
            case Byte.nul?:
                flush()
                return CommandList(groups)
            default: break
            }
        }
    }

    // MARK: - Helpers

    private mutating func next(_ tokens: Token...) throws(ScanError) -> TokenMatch { try scanner.next(tokens) }

    private mutating func next(_ tokens: [Token]) throws(ScanError) -> TokenMatch { try scanner.next(tokens) }

    private mutating func keyword(_ tokens: [Token]) throws(ScanError) -> String? {
        switch try scanner.next(tokens) {
        case .literal(let text): return text
        default: return nil
        }
    }

    private mutating func keyword(_ literals: [String], orEnd: Bool = false) throws(ScanError) -> String? {
        try keyword(Token.literals(literals) + (orEnd ? [.end] : []))
    }

    private mutating func keyword(_ literals: String...) throws(ScanError) -> String {
        try keyword(literals) ?? ""
    }

    private mutating func string() throws(ScanError) -> String {
        guard case .string(let value) = try scanner.next(Self.stringTokens) else { return "" }
        return value
    }

    private mutating func number() throws(ScanError) -> Int {
        guard case .number(let value) = try scanner.next(Self.numberTokens) else { return 0 }
        return value
    }

    /// An error about the token just read.
    private func invalid(_ message: String) -> ScanError {
        ScanError(position: scanner.tokenStart, message: message, length: scanner.position - scanner.tokenStart)
    }

    private func toggle(_ text: String) -> Toggle { Toggle(rawValue: text) ?? .toggle }

    private func direction(_ text: String) -> Direction { Direction(rawValue: text) ?? .left }

    // MARK: - Commands

    private mutating func command(_ keyword: String) throws(ScanError) -> Command {
        switch keyword {
        case "move": return try move()
        case "exec": return try exec()
        case "exit": return .exit
        case "restart": return .restart
        case "reload": return .reload
        case "open": return .open
        case "shmlog": return try shmlog()
        case "debuglog":
            return .debuglog(DebuglogArgument(rawValue: try self.keyword("toggle", "on", "off")) ?? .toggle)
        case "border": return try border()
        case "layout": return try layout()
        case "append_layout": return .appendLayout(try string())
        case "workspace": return try workspace()
        case "focus": return try focus()
        case "kill":
            return .kill(KillMode(rawValue: try self.keyword(Self.killTokens) ?? "window") ?? .window)
        case "fullscreen": return try fullscreen()
        case "sticky": return .sticky(toggle(try self.keyword(Self.toggleTokens) ?? ""))
        case "split":
            switch try self.keyword(Self.splitTokens) ?? "" {
            case "horizontal", "h": return .split(.horizontal)
            case "vertical", "v": return .split(.vertical)
            default: return .split(.toggle)
            }
        case "floating": return .floating(toggle(try self.keyword(Self.toggleTokens) ?? ""))
        case "mark": return try mark()
        case "unmark":
            if case .string(let mark) = try next(Self.endOrStringTokens) { return .unmark(mark) }
            return .unmark(nil)
        case "resize": return try resize()
        case "rename": return try rename()
        case "nop":
            if case .string(let comment) = try next(Self.stringOrEndTokens) { return .nop(comment) }
            return .nop(nil)
        case "scratchpad":
            _ = try self.keyword(Self.showTokens)
            return .scratchpadShow
        case "swap": return try swap()
        case "join": return .join(direction(try self.keyword(Self.directionTokens) ?? ""))
        case "title_format": return .titleFormat(try string())
        case "title_window_icon": return try titleWindowIcon()
        case "mode": return .mode(try string())
        case "bar": return try bar()
        case "reserve": return .reserve(try reserve())
        case "agent": return .agent(try agent())
        default: return try gaps()
        }
    }

    private mutating func exec() throws(ScanError) -> Command {
        var noStartupID = false
        while true {
            switch try next(Self.execTokens) {
            case .string(let command): return .exec(command, noStartupID: noStartupID)
            default: noStartupID = true
            }
        }
    }

    private mutating func shmlog() throws(ScanError) -> Command {
        let argument = try string()
        switch argument {
        case "toggle": return .shmlog(.toggle)
        case "on": return .shmlog(.on)
        case "off": return .shmlog(.off)
        default:
            guard let size = Lex.wholeNumber(argument, base: 0) else {
                throw invalid("Failed to parse \(argument) into a shmlog size.")
            }
            return .shmlog(.size(size))
        }
    }

    private mutating func border() throws(ScanError) -> Command {
        switch try keyword(Self.borderTokens) ?? "" {
        case "none": return .border(.none, width: nil)
        case "1pixel": return .border(.pixel, width: 1)
        case let style:
            let change = BorderChange(rawValue: style) ?? .toggle
            if case .number(let width) = try next(Self.endOrNumberTokens) { return .border(change, width: width) }
            return .border(change, width: nil)
        }
    }

    private mutating func layout() throws(ScanError) -> Command {
        let name = try keyword(Self.layoutTokens) ?? ""
        switch name {
        case "toggle":
            guard case .string(let mode) = try next(Self.endOrStringTokens) else { return .layoutToggle(.default) }
            return .layoutToggle(try layoutToggle(mode))
        case "stacking": return .layout(.stacked)
        default: return .layout(LayoutName(rawValue: name) ?? .default)
        }
    }

    /// How i3's `con_toggle_layout` reads its argument: `split` or anything with a space is a list,
    /// `all` and `default` are the built-in cycles.
    private func layoutToggle(_ mode: String) throws(ScanError) -> LayoutToggle {
        let lowered = mode.lowercased()
        if lowered == "split" { return .split }
        if !mode.contains(" ") {
            if lowered == "all" { return .all }
            if lowered == "default" { return .default }
        }
        var items: [LayoutCycleItem] = []
        for token in lowered.split(separator: " ") {
            switch token {
            case "split": items.append(.split)
            case "stacked", "stacking": items.append(.stacked)
            case "tabbed": items.append(.tabbed)
            case "accordion": items.append(.accordion)
            case "splitv": items.append(.splitv)
            case "splith": items.append(.splith)
            default:
                throw invalid("Unknown layout \"\(token)\" in layout toggle (expected split, stacking, tabbed, "
                    + "accordion, splitv or splith)")
            }
        }
        return .cycle(items)
    }

    private mutating func workspace() throws(ScanError) -> Command {
        var noAutoBackAndForth = false
        while true {
            let match = try next(Self.workspaceTokens)
            switch match {
            case .literal("--no-auto-back-and-forth"): noAutoBackAndForth = true
            case .literal("next_on_output"): return .workspace(.nextOnOutput, noAutoBackAndForth: noAutoBackAndForth)
            case .literal("prev_on_output"): return .workspace(.prevOnOutput, noAutoBackAndForth: noAutoBackAndForth)
            case .literal("next"): return .workspace(.next, noAutoBackAndForth: noAutoBackAndForth)
            case .literal("prev"): return .workspace(.prev, noAutoBackAndForth: noAutoBackAndForth)
            case .literal("back_and_forth"): return .workspace(.backAndForth, noAutoBackAndForth: noAutoBackAndForth)
            case .literal: return .workspace(.number(try workspaceNumber()), noAutoBackAndForth: noAutoBackAndForth)
            case .string(let name): return .workspace(.name(name), noAutoBackAndForth: noAutoBackAndForth)
            default: continue
            }
        }
    }

    /// The string after `number`, which must start with a number.
    private mutating func workspaceNumber() throws(ScanError) -> String {
        let text = try string()
        guard Lex.workspaceNumber(text) != nil else {
            throw invalid("Could not parse initial part of \"\(text)\" as a number.")
        }
        return text
    }

    private mutating func focus() throws(ScanError) -> Command {
        guard let target = try keyword(Self.focusTokens) else { return .focus(.matched) }
        switch target {
        case "prev", "next":
            let sibling = try keyword(Self.siblingOrEndTokens) != nil
            switch (target, sibling) {
            case ("prev", true): return .focus(.prevSibling)
            case ("prev", false): return .focus(.prev)
            case (_, true): return .focus(.nextSibling)
            default: return .focus(.next)
            }
        case "output": return .focus(.output(try outputs(leading: [])))
        case "tiling": return .focus(.tiling)
        case "floating": return .focus(.floating)
        case "mode_toggle": return .focus(.modeToggle)
        case "parent": return .focus(.parent)
        case "child": return .focus(.child)
        default: return .focus(.direction(direction(target)))
        }
    }

    /// One or more output words up to the end of the command. `leading` literals are skipped wherever they
    /// appear, as i3's `'output' ->` loop does in `move workspace to output`.
    private mutating func outputs(leading: [String]) throws(ScanError) -> [OutputTarget] {
        var outputs: [OutputTarget] = []
        while true {
            let tokens = Token.literals(leading) + [.word] + (outputs.isEmpty ? [] : [.end])
            switch try next(tokens) {
            case .word(let word): outputs.append(OutputTarget(word: word))
            case .end: return outputs
            default: continue
            }
        }
    }

    private mutating func fullscreen() throws(ScanError) -> Command {
        switch try keyword(Self.fullscreenTokens) ?? "" {
        case "disable": return .fullscreen(.disable, global: false)
        case "enable":
            return .fullscreen(.enable, global: try keyword(Self.globalOrEndTokens) != nil)
        default:
            return .fullscreen(.toggle, global: try keyword(Self.globalOrEndTokens) != nil)
        }
    }

    private mutating func mark() throws(ScanError) -> Command {
        var mode = MarkMode.replace
        var toggle = false
        while true {
            switch try next(Self.markTokens) {
            case .literal("--add"): mode = .add
            case .literal("--replace"): mode = .replace
            case .literal: toggle = true
            case .string(let mark): return .mark(mark, mode: mode, toggle: toggle)
            default: continue
            }
        }
    }

    private mutating func resize() throws(ScanError) -> Command {
        let way = try keyword(Self.resizeWayTokens) ?? ""
        if way == "set" { return try resizeSet() }
        let mode = ResizeMode(rawValue: way) ?? .grow
        let direction = ResizeDirection(rawValue: try keyword(Self.resizeDirTokens) ?? "") ?? .width
        guard case .number(let px) = try next(Self.numberOrEndTokens) else { return .resize(mode, direction, nil) }
        while true {
            switch try next(Self.pxOrOrEndTokens) {
            case .literal("px"): continue
            case .literal:
                let ppt = try number()
                _ = try next(Self.pptOrEndTokens)
                return .resize(mode, direction, ResizeAmount(px: px, ppt: ppt))
            default:
                return .resize(mode, direction, ResizeAmount(px: px))
            }
        }
    }

    private mutating func resizeSet() throws(ScanError) -> Command {
        var width: MoveAmount?
        var widthDone = false
        while !widthDone {
            switch try next(.literal("height"), .literal("width"), .number) {
            case .literal("height"): widthDone = true
            case .number(let value):
                width = MoveAmount(value)
                widthLoop: while true {
                    switch try next(.literal("px"), .literal("ppt"), .end, .literal("height"), .number) {
                    case .literal("px"): width?.unit = .px
                    case .literal("ppt"): width?.unit = .ppt
                    case .end: return .resizeSet(width: width, height: nil)
                    case .number(let height): return .resizeSet(width: width, height: try resizeHeight(height))
                    default: break widthLoop
                    }
                }
                widthDone = true
            default: continue
            }
        }
        return .resizeSet(width: width, height: try resizeHeight(try number()))
    }

    private mutating func resizeHeight(_ value: Int) throws(ScanError) -> MoveAmount {
        var height = MoveAmount(value)
        while true {
            switch try next(.literal("px"), .literal("ppt"), .end) {
            case .literal("px"): height.unit = .px
            case .literal: height.unit = .ppt
            default: return height
            }
        }
    }

    private mutating func rename() throws(ScanError) -> Command {
        _ = try keyword("workspace")
        switch try next(.literal("to"), .word) {
        case .word(let old):
            _ = try keyword("to")
            return .renameWorkspace(from: old, to: try string())
        default:
            switch try next(.literal("to "), .string) {
            case .string(let new): return .renameWorkspace(from: nil, to: new)
            default:
                if case .string(let new) = try next(.string, .end) { return .renameWorkspace(from: "to", to: new) }
                return .renameWorkspace(from: nil, to: "to")
            }
        }
    }

    private mutating func swap() throws(ScanError) -> Command {
        while true {
            let mode = try keyword("container", "with", "id", "con_id", "mark")
            if mode == "container" || mode == "with" { continue }
            let argument = try string()
            switch mode {
            case "id":
                guard let id = Lex.wholeNumber(argument, base: 0), id >= 0, id <= Int(UInt32.max) else {
                    throw invalid("Failed to parse \(argument) into a window id.")
                }
                return .swap(.windowID(WindowID(id)))
            case "con_id":
                guard let id = Lex.wholeNumber(argument, base: 0), id >= 0 else {
                    throw invalid("Failed to parse \(argument) into a container id.")
                }
                return .swap(.conID(id))
            default:
                return .swap(.mark(argument))
            }
        }
    }

    private mutating func titleWindowIcon() throws(ScanError) -> Command {
        let value = try keyword(["padding"] + trueWords + falseWords + ["toggle"]) ?? ""
        switch value {
        case "padding":
            let padding = try number()
            _ = try next(.literal("px"), .end)
            return .titleWindowIcon(.padding(padding))
        case "toggle": return .titleWindowIcon(.toggle)
        default: return .titleWindowIcon(isTrueWord(value) ? .on : .off)
        }
    }

    private mutating func bar() throws(ScanError) -> Command {
        let type = try keyword("hidden_state", "mode")
        let value = type == "mode"
            ? try keyword("dock", "hide", "invisible", "toggle")
            : try keyword("hide", "show", "toggle")
        var barID: String?
        while case .word(let id) = try next(.word, .end) { barID = id }
        if type == "mode" { return .barMode(BarModeChange(rawValue: value) ?? .toggle, barID: barID) }
        return .barHiddenState(BarHiddenStateChange(rawValue: value) ?? .toggle, barID: barID)
    }

    private mutating func gaps() throws(ScanError) -> Command {
        let type = GapsType(rawValue: try keyword(GapsType.allCases.map(\.rawValue)) ?? "") ?? .inner
        let scope = GapsScope(rawValue: try keyword("current", "all")) ?? .current
        let mode = GapsMode(rawValue: try keyword("plus", "minus", "set", "toggle")) ?? .set
        guard case .word(let value) = try next(.word) else { return .gaps(type, scope, mode, 0) }
        let digits = value.lowercased().hasSuffix("px") ? String(value.dropLast(2)) : value
        guard let pixels = Lex.wholeNumber(digits) else { throw invalid("Expected a number of pixels, got \"\(value)\"") }
        return .gaps(type, scope, mode, pixels)
    }

    private mutating func reserve() throws(ScanError) -> Gaps {
        var space = Gaps.zero
        while let side = try keyword(["top", "right", "bottom", "left"], orEnd: true) {
            let pixels = try number()
            switch side {
            case "top": space.top = pixels
            case "right": space.right = pixels
            case "bottom": space.bottom = pixels
            default: space.left = pixels
            }
        }
        return space
    }

    private static func isValidAgentSlot(_ slot: String) -> Bool {
        guard !slot.isEmpty, slot.utf8.count <= 48 else { return false }
        return slot.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x5F
                || byte == 0x2D
        }
    }

    private mutating func agentLaunch(slot: String?) throws(ScanError) -> AgentCommand {
        let text = try string()
        guard let dashes = text.range(of: " -- ") else { return .launch(text, arguments: [], slot: slot) }
        return .launch(String(text[..<dashes.lowerBound]),
                       arguments: text[dashes.upperBound...].split(separator: " ").map(String.init),
                       slot: slot)
    }

    private mutating func agent() throws(ScanError) -> AgentCommand {
        scanner.skipBlanks()
        if Lex.at(scanner.input, scanner.position) == Byte.atSign {
            guard case .word(let token) = try next(Self.wordTokens) else { return .sessions }
            let slot = String(token.dropFirst())
            guard Self.isValidAgentSlot(slot) else {
                throw invalid("Invalid agent slot \"\(token)\": expected 1-48 characters of A-Z, a-z, 0-9, _ or -")
            }
            switch try keyword("launch", "windows", "borrow", "release", "done") {
            case "launch":
                return try agentLaunch(slot: slot)
            case "windows":
                return .windows(.slot(slot))
            case "borrow":
                return .borrow(slot: slot)
            case "release":
                return .release(.slot(slot))
            default:
                return .done(.slot(slot))
            }
        }
        switch try keyword("launch", "shot", "record", "click", "move", "drag", "type", "key", "scroll", "windows",
                          "borrow", "release", "done", "all", "sessions") {
        case "launch":
            return try agentLaunch(slot: nil)
        case "shot":
            // `native` comes before the path, which runs to the end of the command.
            guard case .string(let path) = try next(Token.literals("native") + [.string]) else {
                return .look(.shot(try string(), native: true))
            }
            return .look(.shot(path, native: false))
        case "record":
            switch try next(Token.literals("stop", "raw") + [.string]) {
            case .literal("stop"): return .look(.stopRecording)
            case .literal("raw"): return .look(.record(try string(), raw: true))
            case .string(let path): return .look(.record(path, raw: false))
            default: return .look(.stopRecording)
            }
        case "click":
            let x = try number(), y = try number()
            var right = false, double = false
            while let option = try keyword(["right", "double"], orEnd: true) {
                if option == "right" { right = true } else { double = true }
            }
            return .act(.click(x: x, y: y, right: right, double: double))
        case "move": return .act(.move(x: try number(), y: try number()))
        case "drag": return .act(.drag(x1: try number(), y1: try number(), x2: try number(), y2: try number()))
        case "type": return .act(.type(try string()))
        case "key":
            guard case .word(let combo) = try next(.word) else { return .act(.key("")) }
            return .act(.key(combo))
        case "scroll":
            let x = try number(), y = try number()
            let up = try keyword("up", "down") == "up"
            return .act(.scroll(x: x, y: y, up: up, lines: try number()))
        case "windows":
            guard case .number(let pid) = try next(Self.numberOrEndTokens) else { return .windows(.all) }
            return .windows(.pid(pid))
        case "borrow":
            return .borrow(slot: nil)
        case "release":
            if try keyword([.literal("all"), .end]) == "all" { return .release(.all) }
            return .release(.defaultSlot)
        case "done":
            if try keyword([.literal("all"), .end]) == "all" { return .done(.all) }
            return .done(.defaultSlot)
        case "all":
            switch try keyword("release", "done") {
            case "release":
                return .release(.all)
            default:
                return .done(.all)
            }
        default:
            return .sessions
        }
    }

    // MARK: - move

    private mutating func move() throws(ScanError) -> Command {
        var noAutoBackAndForth = false
        while true {
            switch try keyword(Self.moveTokens) ?? "" {
            case "window", "container", "to": continue
            case "--no-auto-back-and-forth": noAutoBackAndForth = true
            case "workspace": return try moveWorkspace(noAutoBackAndForth: noAutoBackAndForth)
            case "output": return .moveToOutput(try outputs(leading: []))
            case "mark": return .moveToMark(try string())
            case "scratchpad": return .moveToScratchpad
            case "position": return try movePosition(absolute: false)
            case "absolute":
                _ = try keyword(Self.positionTokens)
                return try movePosition(absolute: true)
            case let name:
                let direction = direction(name)
                guard case .number(let amount) = try next(Self.numberOrEndTokens) else { return .moveDirection(direction, nil) }
                let unit = try keyword(Self.pxOrPptOrEndTokens).flatMap(SizeUnit.init(rawValue:)) ?? .px
                return .moveDirection(direction, MoveAmount(amount, unit))
            }
        }
    }

    private mutating func moveWorkspace(noAutoBackAndForth: Bool) throws(ScanError) -> Command {
        let match = try next(Self.moveWorkspaceTokens)
        func to(_ target: WorkspaceTarget) -> Command {
            .moveToWorkspace(target, noAutoBackAndForth: noAutoBackAndForth)
        }
        switch match {
        case .literal("to "): return .moveWorkspaceToOutput(try outputs(leading: ["output"]))
        case .literal("next_on_output"): return to(.nextOnOutput)
        case .literal("prev_on_output"): return to(.prevOnOutput)
        case .literal("next"): return to(.next)
        case .literal("prev"): return to(.prev)
        case .literal("current"): return to(.current)
        case .literal("back_and_forth"): return to(.backAndForth)
        case .literal: return to(.number(try workspaceNumber()))
        case .string(let name): return to(.name(name))
        default: return to(.current)
        }
    }

    private mutating func movePosition(absolute: Bool) throws(ScanError) -> Command {
        switch try next(.literal("center"), .literal("mouse"), .literal("cursor"), .literal("pointer"), .number) {
        case .literal("center"): return .movePosition(.center(absolute: absolute))
        case .number(let xValue):
            var x = MoveAmount(xValue)
            while true {
                switch try next(.literal("px"), .literal("ppt"), .number) {
                case .literal("px"): x.unit = .px
                case .literal: x.unit = .ppt
                case .number(let yValue):
                    let unit = try keyword(["px", "ppt"], orEnd: true).flatMap(SizeUnit.init(rawValue:)) ?? .px
                    return .movePosition(.coordinates(x: x, y: MoveAmount(yValue, unit), absolute: absolute))
                default: continue
                }
            }
        default: return .movePosition(.mouse)
        }
    }
}
