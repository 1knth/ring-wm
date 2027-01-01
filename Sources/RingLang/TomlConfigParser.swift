import Foundation
import RingModel

public enum TomlConfigParser {
    public static func parse(_ text: String, path: String = "ring.toml") -> ConfigParseResult {
        var compiler = TomlConfigCompiler(text: text, path: path)
        return compiler.compile()
    }
}

private struct NormalizedChord: Hashable {
    var modifiers: ModifierSet
    var trigger: Binding.Trigger

    init(modifiers: ModifierSet, trigger: Binding.Trigger) {
        self.modifiers = modifiers
        switch trigger {
        case .keysym(let name): self.trigger = .keysym(name.lowercased())
        case .keycode, .button: self.trigger = trigger
        }
    }
}

private struct TomlConfigCompiler {
    let path: String
    let parsed: TomlParseResult
    let applyDefaults: Bool
    let modOverride: String?
    var config = Config()
    var errors: [ConfigDiagnostic] = []
    var variables = ConfigVariables()
    var resolvedMod: String?
    var inheritDefaultKeys = true
    var userChordsByMode: [String: Set<NormalizedChord>] = [:]
    var disabledModes: Set<String> = []

    init(text: String, path: String, applyDefaults: Bool = true, modOverride: String? = nil) {
        self.path = path
        self.parsed = TomlParser.parse(text)
        self.applyDefaults = applyDefaults
        self.modOverride = modOverride
    }

