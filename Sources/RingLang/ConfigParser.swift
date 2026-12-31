import RingModel
import Foundation

/// A problem found while reading the config: where it is and what is wrong.
public struct ConfigDiagnostic: Sendable, Equatable, CustomStringConvertible {
    public enum Severity: String, Sendable, Equatable {
        /// The line, or the part of it named, was not applied.
        case error
        /// The line was accepted but has no effect on macOS, or is deprecated.
        case warning
    }

    public var severity: Severity
    public var file: String
    /// 1-based line number of the (first physical line of the) offending line.
    public var line: Int
    /// 1-based character column where the problem starts.
    public var column: Int
    /// The line as parsed: continuations joined, variables replaced.
    public var lineText: String
    public var message: String

    public init(severity: Severity, file: String, line: Int, column: Int, lineText: String, message: String) {
        self.severity = severity
        self.file = file
        self.line = line
        self.column = column
        self.lineText = lineText
        self.message = message
    }

    public var location: SourceLocation { SourceLocation(file: file, line: line) }

    public var description: String {
        "\(file):\(line):\(column): \(severity.rawValue): \(message)\n    \(lineText)\n    "
            + String(repeating: " ", count: max(0, column - 1)) + "^"
    }
}

/// What parsing a config gives: the config with every valid line applied, and everything that was not.
public struct ConfigParseResult: Sendable {
    public var config: Config
    public var errors: [ConfigDiagnostic]
    public var warnings: [ConfigDiagnostic]

    public var hasErrors: Bool { !errors.isEmpty }
}

/// i3's config file format, with ring's few additions. Never stops at the first error: every line that
/// parses is applied, every one that does not is reported, as i3 does.
public enum ConfigParser {
    /// Parses config text. `path` names it in diagnostics and is where relative `include`s start from.
    public static func parse(_ text: String, path: String = "config",
                             fileSystem: ConfigFileSystem = .live) -> ConfigParseResult {
        var reader = ConfigReader(fileSystem: fileSystem)
        reader.included.insert(fileSystem.canonicalPath(path))
        reader.parseFile(text: text, path: path)
        return reader.finish()
    }

    /// Reads and parses the config file at `path` (`~` is expanded).
    public static func parseFile(at path: String, fileSystem: ConfigFileSystem = .live) -> ConfigParseResult {
        let absolute = fileSystem.absolutePattern(path, relativeTo: fileSystem.homeDirectory)
        guard let text = fileSystem.read(absolute) else {
            var result = ConfigParseResult(config: Config(), errors: [], warnings: [])
            result.errors.append(ConfigDiagnostic(severity: .error, file: absolute, line: 0, column: 0, lineText: "",
                                                  message: "Could not read the config file"))
            return result
        }
        return parse(text, path: absolute, fileSystem: fileSystem)
    }

    struct ChordError: Error {
        var message: String
    }

    static func parseModifiers(_ names: [String]) throws(ChordError) -> ModifierSet {
        var set: ModifierSet = []
        for name in names {
            do {
                set.insert(try ModifierSet.named(name))
            } catch {
                throw ChordError(message: error.message)
            }
        }
        return set
    }

    static func parseChord(
        _ key: String,
        isKeycode: Bool = false
    ) throws(ChordError) -> (modifiers: ModifierSet, trigger: Binding.Trigger) {
        var parts = key.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        let keyName = parts.removeLast()
        let modifiers = try parseModifiers(parts)
        guard !keyName.isEmpty else {
            throw ChordError(message: "Missing key name in \"\(key)\"")
        }
        let trigger: Binding.Trigger
        if keyName.lowercased().hasPrefix("button") {
            guard let number = Int(keyName.dropFirst(6)), number > 0 else {
                throw ChordError(message: "Could not parse \"\(keyName)\" as a mouse button")
            }
            trigger = .button(number)
        } else if !isKeycode {
            trigger = .keysym(keyName)
        } else {
            guard let code = Lex.wholeNumber(keyName), code >= 0 else {
                throw ChordError(message: "Could not parse \"\(keyName)\" as an input code")
            }
            trigger = .keycode(code)
        }
        return (modifiers, trigger)
    }

    static func applyGap(_ scope: GapsType, value: Int, to gaps: inout Gaps) {
        switch scope {
        case .inner: gaps.inner = value
        case .outer: (gaps.top, gaps.right, gaps.bottom, gaps.left) = (value, value, value, value)
        case .horizontal: (gaps.right, gaps.left) = (value, value)
        case .vertical: (gaps.top, gaps.bottom) = (value, value)
        case .top: gaps.top = value
        case .right: gaps.right = value
        case .bottom: gaps.bottom = value
        case .left: gaps.left = value
        }
    }

    static func checkDuplicateBindings(
        in config: inout Config,
        lineText: (SourceLocation) -> String,
        errors: inout [ConfigDiagnostic]
    ) {
        for modeIndex in config.modes.indices {
            var kept: [Binding] = []
            for binding in config.modes[modeIndex].bindings {
                let duplicate = kept.first { earlier in
                    earlier.modifiers == binding.modifiers
                        && earlier.options.contains(.release) == binding.options.contains(.release)
                        && sameTrigger(earlier.trigger, binding.trigger)
                }
                guard let duplicate else {
                    kept.append(binding)
                    continue
                }
                let mode = config.modes[modeIndex].name
                errors.append(ConfigDiagnostic(
                    severity: .error, file: binding.location.file, line: binding.location.line, column: 1,
                    lineText: lineText(binding.location),
                    message: "Duplicate keybinding \(binding.keyDescription) in mode \"\(mode)\" (first bound at "
                        + "\(duplicate.location))"))
            }
            config.modes[modeIndex].bindings = kept
        }
    }

    private static func sameTrigger(_ a: Binding.Trigger, _ b: Binding.Trigger) -> Bool {
        switch (a, b) {
        case (.keysym(let x), .keysym(let y)): x.lowercased() == y.lowercased()
        case (.keycode(let x), .keycode(let y)): x == y
        case (.button(let x), .button(let y)): x == y
        default: false
        }
    }
}

