import AppKit
import RingLang
import RingModel

// From the config file to what the window manager runs on. RingLang parses the file; this finds it, writes the
// default one on a first run, and turns the parts that need the machine (the displays, the fonts) into values.

struct LoadedConfig {
    /// The file that was read. Empty when ring runs on built-in defaults because none could be read or written.
    var path: String
    /// The main file's text, for `GET_CONFIG`.
    var text: String
    var config: Config
    var errors: [ConfigDiagnostic]
    var warnings: [ConfigDiagnostic]

    var theme: Theme { ConfigLoader.theme(config) }

    /// One line per problem, for the menu and the log.
    var problems: [String] {
        errors.map { "\(($0.file as NSString).lastPathComponent):\($0.line): \($0.message)" }
    }
}

enum ConfigLoader {
    /// `$XDG_CONFIG_HOME/ring/config`, or `~/.config/ring/config`.
    static func defaultPath(environment: [String: String] = ProcessInfo.processInfo.environment,
                            home: String = NSHomeDirectory()) -> String {
        let base = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.config"
        return base + "/ring/config"
    }

    /// A path as the user gave it, made absolute.
    static func absolute(_ path: String, home: String = NSHomeDirectory(),
                         directory: String = FileManager.default.currentDirectoryPath) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst(1) }
        if path.hasPrefix("/") { return path }
        return (directory as NSString).appendingPathComponent(path)
    }

    /// Reads the config. With no path given, the default file is used and written first if it does not exist.
    /// A file that cannot be read leaves ring on the default config, with the reason among the errors.
    static func load(path explicit: String?,
                     environment: [String: String] = ProcessInfo.processInfo.environment) -> LoadedConfig {
        let path = explicit.map { absolute($0) } ?? defaultPath(environment: environment)
        let manager = FileManager.default
        if explicit == nil, !manager.fileExists(atPath: path) {
            do {
                try manager.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try defaultConfig.write(toFile: path, atomically: true, encoding: .utf8)
                Log.info("wrote the default config to \(path)")
            } catch {
                Log.warn("could not write the default config to \(path): \(error.localizedDescription)")
            }
        }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            var fallback = parse(defaultConfig, path: path)
            fallback.path = ""
            fallback.errors.insert(ConfigDiagnostic(severity: .error, file: path, line: 0, column: 0, lineText: "",
                                                    message: "Could not read the config file; using the default config"), at: 0)
            return fallback
        }
        return parse(text, path: path)
    }

    static func parse(_ text: String, path: String, fileSystem: ConfigFileSystem = .live) -> LoadedConfig {
        let result = ConfigParser.parse(text, path: path, fileSystem: fileSystem)
        return LoadedConfig(path: path, text: text, config: result.config, errors: result.errors, warnings: result.warnings)
    }

    // MARK: Settings

    /// The tree's settings for a config on the displays that are connected. The config names displays loosely
    /// (`output dell reserve top 42`); the tree wants each output's exact name.
    static func treeSettings(_ config: Config, outputs: [OutputInfo]) -> TreeSettings {
        var settings = config.treeSettings
        settings.reserved = reserved(config.reserved, outputs: outputs)
        return settings
    }

    /// `reserve` entries keyed by the names of the outputs they apply to. An entry applies to the output it
    /// names exactly, to the primary output when it says `primary`, or to an output whose name contains it;
    /// of several that fit, the exact one wins, then the longest. `*` stays as the entry for every other output.
    static func reserved(_ entries: [String: Gaps], outputs: [OutputInfo]) -> [String: Gaps] {
        var resolved: [String: Gaps] = [:]
        if let everywhere = entries["*"] { resolved["*"] = everywhere }
        for output in outputs {
            let name = output.name.lowercased()
            var best: (rank: Int, gaps: Gaps)?
            for (pattern, gaps) in entries where pattern != "*" {
                let wanted = pattern.lowercased()
                let rank: Int
                if wanted == name {
                    rank = Int.max
                } else if wanted == "primary", output.isPrimary {
                    rank = Int.max - 1
                } else if name.contains(wanted) {
                    rank = wanted.count
                } else {
                    continue
                }
                if best == nil || rank > best!.rank { best = (rank, gaps) }
            }
            if let best { resolved[output.name] = best.gaps }
        }
        return resolved
    }

    // MARK: Looks

    static func theme(_ config: Config) -> Theme {
        var theme = Theme()
        theme.focused = colors(config.colors.focused)
        theme.focusedInactive = colors(config.colors.focusedInactive)
        theme.unfocused = colors(config.colors.unfocused)
        theme.urgent = colors(config.colors.urgent)
        theme.focusedTabTitle = config.colors.focusedTabTitle.map(colors)
        switch config.titleAlign {
        case .left: theme.titleAlign = .left
        case .center: theme.titleAlign = .center
        case .right: theme.titleAlign = .right
        }
        let font = font(config.font)
        theme.font = font.family
        theme.fontSize = font.size
        return theme
    }

    private static func colors(_ colors: RingLang.ColorClass) -> ThemeColors {
        ThemeColors(border: rgba(colors.border), background: rgba(colors.background), text: rgba(colors.text),
                    indicator: rgba(colors.indicator), childBorder: rgba(colors.childBorder))
    }

    static func rgba(_ color: Color) -> RGBA {
        RGBA(red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255,
             alpha: Double(color.alpha) / 255)
    }

    /// An i3 `font` value as a family and a size in points on screen. i3 sizes are points at 96 dpi, a third
    /// larger than macOS points; a size written with `px` is taken as it is. Without a `font` line the system
    /// font is used.
    static func font(_ value: String?) -> (family: String, size: CGFloat) {
        guard var text = value?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return ("system", 11) }
        if text.lowercased().hasPrefix("pango:") { text = String(text.dropFirst(6)) }
        var words = text.split(separator: " ").map(String.init)
        var size: CGFloat = 8 * 96 / 72
        if let last = words.last {
            let lowered = last.lowercased()
            if lowered.hasSuffix("px"), let pixels = Double(lowered.dropLast(2)) {
                size = CGFloat(pixels)
                words.removeLast()
            } else if let points = Double(lowered.hasSuffix("pt") ? String(lowered.dropLast(2)) : lowered) {
                size = CGFloat(points) * 96 / 72
                words.removeLast()
            }
        }
        // Pango puts style words after the family; the family is what is left of them.
        let styles: Set<String> = ["bold", "italic", "oblique", "regular", "medium", "light", "semibold", "semi-bold",
                                   "heavy", "black", "thin", "condensed", "normal", "book"]
        while let last = words.last, styles.contains(last.lowercased()) { words.removeLast() }
        let family = words.joined(separator: " ")
        return (family.isEmpty ? "system" : family, (size * 2).rounded() / 2)
    }

    // MARK: Workspaces

    /// Every workspace the config names: the ones bindings of any mode switch to (wherever in the command
    /// list), and the ones in `assign` and `workspace ... output`. In the order they appear, each once. Unlike the tree's own list this is
    /// only for listing; it does not decide what a new output's first workspace is called.
    static func mentionedWorkspaces(_ config: Config) -> [String] {
        var names: [String] = []
        func add(_ name: String) {
            if !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        func add(_ target: WorkspaceTarget) {
            switch target {
            case .name(let name), .number(let name): add(name)
            default: break
            }
        }
        for mode in config.modes {
            for binding in mode.bindings {
                for command in binding.commands.commands {
                    // Workspaces a binding goes to. One that windows are only ever sent to (a holding place
                    // for a trick) is not a workspace anyone wants a button for.
                    if case .workspace(let target, _) = command { add(target) }
                }
            }
        }
        for assignment in config.assignments {
            switch assignment.target {
            case .workspace(let name), .workspaceNumber(let name): add(name)
            case .output: break
            }
        }
        for assignment in config.workspaceOutputs { add(assignment.workspace) }
        return names
    }
}