    mutating func compile() -> ConfigParseResult {
        config.files.append(path)
        for error in parsed.errors {
            report(TomlLocation(line: error.line, column: error.column), error.message)
        }

        if let modOverride {
            variables.set("$mod", modOverride)
            resolvedMod = modOverride
        } else if let modEntry = parsed.root.entries.first(where: { $0.key == "mod" }) {
            compileMod(modEntry.value)
        }

        for entry in parsed.root.entries {
            switch entry.key {
            case "mod":
                continue
            case "start_at_login":
                if let value = expectBool(entry.value, key: entry.key) { config.startAtLogin = value }
            case "focus_follows_mouse":
                if let value = expectBool(entry.value, key: entry.key) { config.focusFollowsMouse = value }
            case "inherit_default_keys":
                if let value = expectBool(entry.value, key: entry.key) { inheritDefaultKeys = value }
            case "workspace_auto_back_and_forth":
                if let value = expectBool(entry.value, key: entry.key) { config.workspaceAutoBackAndForth = value }
            case "workspace_scope":
                if let raw = expectString(entry.value, key: entry.key) {
                    if let scope = WorkspaceScope(rawValue: raw.lowercased()) {
                        config.workspaceScope = scope
                    } else {
                        report(entry.value.location, "Invalid workspace_scope \"\(raw)\" (expected \"output\" or \"global\")")
                    }
                }
            case "hide_method":
                if let raw = expectString(entry.value, key: entry.key) {
                    if let method = HideMethod(rawValue: raw.lowercased()) {
                        config.hideMethod = method
                    } else {
                        report(entry.value.location, "Invalid hide_method \"\(raw)\" (expected \"auto\", \"space\", \"stage\", or \"corner\")")
                    }
                }
            case "floating_modifier":
                compileFloatingModifier(entry.value)
            case "workspace_layout":
                if let raw = expectString(entry.value, key: entry.key) {
                    switch raw.lowercased() {
                    case "default": config.workspaceLayout = .default
                    case "tabbed": config.workspaceLayout = .tabbed
                    case "stacking", "stacked": config.workspaceLayout = .stacked
                    case "accordion": config.workspaceLayout = .accordion
                    default:
                        report(entry.value.location, "Invalid workspace_layout \"\(raw)\" (expected \"default\", \"tabbed\", \"stacking\", or \"accordion\")")
                    }
                }
            case "accordion_padding":
                if let value = expectInt(entry.value, key: entry.key) {
                    if value >= 0 {
                        config.accordionPadding = value
                    } else {
                        report(entry.value.location, "accordion_padding must be a non-negative integer")
                    }
                }
            case "animation_duration":
                if let value = expectInt(entry.value, key: entry.key) {
                    if (0...1000).contains(value) {
                        config.animationDuration = value
                    } else {
                        report(entry.value.location, "animation_duration must be between 0 and 1000 milliseconds")
                    }
                }
            case "trackpad_swipe":
                if let raw = expectString(entry.value, key: entry.key) {
                    if let mode = TrackpadSwipe(rawValue: raw.lowercased()) {
                        config.trackpadSwipe = mode
                    } else {
                        report(entry.value.location, "Invalid trackpad_swipe \"\(raw)\" (expected \"off\", \"3-finger\", or \"4-finger\")")
                    }
                }
            case "trackpad_swipe_natural":
                if let value = expectBool(entry.value, key: entry.key) { config.trackpadSwipeNatural = value }
            case "trackpad_swipe_wrap":
                if let value = expectBool(entry.value, key: entry.key) { config.trackpadSwipeWrap = value }
            case "default_orientation":
                if let raw = expectString(entry.value, key: entry.key) {
                    if let orientation = TreeSettings.DefaultOrientation(rawValue: raw.lowercased()) {
                        config.defaultOrientation = orientation
                    } else {
                        report(entry.value.location, "Invalid default_orientation \"\(raw)\" (expected \"auto\", \"horizontal\", or \"vertical\")")
                    }
                }
            case "focus_wrapping":
                if let raw = expectString(entry.value, key: entry.key) {
                    switch raw.lowercased() {
                    case "yes": config.focusWrapping = .yes
                    case "no": config.focusWrapping = .no
                    case "force": config.focusWrapping = .force
                    case "workspace": config.focusWrapping = .workspace
                    default:
                        report(entry.value.location, "Invalid focus_wrapping \"\(raw)\" (expected \"yes\", \"no\", \"force\", or \"workspace\")")
                    }
                }
            case "tiling_drag":
                compileTilingDrag(entry.value)
            case "exec":
                compileExec(entry.value, always: false)
            case "exec_always":
                compileExec(entry.value, always: true)
            case "ipc_socket":
                if let value = expectString(entry.value, key: entry.key) { config.ipcSocket = value }
            case "gaps":
                if let table = expectTable(entry.value, key: entry.key) { compileGaps(table) }
            case "borders":
                if let table = expectTable(entry.value, key: entry.key) { compileBorders(table) }
            case "output":
                if let table = expectTable(entry.value, key: entry.key) { compileOutputs(table) }
            case "workspace_output":
                if let table = expectTable(entry.value, key: entry.key) { compileWorkspaceOutputs(table) }
            case "rule":
                guard case .tableArray(let rules, _) = entry.value else {
                    report(entry.value.location, "\"rule\" must be an array of tables ([[rule]])")
                    continue
                }
                for rule in rules { compileRule(rule) }
            case "keys":
                if let table = expectTable(entry.value, key: entry.key) { compileBindings(table, modeIndex: 0) }
            case "mode":
                if let table = expectTable(entry.value, key: entry.key) { compileModes(table) }
            default:
                report(entry.keyLocation, "Unknown config key \"\(entry.key)\"")
            }
        }

        let lines = parsed.lines
        ConfigParser.checkDuplicateBindings(
            in: &config,
            lineText: { location in
                guard location.line > 0, location.line <= lines.count else { return "" }
                return lines[location.line - 1]
            },
            errors: &errors
        )
        if applyDefaults && inheritDefaultKeys {
            mergeDefaultBindings()
        }
        return ConfigParseResult(config: config, errors: errors, warnings: [])
    }