/// The parser's state across the main file and everything it includes.
struct ConfigReader {
    let fileSystem: ConfigFileSystem
    var config = Config()
    var errors: [ConfigDiagnostic] = []
    var warnings: [ConfigDiagnostic] = []
    var variables = ConfigVariables()
    /// Canonical paths of every file read so far.
    var included: Set<String> = []
    /// How many bar blocks have been closed: the next unnamed one is `bar-<count>`.
    var finishedBars = 0
    var lineTexts: [SourceLocation: String] = [:]

    init(fileSystem: ConfigFileSystem) { self.fileSystem = fileSystem }

    /// Where the parser is in a file's block structure.
    enum Context: Equatable {
        case initial
        /// After `mode <name>`, waiting for `{`. Nil: the mode was rejected and its bindings are dropped.
        case modeBrace(Int?)
        case mode(Int?)
        case barBrace
        case bar(Int)
        case barColorsBrace(Int)
        case barColors(Int)
    }

    /// One file being parsed.
    struct FileState {
        var context = Context.initial
        /// Where the block that is open now started.
        var blockStart: Int?
    }

    /// The line being parsed, for diagnostics.
    struct LineContext {
        var file: String
        var number: Int
        var text: String
        var location: SourceLocation { SourceLocation(file: file, line: number) }
    }

    mutating func finish() -> ConfigParseResult {
        checkDuplicateBindings()
        return ConfigParseResult(config: config, errors: errors, warnings: warnings)
    }

    // MARK: - Files

    mutating func parseFile(text: String, path: String) {
        config.files.append(path)
        let lines = ConfigPreprocessor.logicalLines(text)
        for line in lines { collectVariable(line, file: path) }
        let substituted = lines.map { LogicalLine(text: variables.substitute($0.text), number: $0.number) }
        var state = FileState()
        for line in substituted {
            let context = LineContext(file: path, number: line.number, text: line.text)
            lineTexts[context.location] = line.text
            parseLine(context, &state)
        }
        if state.context != .initial {
            let line = state.blockStart ?? 0
            let block: String
            switch state.context {
            case .modeBrace, .mode: block = "mode"
            case .barColorsBrace, .barColors: block = "colors"
            default: block = "bar"
            }
            errors.append(ConfigDiagnostic(severity: .error, file: path, line: line, column: 1,
                                           lineText: lineTexts[SourceLocation(file: path, line: line)] ?? "",
                                           message: "The \(block) block is not closed: expected '}' before the end "
                                               + "of the file"))
            if case .bar(let index) = state.context { finishBar(index) }
            if case .barColorsBrace(let index) = state.context { finishBar(index) }
            if case .barColors(let index) = state.context { finishBar(index) }
        }
    }

    /// i3's preprocessing pass: `set` and `set_from_resource` lines define variables for the whole file
    /// before anything is parsed, so a variable can be used above its definition.
    private mutating func collectVariable(_ line: LogicalLine, file: String) {
        let (keyword, rest) = ConfigPreprocessor.splitWord(Substring(line.text))
        let isSet = keyword.lowercased() == "set"
        guard (isSet && !rest.isEmpty) || keyword.lowercased() == "set_from_resource" else { return }
        let context = LineContext(file: file, number: line.number, text: line.text)
        let (name, value) = ConfigPreprocessor.splitWord(rest)
        let column = line.text.distance(from: line.text.startIndex, to: name.startIndex) + 1
        guard name.hasPrefix("$") else {
            report(context, column: column, "Malformed variable assignment, name has to start with $")
            return
        }
        if isSet {
            guard !value.isEmpty else {
                report(context, column: column, "Malformed variable assignment, need a value")
                return
            }
            variables.set(String(name), String(value))
        } else {
            // macOS has no X resources: the fallback is the value.
            let (_, fallback) = ConfigPreprocessor.splitWord(value)
            variables.set(String(name), String(fallback))
        }
    }

    private mutating func include(_ pattern: String, _ line: LineContext, column: Int) {
        let directory = (line.file as NSString).deletingLastPathComponent
        let absolute = fileSystem.absolutePattern(pattern, relativeTo: directory.isEmpty ? "." : directory)
        let paths = fileSystem.glob(absolute)
        if paths.isEmpty {
            warn(line, column: column, "include: no file matches \"\(pattern)\"")
            return
        }
        for path in paths {
            let canonical = fileSystem.canonicalPath(path)
            guard !included.contains(canonical) else { continue }
            included.insert(canonical)
            guard let text = fileSystem.read(path) else {
                report(line, column: column, "include: could not read \"\(path)\"")
                continue
            }
            parseFile(text: text, path: path)
        }
    }

    // MARK: - Diagnostics

    mutating func report(_ line: LineContext, column: Int, _ message: String) {
        errors.append(ConfigDiagnostic(severity: .error, file: line.file, line: line.number, column: column,
                                       lineText: line.text, message: message))
    }

    mutating func warn(_ line: LineContext, column: Int, _ message: String) {
        warnings.append(ConfigDiagnostic(severity: .warning, file: line.file, line: line.number, column: column,
                                         lineText: line.text, message: message))
    }

    /// The 1-based column of a byte offset of the line.
    func column(_ scanner: Scanner, _ offset: Int) -> Int { scanner.column(ofByte: offset) + 1 }

    // MARK: - Lines

    private mutating func parseLine(_ line: LineContext, _ state: inout FileState) {
        var scanner = Scanner(line.text, flavor: .config)
        do throws(ScanError) {
            while true {
                let lineDone: Bool
                switch state.context {
                case .initial: lineDone = try initial(&scanner, line, &state)
                case .modeBrace(let index):
                    lineDone = try Self.brace(&scanner) { state.context = .mode(index) }
                case .mode(let index): lineDone = try mode(&scanner, line, index, &state)
                case .barBrace:
                    lineDone = try Self.brace(&scanner) {
                        config.bars.append(BarConfig(id: "", location: line.location))
                        state.context = .bar(config.bars.count - 1)
                    }
                case .bar(let index): lineDone = try bar(&scanner, line, index, &state)
                case .barColorsBrace(let index):
                    lineDone = try Self.brace(&scanner) { state.context = .barColors(index) }
                case .barColors(let index): lineDone = try barColors(&scanner, line, index, &state)
                }
                if lineDone { return }
            }
        } catch {
            report(line, column: column(scanner, error.position), error.message)
            // Like i3, carry on in the nearest enclosing state that recovers from errors.
            switch state.context {
            case .modeBrace, .barBrace: state.context = .initial
            case .barColorsBrace(let index): state.context = .bar(index)
            default: break
            }
        }
    }

    /// i3's `MODEBRACE`, `BARBRACE` and `BAR_COLORS_BRACE`: the `{` may follow on a later line.
    private static func brace(_ scanner: inout Scanner, open: () -> Void) throws(ScanError) -> Bool {
        if case .end = try scanner.next(.end, .literal("{")) { return true }
        open()
        return false
    }

    static let initialTokens: [Token] = [.end] + Token.literals(
        "#", "set ", "set\t", "set_from_resource", "include", "bindsym", "bindcode", "bind", "bar", "font", "mode",
        "floating_minimum_size", "floating_maximum_size", "floating_modifier", "default_orientation",
        "workspace_layout", "default_border", "new_window", "default_floating_border", "new_float",
        "hide_edge_borders", "for_window", "assign", "no_focus", "focus_follows_mouse", "mouse_warping",
        "focus_wrapping", "force_focus_wrapping", "force_xinerama", "force-xinerama", "disable_randr15",
        "disable-randr15", "workspace_auto_back_and_forth", "workspace_scope", "fake_outputs", "fake-outputs",
        "force_display_urgency_hint", "focus_on_window_activation", "title_align", "show_marks", "workspace",
        "ipc_socket", "ipc-socket", "ipc_kill_timeout", "restart_state", "popup_during_fullscreen", "tiling_drag",
        "exec_always", "exec", "client.background", "client.focused_inactive", "client.focused_tab_title",
        "client.focused", "client.unfocused", "client.urgent", "client.placeholder", "gaps", "smart_borders",
        "smart_gaps", "output", "on", "start_at_login", "hide_method", "tab_bars", "accordion_padding", "animation_duration",
        "trackpad_swipe_natural", "trackpad_swipe_wrap", "trackpad_swipe")