    private mutating func compileMod(_ value: TomlValue) {
        guard let raw = expectString(value, key: "mod") else { return }
        let names = splitModifierNames(raw)
        guard !names.isEmpty else {
            report(value.location, "Invalid mod value \"\(raw)\" (expected a modifier such as \"Alt\" or \"Cmd\")")
            return
        }
        do {
            _ = try ConfigParser.parseModifiers(names)
            let joined = names.joined(separator: "+")
            variables.set("$mod", joined)
            resolvedMod = joined
        } catch {
            report(value.location, error.message)
        }
    }

    private mutating func compileFloatingModifier(_ value: TomlValue) {
        guard let raw = expectString(value, key: "floating_modifier") else { return }
        let expanded = variables.substitute(raw)
        let names = splitModifierNames(expanded)
        guard !names.isEmpty else {
            report(value.location, "Invalid floating_modifier \"\(raw)\"")
            return
        }
        do {
            config.floatingModifier = try ConfigParser.parseModifiers(names)
        } catch {
            report(value.location, error.message)
        }
    }

    private mutating func compileTilingDrag(_ value: TomlValue) {
        switch value {
        case .bool(let enabled, _):
            config.tilingDrag = enabled ? [.modifier, .titlebar] : []
        case .array(let items, _):
            var modes: [TilingDragMode] = []
            for item in items {
                guard case .string(let raw, let loc) = item else {
                    report(item.location, "tiling_drag entries must be strings (\"modifier\" or \"titlebar\")")
                    continue
                }
                guard let mode = TilingDragMode(rawValue: raw.lowercased()) else {
                    report(loc, "Invalid tiling_drag mode \"\(raw)\" (expected \"modifier\" or \"titlebar\")")
                    continue
                }
                if !modes.contains(mode) { modes.append(mode) }
            }
            config.tilingDrag = modes
        default:
            report(value.location, "tiling_drag must be a boolean or an array of \"modifier\" / \"titlebar\"")
        }
    }

    private mutating func compileExec(_ value: TomlValue, always: Bool) {
        let key = always ? "exec_always" : "exec"
        switch value {
        case .string(let command, let loc):
            config.exec.append(ExecEntry(command: command, noStartupID: false, always: always, location: sourceLocation(loc)))
        case .array(let items, _):
            for item in items {
                guard case .string(let command, let loc) = item else {
                    report(item.location, "\(key) entries must be strings")
                    continue
                }
                config.exec.append(ExecEntry(command: command, noStartupID: false, always: always, location: sourceLocation(loc)))
            }
        default:
            report(value.location, "\(key) must be a string or an array of strings")
        }
    }

    private mutating func compileGaps(_ table: TomlTable) {
        for entry in table.entries {
            if entry.key == "smart" {
                guard let raw = expectString(entry.value, key: "gaps.smart") else { continue }
                switch raw.lowercased() {
                case "off": config.smartGaps = .off
                case "on": config.smartGaps = .on
                case "inverse_outer": config.smartGaps = .inverseOuter
                default:
                    report(entry.value.location, "Invalid gaps.smart \"\(raw)\" (expected \"off\", \"on\", or \"inverse_outer\")")
                }
                continue
            }
            guard let scope = GapsType(rawValue: entry.key) else {
                report(entry.keyLocation, "Unknown key \"\(entry.key)\" in [gaps]")
                continue
            }
            guard let pixels = expectInt(entry.value, key: "gaps.\(entry.key)") else { continue }
            ConfigParser.applyGap(scope, value: pixels, to: &config.gaps)
        }
    }