    /// One top-level directive. Returns whether the line is done (an end token was read).
    private mutating func initial(_ s: inout Scanner, _ line: LineContext,
                                  _ state: inout FileState) throws(ScanError) -> Bool {
        guard case .literal(let keyword) = try s.next(Self.initialTokens) else { return true }
        switch keyword {
        case "#", "set ", "set\t", "set_from_resource":
            _ = s.rest()
            return true
        case "include":
            let start = s.position
            include(try string(&s), line, column: column(s, start))
        case "bindsym", "bindcode", "bind":
            try binding(&s, line, keyword: keyword, mode: 0)
        case "bar":
            state.context = .barBrace
            state.blockStart = line.number
        case "font":
            let start = s.position
            let font = try string(&s)
            config.font = font
            if font.hasPrefix("-") {
                warn(line, column: column(s, start), "X core fonts do not exist on macOS; titles use the system font "
                    + "at its default size (use \"font pango:<family> <size>\")")
            }
        case "mode":
            try modeHeader(&s, line, &state)
        case "floating_minimum_size", "floating_maximum_size":
            let width = try number(&s)
            _ = try s.next(.literal("x"))
            let size = SizeSetting(width: width, height: try number(&s))
            if keyword == "floating_minimum_size" { config.floatingMinimumSize = size }
            else { config.floatingMaximumSize = size }
        case "floating_modifier":
            let start = s.position
            if let modifiers = try modifierWords(&s, line, start: start) { config.floatingModifier = modifiers }
            return true
        case "default_orientation":
            let value = try literal(&s, "horizontal", "vertical", "auto")
            config.defaultOrientation = TreeSettings.DefaultOrientation(rawValue: value) ?? .auto
        case "workspace_layout":
            switch try literal(&s, "default", "stacking", "stacked", "tabbed", "accordion") {
            case "stacking", "stacked": config.workspaceLayout = .stacked
            case "tabbed": config.workspaceLayout = .tabbed
            case "accordion": config.workspaceLayout = .accordion
            default: config.workspaceLayout = .default
            }
        case "default_border", "new_window", "default_floating_border", "new_float":
            let setting = try borderSetting(&s)
            if keyword == "default_border" || keyword == "new_window" { config.defaultBorder = setting }
            else { config.defaultFloatingBorder = setting }
            return true
        case "hide_edge_borders":
            let value = try literal(&s, ["none", "vertical", "horizontal", "both", "smart_no_gaps", "smart"]
                + trueWords)
            config.hideEdgeBorders = TreeSettings.HideEdgeBorders(rawValue: value) ?? .vertical
        case "for_window":
            try forWindow(&s, line)
        case "assign":
            try assign(&s, line)
        case "no_focus":
            let criteria = try criteria(&s)
            _ = try s.next(.end)
            if criteria.isEmpty {
                report(line, column: 1, "Match is empty, ignoring this no_focus statement")
            } else {
                config.noFocus.append(criteria)
            }
            return true
        case "focus_follows_mouse":
            config.focusFollowsMouse = try boolean(&s, line)
        case "mouse_warping":
            config.mouseWarping = MouseWarping(rawValue: try literal(&s, "none", "output")) ?? .output
        case "focus_wrapping":
            let value = try literal(&s, trueWords + falseWords + ["force", "workspace"])
            switch value {
            case "force": config.focusWrapping = .force
            case "workspace": config.focusWrapping = .workspace
            default: config.focusWrapping = isTrueWord(value) ? .yes : .no
            }
        case "force_focus_wrapping":
            config.focusWrapping = try boolean(&s, line) ? .force : .yes
        case "force_xinerama", "force-xinerama", "disable_randr15", "disable-randr15":
            _ = try word(&s)
            warn(line, column: 1, "\(keyword) has no effect on macOS and is ignored")
        case "fake_outputs", "fake-outputs":
            _ = try string(&s)
            warn(line, column: 1, "\(keyword) has no effect on macOS and is ignored")
        case "workspace_auto_back_and_forth":
            config.workspaceAutoBackAndForth = try boolean(&s, line)
        case "workspace_scope":
            config.workspaceScope = WorkspaceScope(rawValue: try literal(&s, "global", "output")) ?? .global
        case "force_display_urgency_hint":
            config.forceDisplayUrgencyHint = try number(&s)
            while case .literal = try s.next(.literal("ms"), .end) {}
            return true
        case "focus_on_window_activation":
            let start = s.position
            let value = try word(&s)
            guard let mode = FocusOnWindowActivation(rawValue: value.lowercased()) else {
                report(line, column: column(s, start), "Unknown focus_on_window_activation mode \"\(value)\" "
                    + "(expected smart, urgent, focus or none)")
                break
            }
            config.focusOnWindowActivation = mode
        case "title_align":
            config.titleAlign = TreeSettings.TitleAlign(rawValue: try literal(&s, "left", "center", "right")) ?? .left
        case "show_marks":
            config.showMarks = try boolean(&s, line)
        case "workspace":
            return try workspaceDirective(&s, line)
        case "ipc_socket", "ipc-socket":
            config.ipcSocket = try string(&s)
        case "ipc_kill_timeout":
            config.ipcKillTimeout = try number(&s)
        case "restart_state":
            config.restartState = try string(&s)
        case "popup_during_fullscreen":
            let value = try literal(&s, "ignore", "leave_fullscreen", "smart")
            config.popupDuringFullscreen = TreeSettings.PopupDuringFullscreen(rawValue: value) ?? .smart
        case "tiling_drag":
            let first = try literal(&s, falseWords + ["modifier", "titlebar"])
            guard let mode = TilingDragMode(rawValue: first) else {
                config.tilingDrag = []
                break
            }
            var modes = [mode]
            while case .literal(let next) = try s.next(.literal("modifier"), .literal("titlebar"), .end) {
                if let mode = TilingDragMode(rawValue: next), !modes.contains(mode) { modes.append(mode) }
            }
            config.tilingDrag = modes
            return true
        case "exec_always", "exec":
            var noStartupID = false
            while true {
                if case .string(let command) = try s.next(.literal("--no-startup-id"), .string) {
                    config.exec.append(ExecEntry(command: command, noStartupID: noStartupID,
                                                 always: keyword == "exec_always", location: line.location))
                    break
                }
                noStartupID = true
            }
        case "client.background":
            let start = s.position
            let value = try word(&s)
            if let color = Color(hex: value) { config.colors.background = color }
            else { report(line, column: column(s, start), "Invalid colour \"\(value)\" (expected #rrggbb or #rrggbbaa)") }
        case "client.focused_inactive", "client.focused_tab_title", "client.focused", "client.unfocused",
             "client.urgent", "client.placeholder":
            try clientColor(&s, line, keyword)
            return true
        case "gaps":
            try gaps(&s, line, workspace: nil)
            return true
        case "smart_borders":
            let value = try literal(&s, ["no_gaps"] + trueWords + falseWords)
            config.smartBorders = value == "no_gaps" ? .noGaps : isTrueWord(value) ? .on : .off
        case "smart_gaps":
            let value = try literal(&s, ["inverse_outer"] + trueWords + falseWords)
            config.smartGaps = value == "inverse_outer" ? .inverseOuter : isTrueWord(value) ? .on : .off
        case "output":
            try reserve(&s)
            return true
        case "on":
            let event = try literal(&s, EventHook.Event.allCases.map(\.rawValue))
            _ = try s.next(.literal("exec"))
            config.eventHooks.append(EventHook(event: EventHook.Event(rawValue: event) ?? .tick,
                                               command: try string(&s), location: line.location))
        case "start_at_login":
            config.startAtLogin = isTrueWord(try literal(&s, trueWords + falseWords))
        case "tab_bars":
            config.tabBars = isTrueWord(try literal(&s, trueWords + falseWords))
        case "accordion_padding":
            let value = try number(&s)
            let start = s.tokenStart
            _ = try s.next(.end)
            if value >= 0 {
                config.accordionPadding = value
            } else {
                report(line, column: column(s, start), "accordion_padding must be a non-negative integer")
            }
            return true
        case "animation_duration":
            let value = try number(&s)
            let start = s.tokenStart
            _ = try s.next(.end)
            if (0...1000).contains(value) {
                config.animationDuration = value
            } else {
                report(line, column: column(s, start), "animation_duration must be between 0 and 1000 milliseconds")
            }
            return true
        case "trackpad_swipe_natural", "trackpad_swipe_wrap":
            let value = try word(&s)
            let start = s.tokenStart
            _ = try s.next(.end)
            if isTrueWord(value) {
                if keyword == "trackpad_swipe_natural" { config.trackpadSwipeNatural = true }
                else { config.trackpadSwipeWrap = true }
            } else if isFalseWord(value) {
                if keyword == "trackpad_swipe_natural" { config.trackpadSwipeNatural = false }
                else { config.trackpadSwipeWrap = false }
            } else {
                report(line, column: column(s, start), "Invalid \(keyword) \"\(value)\" (expected yes/no or true/false)")
            }
            return true
        case "trackpad_swipe":
            let value = try word(&s)
            let start = s.tokenStart
            _ = try s.next(.end)
            guard let mode = TrackpadSwipe(rawValue: value.lowercased()) else {
                report(line, column: column(s, start), "Invalid trackpad_swipe \"\(value)\" (expected \"off\", \"3-finger\", or \"4-finger\")")
                return true
            }
            config.trackpadSwipe = mode
            return true
        default: // hide_method
            config.hideMethod = HideMethod(rawValue: try literal(&s, "auto", "stage", "space", "corner")) ?? .auto
        }
        return false
    }

    // MARK: - Token helpers

    private func string(_ s: inout Scanner) throws(ScanError) -> String {
        guard case .string(let value) = try s.next(.string) else { return "" }
        return value
    }

    private func word(_ s: inout Scanner) throws(ScanError) -> String {
        guard case .word(let value) = try s.next(.word) else { return "" }
        return value
    }

    private func number(_ s: inout Scanner) throws(ScanError) -> Int {
        guard case .number(let value) = try s.next(.number) else { return 0 }
        return value
    }

    private func literal(_ s: inout Scanner, _ literals: [String]) throws(ScanError) -> String {
        guard case .literal(let value) = try s.next(Token.literals(literals)) else { return "" }
        return value
    }

    private func literal(_ s: inout Scanner, _ literals: String...) throws(ScanError) -> String {
        try literal(&s, literals)
    }

    /// i3's `eval_boolstr` on a word: the true words are true, anything else false. A word that is neither a
    /// true nor a false word is taken as false with a warning.
    private mutating func boolean(_ s: inout Scanner, _ line: LineContext) throws(ScanError) -> Bool {
        let start = s.position
        let value = try word(&s)
        if !isTrueWord(value) && !isFalseWord(value) {
            warn(line, column: column(s, start), "\"\(value)\" is not a boolean (yes/no); taken as no")
        }
        return isTrueWord(value)
    }

    /// `[criteria]`, the opening bracket included.
    private func criteria(_ s: inout Scanner) throws(ScanError) -> Criteria {
        _ = try s.next(.literal("["))
        return try Criteria.parseCriteria(&s)
    }

    /// Modifier names as blank- or `+`-separated words, to the end of the line. Nil (after reporting) when a
    /// name is not a macOS modifier.
    private mutating func modifierWords(_ s: inout Scanner, _ line: LineContext,
                                        start: Int) throws(ScanError) -> ModifierSet? {
        var names: [String] = []
        var tokens: [Token] = [.word]
        while case .word(let word) = try s.next(tokens) {
            names += word.split(separator: "+").map(String.init)
            tokens = [.word, .end]
        }
        return modifiers(names, line, column: column(s, start))
    }

    private mutating func modifiers(_ names: [String], _ line: LineContext, column: Int) -> ModifierSet? {
        do {
            return try ConfigParser.parseModifiers(names)
        } catch {
            report(line, column: column, error.message)
            return nil
        }
    }

    // MARK: - Directives

    private mutating func modeHeader(_ s: inout Scanner, _ line: LineContext,
                                     _ state: inout FileState) throws(ScanError) {
        var pango = false
        while true {
            let start = s.position
            switch try s.next(.literal("--pango_markup"), .word) {
            case .word(let name):
                state.blockStart = line.number
                guard name != BindingMode.defaultName else {
                    report(line, column: column(s, start), "You cannot use the name \(name) for your mode")
                    state.context = .modeBrace(nil)
                    return
                }
                if let index = config.modes.firstIndex(where: { $0.name == name }) {
                    config.modes[index].pangoMarkup = config.modes[index].pangoMarkup || pango
                    state.context = .modeBrace(index)
                } else {
                    config.modes.append(BindingMode(name: name, pangoMarkup: pango))
                    state.context = .modeBrace(config.modes.count - 1)
                }
                return
            default:
                pango = true
            }
        }
    }

    private mutating func mode(_ s: inout Scanner, _ line: LineContext, _ index: Int?,
                               _ state: inout FileState) throws(ScanError) -> Bool {
        let tokens: [Token] = [.end] + Token.literals("#", "set", "bindsym", "bindcode", "bind", "}")
        guard case .literal(let keyword) = try s.next(tokens) else { return true }
        switch keyword {
        case "#", "set":
            _ = s.rest()
            return true
        case "}":
            state.context = .initial
            state.blockStart = nil
        default:
            try binding(&s, line, keyword: keyword, mode: index)
        }
        return false
    }

    static let bindingFlags = ["--release", "--border", "--whole-window", "--exclude-titlebar", "--locked",
                               "--to-code", "--no-repeat"]

    private mutating func binding(_ s: inout Scanner, _ line: LineContext, keyword: String,
                                  mode: Int?) throws(ScanError) {
        var options: Binding.Options = []
        func flag(_ text: String) {
            switch text {
            case "--release": options.insert(.release)
            case "--border": options.insert(.border)
            case "--whole-window": options.insert(.wholeWindow)
            case "--exclude-titlebar": options.insert(.excludeTitlebar)
            case "--locked": options.insert(.locked)
            case "--to-code": options.insert(.toCode)
            default: options.insert(.noRepeat)
            }
        }
        var key = ""
        var keyStart = 0
        keyLoop: while true {
            switch try s.next(Token.literals(Self.bindingFlags) + [.word]) {
            case .literal(let text): flag(text)
            case .word(let text):
                key = text
                keyStart = s.tokenStart
                break keyLoop
            default: break keyLoop
            }
        }
        var command = ""
        var commandStart = 0
        commandLoop: while true {
            switch try s.next(Token.literals(Self.bindingFlags) + [.string]) {
            case .literal(let text): flag(text)
            case .string(let text):
                command = text
                commandStart = s.tokenStart + (s.input[s.tokenStart] == Byte.quote ? 1 : 0)
                break commandLoop
            default: break commandLoop
            }
        }

        let keyColumn = column(s, keyStart)
        let parsedChord: (modifiers: ModifierSet, trigger: Binding.Trigger)
        do {
            parsedChord = try ConfigParser.parseChord(key, isKeycode: keyword != "bindsym")
        } catch {
            report(line, column: keyColumn, error.message)
            return
        }
        guard let commands = parseCommand(command, line, column: column(s, commandStart)) else { return }
        guard let mode else { return }
        config.modes[mode].bindings.append(Binding(trigger: parsedChord.trigger, modifiers: parsedChord.modifiers,
                                                   options: options, command: command, commands: commands,
                                                   location: line.location))
    }