    private mutating func compileBorders(_ table: TomlTable) {
        var style: BorderStyle?
        var width: Int?
        var floatingStyle: BorderStyle?
        var floatingWidth: Int?

        for entry in table.entries {
            switch entry.key {
            case "style":
                if let parsed = parseBorderStyle(entry.value, key: "borders.style") { style = parsed }
            case "width":
                if let value = expectInt(entry.value, key: "borders.width") { width = value }
            case "floating_style":
                if let parsed = parseBorderStyle(entry.value, key: "borders.floating_style") { floatingStyle = parsed }
            case "floating_width":
                if let value = expectInt(entry.value, key: "borders.floating_width") { floatingWidth = value }
            case "smart":
                if let raw = expectString(entry.value, key: "borders.smart") {
                    switch raw.lowercased() {
                    case "off": config.smartBorders = .off
                    case "on": config.smartBorders = .on
                    case "no_gaps": config.smartBorders = .noGaps
                    default:
                        report(entry.value.location, "Invalid borders.smart \"\(raw)\" (expected \"off\", \"on\", or \"no_gaps\")")
                    }
                }
            case "hide_edge":
                if let raw = expectString(entry.value, key: "borders.hide_edge") {
                    if let value = TreeSettings.HideEdgeBorders(rawValue: raw.lowercased()) {
                        config.hideEdgeBorders = value
                    } else {
                        report(
                            entry.value.location,
                            "Invalid borders.hide_edge \"\(raw)\" (expected \"none\", \"vertical\", \"horizontal\", \"both\", \"smart\", or \"smart_no_gaps\")"
                        )
                    }
                }
            case "focused":
                if let color = parseColor(entry.value, key: "borders.focused") {
                    config.colors.focused.childBorder = color
                }
            case "unfocused":
                if let color = parseColor(entry.value, key: "borders.unfocused") {
                    config.colors.unfocused.childBorder = color
                    config.colors.unfocused.indicator = color
                }
            case "inactive":
                if let color = parseColor(entry.value, key: "borders.inactive") {
                    config.colors.focusedInactive.childBorder = color
                    config.colors.focusedInactive.indicator = color
                }
            case "urgent":
                if let color = parseColor(entry.value, key: "borders.urgent") {
                    config.colors.urgent.childBorder = color
                    config.colors.urgent.indicator = color
                }
            case "indicator":
                if let color = parseColor(entry.value, key: "borders.indicator") {
                    config.colors.focused.indicator = color
                }
            default:
                report(entry.keyLocation, "Unknown key \"\(entry.key)\" in [borders]")
            }
        }

        if let style {
            config.defaultBorder = BorderSetting(style: style, width: style == .none ? 0 : (width ?? 2))
        } else if let width {
            config.defaultBorder.width = width
        }

        if let floatingStyle {
            config.defaultFloatingBorder = BorderSetting(
                style: floatingStyle,
                width: floatingStyle == .none ? 0 : (floatingWidth ?? 2)
            )
        } else if let floatingWidth {
            config.defaultFloatingBorder.width = floatingWidth
        }
    }

    private mutating func compileOutputs(_ table: TomlTable) {
        for outputEntry in table.entries {
            guard let outputTable = expectTable(outputEntry.value, key: "output.\(outputEntry.key)") else { continue }
            for field in outputTable.entries {
                guard field.key == "reserve" else {
                    report(field.keyLocation, "Unknown key \"\(field.key)\" in [output.\(outputEntry.key)]")
                    continue
                }
                guard let reserveTable = expectTable(field.value, key: "output.\(outputEntry.key).reserve") else { continue }
                var gaps = config.reserved[outputEntry.key] ?? .zero
                for side in reserveTable.entries {
                    guard let pixels = expectInt(side.value, key: "output.\(outputEntry.key).reserve.\(side.key)") else { continue }
                    switch side.key {
                    case "top": gaps.top = pixels
                    case "right": gaps.right = pixels
                    case "bottom": gaps.bottom = pixels
                    case "left": gaps.left = pixels
                    default:
                        report(side.keyLocation, "Unknown key \"\(side.key)\" in [output.\(outputEntry.key).reserve]")
                    }
                }
                config.reserved[outputEntry.key] = gaps
            }
        }
    }