    /// Parses a command from the config, reporting a failure on the config line. `column` is where the
    /// command starts on the line.
    private mutating func parseCommand(_ command: String, _ line: LineContext, column: Int) -> CommandList? {
        do {
            return try CommandParser.parse(command)
        } catch {
            report(line, column: column + error.position, "Invalid command \"\(command)\": \(error.message)")
            return nil
        }
    }

    private mutating func borderSetting(_ s: inout Scanner) throws(ScanError) -> BorderSetting {
        switch try literal(&s, "normal", "pixel", "1pixel", "none") {
        case "1pixel":
            _ = try s.next(.end)
            return BorderSetting(style: .pixel, width: 1)
        case "none":
            _ = try s.next(.end)
            return BorderSetting(style: .none, width: 0)
        case let style:
            let borderStyle: BorderStyle = style == "normal" ? .normal : .pixel
            guard case .number(let width) = try s.next(.end, .number) else {
                return BorderSetting(style: borderStyle, width: 2)
            }
            while case .literal = try s.next(.literal("px"), .end) {}
            return BorderSetting(style: borderStyle, width: width)
        }
    }

    private mutating func forWindow(_ s: inout Scanner, _ line: LineContext) throws(ScanError) {
        let criteria = try criteria(&s)
        let start = s.position
        let command = try string(&s)
        let commandStart = s.tokenStart + (s.input[s.tokenStart] == Byte.quote ? 1 : 0)
        guard !criteria.isEmpty else {
            report(line, column: column(s, start), "Match is empty, ignoring this for_window statement")
            return
        }
        guard let commands = parseCommand(command, line, column: column(s, commandStart)) else { return }
        config.forWindow.append(ForWindowRule(criteria: criteria, command: command, commands: commands,
                                              location: line.location))
    }

    private mutating func assign(_ s: inout Scanner, _ line: LineContext) throws(ScanError) {
        let criteria = try criteria(&s)
        var target: Assignment.Target?
        while target == nil {
            switch try s.next(Token.literals("→", "output", "workspace", "number") + [.string]) {
            case .literal("output"): target = .output(try string(&s))
            case .literal("number"):
                let start = s.position
                let number = try string(&s)
                guard Lex.workspaceNumber(number) != nil else {
                    report(line, column: column(s, start), "Could not parse initial part of \"\(number)\" as a number.")
                    return
                }
                target = .workspaceNumber(number)
            case .string(let workspace): target = .workspace(workspace)
            default: continue
            }
        }
        if criteria.isEmpty {
            report(line, column: 1, "Match is empty, ignoring this assignment")
        } else if criteria.hasWindowMode {
            report(line, column: 1, "Assignments using window mode (floating/tiling) are not supported")
        } else if let target {
            config.assignments.append(Assignment(criteria: criteria, target: target, location: line.location))
        }
    }

    private mutating func clientColor(_ s: inout Scanner, _ line: LineContext, _ keyword: String) throws(ScanError) {
        var words: [(String, Int)] = []
        for _ in 0..<3 {
            let value = try word(&s)
            words.append((value, s.tokenStart))
        }
        for _ in 0..<2 {
            guard case .word(let value) = try s.next(.word, .end) else { break }
            words.append((value, s.tokenStart))
        }
        if words.count == 5 { _ = try s.next(.end) }
        var colors: [Color] = []
        for (value, start) in words {
            guard let color = Color(hex: value) else {
                report(line, column: column(s, start), "Invalid colour \"\(value)\" (expected #rrggbb or #rrggbbaa)")
                return
            }
            colors.append(color)
        }
        func apply(_ existing: ColorClass) -> ColorClass {
            ColorClass(border: colors[0], background: colors[1], text: colors[2],
                       indicator: colors.count > 3 ? colors[3] : existing.indicator,
                       childBorder: colors.count > 4 ? colors[4] : colors[1])
        }
        switch keyword {
        case "client.focused": config.colors.focused = apply(config.colors.focused)
        case "client.focused_inactive": config.colors.focusedInactive = apply(config.colors.focusedInactive)
        case "client.unfocused": config.colors.unfocused = apply(config.colors.unfocused)
        case "client.urgent": config.colors.urgent = apply(config.colors.urgent)
        case "client.placeholder": config.colors.placeholder = apply(config.colors.placeholder)
        default:
            if colors.count > 3 {
                warn(line, column: column(s, words[3].1),
                     "indicator and child_border colors have no effect for client.focused_tab_title")
            }
            config.colors.focusedTabTitle = apply(config.colors.focusedTabTitle ?? config.colors.focused)
        }
    }

    /// `gaps <side> <px> [px]`, global or after `workspace <name>`.
    private mutating func gaps(_ s: inout Scanner, _ line: LineContext, workspace: String?) throws(ScanError) {
        let scope = GapsType(rawValue: try literal(&s, GapsType.allCases.map(\.rawValue))) ?? .inner
        let value = try number(&s)
        while case .literal = try s.next(.literal("px"), .end) {}
        if let workspace {
            var entry = config.workspaceGaps.first { $0.workspace.lowercased() == workspace.lowercased() }
                ?? WorkspaceGaps(workspace: workspace)
            switch scope {
            case .inner: entry.inner = value
            case .outer: (entry.top, entry.right, entry.bottom, entry.left) = (value, value, value, value)
            case .horizontal: (entry.right, entry.left) = (value, value)
            case .vertical: (entry.top, entry.bottom) = (value, value)
            case .top: entry.top = value
            case .right: entry.right = value
            case .bottom: entry.bottom = value
            case .left: entry.left = value
            }
            if let index = config.workspaceGaps.firstIndex(where: { $0.workspace.lowercased() == workspace.lowercased() }) {
                config.workspaceGaps[index] = entry
            } else {
                config.workspaceGaps.append(entry)
            }
            return
        }
        ConfigParser.applyGap(scope, value: value, to: &config.gaps)
    }

    /// `workspace <name> output <outputs...>` or `workspace <name> gaps ...`.
    private mutating func workspaceDirective(_ s: inout Scanner, _ line: LineContext) throws(ScanError) -> Bool {
        let workspace = try word(&s)
        if case .literal("gaps") = try s.next(.literal("output"), .literal("gaps")) {
            try gaps(&s, line, workspace: workspace)
            return true
        }
        var outputs: [String] = []
        while case .word(let output) = try s.next(.word, .end) { outputs.append(output) }
        guard !outputs.isEmpty else { return true }
        if config.workspaceOutputs.contains(where: { $0.workspace.lowercased() == workspace.lowercased() }) {
            report(line, column: 1, "You have a duplicate workspace assignment for workspace \"\(workspace)\"")
            return true
        }
        config.workspaceOutputs.append(TreeSettings.WorkspaceAssignment(workspace: workspace, outputs: outputs))
        return true
    }

    /// ring's `output <name> reserve top|right|bottom|left <px> [px]`.
    private mutating func reserve(_ s: inout Scanner) throws(ScanError) {
        let output = try word(&s)
        _ = try s.next(.literal("reserve"))
        let side = try literal(&s, "top", "right", "bottom", "left")
        let value = try number(&s)
        while case .literal = try s.next(.literal("px"), .end) {}
        var gaps = config.reserved[output] ?? .zero
        switch side {
        case "top": gaps.top = value
        case "right": gaps.right = value
        case "bottom": gaps.bottom = value
        default: gaps.left = value
        }
        config.reserved[output] = gaps
    }

    // MARK: - Bar blocks

    static let barTokens: [Token] = [.end] + Token.literals(
        "#", "set", "i3bar_command", "status_command", "socket_path", "mode", "hidden_state", "id", "modifier",
        "wheel_up_cmd", "wheel_down_cmd", "bindsym", "position", "output", "tray_output", "tray_padding", "font",
        "separator_symbol", "binding_mode_indicator", "workspace_buttons", "workspace_min_width",
        "strip_workspace_numbers", "strip_workspace_name", "verbose", "height", "padding", "colors", "}")

    private mutating func bar(_ s: inout Scanner, _ line: LineContext, _ index: Int,
                              _ state: inout FileState) throws(ScanError) -> Bool {
        guard case .literal(let keyword) = try s.next(Self.barTokens) else { return true }
        switch keyword {
        case "#", "set":
            _ = s.rest()
            return true
        case "i3bar_command": config.bars[index].i3barCommand = try string(&s)
        case "status_command": config.bars[index].statusCommand = try string(&s)
        case "socket_path": config.bars[index].socketPath = try string(&s)
        case "mode":
            config.bars[index].mode = BarConfig.Mode(rawValue: try literal(&s, "dock", "hide", "invisible")) ?? .dock
        case "hidden_state":
            config.bars[index].hiddenState = BarConfig.HiddenState(rawValue: try literal(&s, "hide", "show")) ?? .hide
        case "id": config.bars[index].id = try word(&s)
        case "modifier":
            let start = s.position
            switch try s.next(.literal("off"), .literal("none"), .string) {
            case .string(let text):
                let names = text.split(whereSeparator: { $0 == "+" || $0 == " " || $0 == "\t" }).map(String.init)
                if let modifiers = modifiers(names, line, column: column(s, start)) {
                    config.bars[index].modifier = modifiers
                }
            default: config.bars[index].modifier = []
            }
        case "wheel_up_cmd", "wheel_down_cmd":
            let start = s.position
            let command = try string(&s)
            let button = keyword == "wheel_up_cmd" ? 4 : 5
            warn(line, column: 1, "\(keyword) is deprecated; use \"bindsym button\(button) <command>\" instead")
            if parseCommand(command, line, column: column(s, start)) != nil {
                config.bars[index].bindings.append(.init(button: button, release: false, command: command))
            }
        case "bindsym":
            try barBinding(&s, line, index)
        case "position":
            config.bars[index].position = BarConfig.Position(rawValue: try literal(&s, "top", "bottom")) ?? .bottom
        case "output": config.bars[index].outputs.append(try word(&s))
        case "tray_output": config.bars[index].trayOutputs.append(try word(&s))
        case "tray_padding":
            config.bars[index].trayPadding = try pixels(&s)
            return true
        case "font": config.bars[index].font = try string(&s)
        case "separator_symbol": config.bars[index].separatorSymbol = try string(&s)
        case "binding_mode_indicator": config.bars[index].bindingModeIndicator = try boolean(&s, line)
        case "workspace_buttons": config.bars[index].workspaceButtons = try boolean(&s, line)
        case "workspace_min_width":
            config.bars[index].workspaceMinWidth = try pixels(&s)
            return true
        case "strip_workspace_numbers": config.bars[index].stripWorkspaceNumbers = try boolean(&s, line)
        case "strip_workspace_name": config.bars[index].stripWorkspaceName = try boolean(&s, line)
        case "verbose": config.bars[index].verbose = try boolean(&s, line)
        case "height":
            config.bars[index].height = try pixels(&s)
            return true
        case "padding":
            config.bars[index].padding = try barPadding(&s)
            return true
        case "colors":
            state.context = .barColorsBrace(index)
        default: // }
            finishBar(index)
            state.context = .initial
            state.blockStart = nil
        }
        return false
    }