    private mutating func compileWorkspaceOutputs(_ table: TomlTable) {
        for entry in table.entries {
            let workspace = entry.key
            if config.workspaceOutputs.contains(where: { $0.workspace.lowercased() == workspace.lowercased() }) {
                report(entry.keyLocation, "Duplicate workspace_output entry for workspace \"\(workspace)\"")
                continue
            }
            let outputs: [String]
            switch entry.value {
            case .string(let output, _):
                outputs = [output]
            case .array(let items, let loc):
                var parsedOutputs: [String] = []
                for item in items {
                    guard case .string(let output, _) = item else {
                        report(item.location, "workspace_output entries must be strings")
                        continue
                    }
                    parsedOutputs.append(output)
                }
                if parsedOutputs.isEmpty {
                    report(loc, "workspace_output for \"\(workspace)\" cannot be empty")
                    continue
                }
                outputs = parsedOutputs
            default:
                report(entry.value.location, "workspace_output value must be a string or an array of strings")
                continue
            }
            config.workspaceOutputs.append(TreeSettings.WorkspaceAssignment(workspace: workspace, outputs: outputs))
        }
    }

    private mutating func compileRule(_ table: TomlTable) {
        var appIDs: [(String, TomlLocation)] = []
        var baseCriteria = Criteria()
        var floating: (Bool, TomlLocation)?
        var workspace: (String, TomlLocation)?
        var output: (String, TomlLocation)?
        var border: (String, TomlLocation)?
        var commands: [(String, TomlLocation)] = []
        var hadCriteriaKey = false
        var hadActionKey = false

        for entry in table.entries {
            switch entry.key {
            case "app_id":
                hadCriteriaKey = true
                switch entry.value {
                case .string(let raw, let loc):
                    appIDs.append((raw, loc))
                case .array(let items, let loc):
                    if items.isEmpty {
                        report(loc, "rule.app_id cannot be empty")
                    }
                    for item in items {
                        guard case .string(let raw, let itemLoc) = item else {
                            report(item.location, "rule.app_id entries must be strings")
                            continue
                        }
                        appIDs.append((raw, itemLoc))
                    }
                default:
                    report(entry.value.location, "rule.app_id must be a string or an array of strings")
                }
            case "title", "window_role", "window_type", "class":
                hadCriteriaKey = true
                guard let raw = expectString(entry.value, key: "rule.\(entry.key)") else { continue }
                do {
                    baseCriteria.add(try Criterion.make(key: entry.key, value: raw))
                } catch {
                    report(entry.value.location, error.message)
                }
            case "floating":
                hadActionKey = true
                if let value = expectBool(entry.value, key: "rule.floating") {
                    floating = (value, entry.value.location)
                }
            case "workspace":
                hadActionKey = true
                if let value = expectString(entry.value, key: "rule.workspace") {
                    workspace = (value, entry.value.location)
                }
            case "output":
                hadActionKey = true
                if let value = expectString(entry.value, key: "rule.output") {
                    output = (value, entry.value.location)
                }
            case "border":
                hadActionKey = true
                if let value = expectString(entry.value, key: "rule.border") {
                    border = (value, entry.value.location)
                }
            case "command":
                hadActionKey = true
                if let joined = parseCommandValue(entry.value, key: "rule.command") {
                    commands.append((joined, entry.value.location))
                }
            default:
                report(entry.keyLocation, "Unknown key \"\(entry.key)\" in [[rule]]")
            }
        }

        if !hadCriteriaKey {
            report(table.location, "Rule has no matching criteria")
            return
        }
        if !hadActionKey {
            report(table.location, "Rule has no action (expected floating, workspace, output, border, or command)")
            return
        }

        var criteriaList: [Criteria] = []
        if appIDs.isEmpty {
            if !baseCriteria.isEmpty { criteriaList.append(baseCriteria) }
        } else {
            for (raw, loc) in appIDs {
                let pattern = Self.appIDPattern(raw)
                do {
                    var item = baseCriteria
                    item.add(try Criterion.make(key: "app_id", value: pattern))
                    criteriaList.append(item)
                } catch {
                    report(loc, error.message)
                }
            }
        }
        guard !criteriaList.isEmpty else { return }

        var forWindowActions: [(String, TomlLocation)] = []
        if let (enabled, loc) = floating {
            forWindowActions.append((enabled ? "floating enable" : "floating disable", loc))
        }
        if let (value, loc) = border {
            forWindowActions.append(("border \(value)", loc))
        }
        forWindowActions += commands

        for (text, loc) in forWindowActions {
            guard let parsed = parseCommand(text, at: loc) else { continue }
            for criteria in criteriaList {
                config.forWindow.append(ForWindowRule(criteria: criteria, command: text, commands: parsed, location: sourceLocation(loc)))
            }
        }

        if let (ws, loc) = workspace {
            let target: Assignment.Target = Lex.workspaceNumber(ws) != nil ? .workspaceNumber(ws) : .workspace(ws)
            for criteria in criteriaList {
                config.assignments.append(Assignment(criteria: criteria, target: target, location: sourceLocation(loc)))
            }
        }

        if let (targetOutput, loc) = output {
            for criteria in criteriaList {
                config.assignments.append(Assignment(criteria: criteria, target: .output(targetOutput), location: sourceLocation(loc)))
            }
        }
    }

    private mutating func compileModes(_ table: TomlTable) {
        for entry in table.entries {
            let name = entry.key
            guard name != BindingMode.defaultName else {
                report(entry.keyLocation, "You cannot use the name \(name) for your mode")
                continue
            }
            if case .bool(false, _) = entry.value {
                disabledModes.insert(name)
                continue
            }
            guard let modeTable = expectTable(entry.value, key: "mode.\(name)") else { continue }
            let modeIndex: Int
            if let existing = config.modes.firstIndex(where: { $0.name == name }) {
                modeIndex = existing
            } else {
                config.modes.append(BindingMode(name: name))
                modeIndex = config.modes.count - 1
            }
            compileBindings(modeTable, modeIndex: modeIndex)
        }
    }

    private mutating func compileBindings(_ table: TomlTable, modeIndex: Int) {
        let modeName = config.modes[modeIndex].name
        for entry in table.entries {
            let chord = variables.substitute(entry.key)
            let parsedChord: (modifiers: ModifierSet, trigger: Binding.Trigger)
            do {
                parsedChord = try ConfigParser.parseChord(chord)
            } catch {
                report(entry.keyLocation, error.message)
                continue
            }
            userChordsByMode[modeName, default: []].insert(
                NormalizedChord(modifiers: parsedChord.modifiers, trigger: parsedChord.trigger)
            )
            if case .bool(false, _) = entry.value {
                continue
            }
            guard let commandText = parseCommandValue(entry.value, key: entry.key),
                  let commands = parseCommand(commandText, at: entry.value.location) else {
                continue
            }
            config.modes[modeIndex].bindings.append(
                Binding(
                    trigger: parsedChord.trigger,
                    modifiers: parsedChord.modifiers,
                    options: [],
                    command: commandText,
                    commands: commands,
                    location: sourceLocation(entry.keyLocation)
                )
            )
        }
    }

    private mutating func mergeDefaultBindings() {
        var defaultCompiler = TomlConfigCompiler(
            text: defaultTomlConfig,
            path: path,
            applyDefaults: false,
            modOverride: resolvedMod
        )
        let defaults = defaultCompiler.compile().config
        for defaultMode in defaults.modes {
            if disabledModes.contains(defaultMode.name) { continue }
            let modeIndex: Int
            if let existing = config.modes.firstIndex(where: { $0.name == defaultMode.name }) {
                modeIndex = existing
            } else {
                config.modes.append(BindingMode(name: defaultMode.name))
                modeIndex = config.modes.count - 1
            }
            let overridden = userChordsByMode[defaultMode.name] ?? []
            for binding in defaultMode.bindings {
                let chord = NormalizedChord(modifiers: binding.modifiers, trigger: binding.trigger)
                if !overridden.contains(chord) {
                    config.modes[modeIndex].bindings.append(binding)
                }
            }
        }
    }