    /// `<n> [px]` to the end of the line.
    private func pixels(_ s: inout Scanner) throws(ScanError) -> Int {
        let value = try number(&s)
        while case .literal = try s.next(.literal("px"), .end) {}
        return value
    }

    /// i3's `padding`: one to four values, each optionally followed by `px`, in CSS order.
    private func barPadding(_ s: inout Scanner) throws(ScanError) -> BarConfig.Padding {
        var values = [try number(&s)]
        while true {
            let tokens: [Token] = [.literal("px")] + (values.count < 4 ? [.number] : []) + [.end]
            switch try s.next(tokens) {
            case .number(let value): values.append(value)
            case .end:
                switch values.count {
                case 1: return .init(top: values[0], right: values[0], bottom: values[0], left: values[0])
                case 2: return .init(top: values[0], right: values[1], bottom: values[0], left: values[1])
                case 3: return .init(top: values[0], right: values[1], bottom: values[2], left: values[1])
                default: return .init(top: values[0], right: values[1], bottom: values[2], left: values[3])
                }
            default: continue
            }
        }
    }

    private mutating func barBinding(_ s: inout Scanner, _ line: LineContext, _ index: Int) throws(ScanError) {
        var release = false
        var button = ""
        var buttonStart = 0
        while button.isEmpty {
            switch try s.next(.literal("--release"), .word) {
            case .word(let text):
                button = text
                buttonStart = s.tokenStart
            default: release = true
            }
        }
        var command = ""
        var commandStart = 0
        while command.isEmpty {
            switch try s.next(.literal("--release"), .string) {
            case .string(let text):
                command = text
                commandStart = s.tokenStart + (s.input[s.tokenStart] == Byte.quote ? 1 : 0)
            default: release = true
            }
        }
        guard button.lowercased().hasPrefix("button"), let number = Int(button.dropFirst(6)), number > 0 else {
            report(line, column: column(s, buttonStart), "Expected \"button<n>\" in a bar binding, got \"\(button)\"")
            return
        }
        if config.bars[index].bindings.contains(where: { $0.button == number && $0.release == release }) {
            report(line, column: column(s, buttonStart), "Duplicate bar binding for button\(number)")
            return
        }
        guard parseCommand(command, line, column: column(s, commandStart)) != nil else { return }
        config.bars[index].bindings.append(.init(button: number, release: release, command: command))
    }

    private mutating func finishBar(_ index: Int) {
        if config.bars[index].id.isEmpty { config.bars[index].id = "bar-\(finishedBars)" }
        finishedBars += 1
    }

    static let barColorTokens: [Token] = [.end] + Token.literals(
        "#", "set", "background", "statusline", "separator", "focused_background", "focused_statusline",
        "focused_separator", "focused_workspace", "active_workspace", "inactive_workspace", "urgent_workspace",
        "binding_mode", "}")

    private mutating func barColors(_ s: inout Scanner, _ line: LineContext, _ index: Int,
                                    _ state: inout FileState) throws(ScanError) -> Bool {
        guard case .literal(let keyword) = try s.next(Self.barColorTokens) else { return true }
        switch keyword {
        case "#", "set":
            _ = s.rest()
            return true
        case "}":
            state.context = .bar(index)
            return false
        case "background", "statusline", "separator", "focused_background", "focused_statusline",
             "focused_separator":
            let value = try word(&s)
            guard let color = barColor(value, line, s) else { return false }
            switch keyword {
            case "background": config.bars[index].colors.background = color
            case "statusline": config.bars[index].colors.statusline = color
            case "separator": config.bars[index].colors.separator = color
            case "focused_background": config.bars[index].colors.focusedBackground = color
            case "focused_statusline": config.bars[index].colors.focusedStatusline = color
            default: config.bars[index].colors.focusedSeparator = color
            }
            return false
        default:
            var colors: [Color] = []
            var values = [try word(&s), try word(&s)]
            if case .word(let text) = try s.next(.word, .end) {
                values.append(text)
                _ = try s.next(.end)
            }
            for value in values {
                guard let color = barColor(value, line, s) else { return true }
                colors.append(color)
            }
            var colorClass: BarColorClass
            switch keyword {
            case "focused_workspace": colorClass = config.bars[index].colors.focusedWorkspace
            case "active_workspace": colorClass = config.bars[index].colors.activeWorkspace
            case "inactive_workspace": colorClass = config.bars[index].colors.inactiveWorkspace
            case "urgent_workspace": colorClass = config.bars[index].colors.urgentWorkspace
            default: colorClass = config.bars[index].colors.bindingMode
            }
            if colors.count == 3 {
                colorClass = BarColorClass(border: colors[0], background: colors[1], text: colors[2])
            } else {
                // The old two-colour syntax: text, then background.
                colorClass.text = colors[0]
                colorClass.background = colors[1]
            }
            switch keyword {
            case "focused_workspace": config.bars[index].colors.focusedWorkspace = colorClass
            case "active_workspace": config.bars[index].colors.activeWorkspace = colorClass
            case "inactive_workspace": config.bars[index].colors.inactiveWorkspace = colorClass
            case "urgent_workspace": config.bars[index].colors.urgentWorkspace = colorClass
            default: config.bars[index].colors.bindingMode = colorClass
            }
            return true
        }
    }

    private mutating func barColor(_ value: String, _ line: LineContext, _ s: Scanner) -> Color? {
        if let color = Color(hex: value) { return color }
        report(line, column: column(s, s.tokenStart), "Invalid colour \"\(value)\" (expected #rrggbb or #rrggbbaa)")
        return nil
    }

    // MARK: - Checks after parsing

    /// i3's `check_for_duplicate_bindings`: within a mode, two bindings of the same key (keysyms compared
    /// without case), modifiers and `--release` are an error. The later one is dropped.
    private mutating func checkDuplicateBindings() {
        let texts = lineTexts
        ConfigParser.checkDuplicateBindings(in: &config, lineText: { texts[$0] ?? "" }, errors: &errors)
    }
}