    private mutating func parseCommandValue(_ value: TomlValue, key: String) -> String? {
        switch value {
        case .string(let command, let loc):
            guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                report(loc, "Empty command for \"\(key)\"")
                return nil
            }
            return command
        case .array(let items, let loc):
            var parts: [String] = []
            for item in items {
                guard case .string(let command, _) = item else {
                    report(item.location, "Command array entries for \"\(key)\" must be strings")
                    return nil
                }
                parts.append(command)
            }
            guard !parts.isEmpty else {
                report(loc, "Empty command array for \"\(key)\"")
                return nil
            }
            return parts.joined(separator: "; ")
        default:
            report(value.location, "Command for \"\(key)\" must be a string or an array of strings")
            return nil
        }
    }

    private mutating func parseCommand(_ text: String, at location: TomlLocation) -> CommandList? {
        do {
            return try CommandParser.parse(text)
        } catch {
            report(location, "Invalid command \"\(text)\": \(error.message)")
            return nil
        }
    }

    private mutating func parseBorderStyle(_ value: TomlValue, key: String) -> BorderStyle? {
        guard let raw = expectString(value, key: key) else { return nil }
        guard let style = BorderStyle(rawValue: raw.lowercased()) else {
            report(value.location, "Invalid \(key) \"\(raw)\" (expected \"none\", \"pixel\", or \"normal\")")
            return nil
        }
        return style
    }

    private mutating func parseColor(_ value: TomlValue, key: String) -> Color? {
        guard let raw = expectString(value, key: key) else { return nil }
        guard let color = Color(hex: raw) else {
            report(value.location, "Invalid color \"\(raw)\" for \(key) (expected #rrggbb or #rrggbbaa)")
            return nil
        }
        return color
    }

    private mutating func expectString(_ value: TomlValue, key: String) -> String? {
        guard case .string(let text, _) = value else {
            report(value.location, "\(key) must be a string")
            return nil
        }
        return text
    }

    private mutating func expectInt(_ value: TomlValue, key: String) -> Int? {
        guard case .int(let number, _) = value else {
            report(value.location, "\(key) must be an integer")
            return nil
        }
        return number
    }

    private mutating func expectBool(_ value: TomlValue, key: String) -> Bool? {
        guard case .bool(let flag, _) = value else {
            report(value.location, "\(key) must be a boolean")
            return nil
        }
        return flag
    }

    private mutating func expectTable(_ value: TomlValue, key: String) -> TomlTable? {
        guard case .table(let table) = value else {
            report(value.location, "\(key) must be a table")
            return nil
        }
        return table
    }

    private func splitModifierNames(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == "+" || $0 == " " || $0 == "\t" }).map(String.init)
    }

    private static func appIDPattern(_ raw: String) -> String {
        let isRegex = raw.hasPrefix("^")
            || raw.hasSuffix("$")
            || raw.contains(where: { "|()[]{}*+?\\".contains($0) })
        if isRegex { return raw }
        return "^" + raw.replacingOccurrences(of: ".", with: "\\.") + "$"
    }

    private func sourceLocation(_ loc: TomlLocation) -> SourceLocation {
        SourceLocation(file: path, line: loc.line)
    }

    private mutating func report(_ loc: TomlLocation, _ message: String) {
        let lineText = loc.line > 0 && loc.line <= parsed.lines.count ? parsed.lines[loc.line - 1] : ""
        errors.append(
            ConfigDiagnostic(
                severity: .error,
                file: path,
                line: loc.line,
                column: loc.column,
                lineText: lineText,
                message: message
            )
        )
    }
}
