import Foundation

// `ring list-workspaces`, `list-windows` and `list-outputs`: one line of text per row, for shell scripts and
// bars that would rather not parse JSON. They are views of the i3 IPC replies (`GET_WORKSPACES`, `GET_TREE`,
// `GET_OUTPUTS`) and are computed in the command-line client; the running ring knows nothing about them.
//
// `--format` is text with `%{variable}` in it. `%{tab}` and `%{newline}` are those characters, and
// `%{right-padding}` pads what came before it to the widest value in that column, for tables.

struct ListingError: Error, CustomStringConvertible {
    var description: String
}

struct ListingFormat: Equatable {
    enum Part: Equatable {
        case text(String)
        case variable(String)
    }

    let parts: [Part]
    static let special = ["right-padding", "newline", "tab"]

    init(_ string: String, variables: [String]) throws {
        var parts: [Part] = []
        var text = ""
        var index = string.startIndex
        while index < string.endIndex {
            guard string[index...].hasPrefix("%{") else {
                text.append(string[index])
                index = string.index(after: index)
                continue
            }
            let nameStart = string.index(index, offsetBy: 2)
            guard let end = string[nameStart...].firstIndex(of: "}") else {
                throw ListingError(description: "unclosed '%{' in format '\(string)'")
            }
            let name = String(string[nameStart..<end])
            guard variables.contains(name) || Self.special.contains(name) else {
                let known = (variables + Self.special).map { "%{\($0)}" }.joined(separator: ", ")
                throw ListingError(description: "unknown format variable '%{\(name)}', expected one of: \(known)")
            }
            if !text.isEmpty { parts.append(.text(text)) }
            text = ""
            parts.append(.variable(name))
            index = string.index(after: end)
        }
        if !text.isEmpty { parts.append(.text(text)) }
        self.parts = parts
    }

    /// One line per row. A variable a row lacks renders empty.
    func render(_ rows: [[String: String]]) -> String {
        let cells = rows.map(cells)
        let columns = cells.map(\.count).max() ?? 0
        let widths = (0..<columns).map { column in cells.map { column < $0.count ? $0[column].count : 0 }.max() ?? 0 }
        return cells.map { row in
            row.enumerated().map { column, cell in
                column == row.count - 1 ? cell : cell + String(repeating: " ", count: widths[column] - cell.count)
            }.joined()
        }.joined(separator: "\n")
    }

    /// The row's text, split at each `%{right-padding}`.
    private func cells(_ row: [String: String]) -> [String] {
        var cells = [""]
        for part in parts {
            switch part {
            case .text(let text): cells[cells.count - 1] += text
            case .variable("right-padding"): cells.append("")
            case .variable("newline"): cells[cells.count - 1] += "\n"
            case .variable("tab"): cells[cells.count - 1] += "\t"
            case .variable(let name): cells[cells.count - 1] += row[name] ?? ""
            }
        }
        return cells
    }
}

enum Listing {
    static let workspaceVariables = ["workspace", "workspace-number", "workspace-is-focused", "workspace-is-visible",
                                     "workspace-is-urgent", "workspace-is-empty", "output"]
    static let windowVariables = ["window-id", "window-title", "window-role", "window-marks", "window-is-focused",
                                  "window-is-floating", "window-is-fullscreen", "window-is-urgent", "window-layout",
                                  "con-id", "app-name", "app-bundle-id", "app-pid",
                                  "workspace", "workspace-number", "workspace-is-focused", "workspace-is-visible", "output"]
    static let outputVariables = ["output", "output-is-primary", "output-is-focused", "workspace", "x", "y", "width", "height"]

    static let usage = """
        ring list-workspaces [--all | --focused | --visible] [--output <name>] [--empty yes|no] [--format <format>]
        ring list-windows [--all | --focused] [--workspace <name>|focused|visible]... [--output <name>]
                           [--app-id <bundle-id>] [--scratchpad] [--format <format>]
        ring list-outputs [--focused] [--format <format>]
        """

    // MARK: Workspaces

    /// - Parameters:
    ///   - workspaces: the `GET_WORKSPACES` reply.
    ///   - tree: the `GET_TREE` reply, to tell empty workspaces from used ones.
    ///   - configured: workspace names the config's bindings and assignments mention. A workspace only exists
    ///     in i3 while it is shown or has a window, so `--all` adds these, as empty, to give a bar every
    ///     workspace it may want a button for.
    static func workspaces(arguments: [String], workspaces: [[String: Any]], tree: [String: Any],
                           configured: [String]) throws -> String {
        var onlyFocused = false
        var onlyVisible = false
        var output: String?
        var empty: Bool?
        var format = try ListingFormat("%{workspace}", variables: workspaceVariables)
        var flags = Flags(arguments)
        while let flag = flags.next() {
            switch flag {
            case "--all": onlyFocused = false; onlyVisible = false
            case "--focused": onlyFocused = true
            case "--visible": onlyVisible = true
            case "--output", "--monitor": output = try flags.value(flag)
            case "--empty": empty = try flags.yesNo(flag)
            case "--format": format = try ListingFormat(flags.value(flag), variables: workspaceVariables)
            default: throw flags.unknown(flag)
            }
        }

        var used: Set<String> = []
        for workspace in Self.workspaceNodes(in: tree) where !Self.windows(under: workspace).isEmpty {
            if let name = workspace["name"] as? String { used.insert(name) }
        }
        var rows: [[String: String]] = workspaces.map { workspace in
            let name = workspace["name"] as? String ?? ""
            return [
                "workspace": name,
                "workspace-number": workspaceNumber(workspace["num"]),
                "workspace-is-focused": flag(workspace["focused"]),
                "workspace-is-visible": flag(workspace["visible"]),
                "workspace-is-urgent": flag(workspace["urgent"]),
                "workspace-is-empty": used.contains(name) ? "false" : "true",
                "output": workspace["output"] as? String ?? "",
            ]
        }
        if !onlyFocused, !onlyVisible, output == nil {
            let existing = Set(rows.compactMap { $0["workspace"] })
            var added: Set<String> = []
            for name in configured where !existing.contains(name) && added.insert(name).inserted {
                rows.append(["workspace": name, "workspace-number": leadingNumber(name).map(String.init) ?? "",
                             "workspace-is-focused": "false", "workspace-is-visible": "false",
                             "workspace-is-urgent": "false", "workspace-is-empty": "true", "output": ""])
            }
        }
        rows = rows.filter { row in
            if onlyFocused, row["workspace-is-focused"] != "true" { return false }
            if onlyVisible, row["workspace-is-visible"] != "true" { return false }
            if let output, !matches(row["output"] ?? "", output) { return false }
            if let empty, (row["workspace-is-empty"] == "true") != empty { return false }
            return true
        }
        // i3's order: numbered workspaces by number, then the named ones as they come.
        let ordered = rows.enumerated().sorted { a, b in
            let x = Int(a.element["workspace-number"] ?? ""), y = Int(b.element["workspace-number"] ?? "")
            switch (x, y) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
        return format.render(ordered)
    }

    // MARK: Windows

    static func windows(arguments: [String], tree: [String: Any]) throws -> String {
        var onlyFocused = false
        var workspaceFilters: [String] = []
        var output: String?
        var appID: String?
        var scratchpad = false
        var format = try ListingFormat("%{window-id}%{right-padding} | %{app-name}%{right-padding} | %{window-title}",
                                       variables: windowVariables)
        var flags = Flags(arguments)
        while let flag = flags.next() {
            switch flag {
            case "--all": onlyFocused = false
            case "--focused": onlyFocused = true
            case "--workspace": workspaceFilters.append(try flags.value(flag))
            case "--output", "--monitor": output = try flags.value(flag)
            case "--app-id", "--app-bundle-id": appID = try flags.value(flag)
            case "--scratchpad": scratchpad = true
            case "--format": format = try ListingFormat(flags.value(flag), variables: windowVariables)
            default: throw flags.unknown(flag)
            }
        }

        var rows: [[String: String]] = []
        for outputNode in children(of: tree) {
            let outputName = outputNode["name"] as? String ?? ""
            let internalOutput = outputName.hasPrefix("__")
            if internalOutput != scratchpad { continue }
            if let output, !internalOutput, !matches(outputName, output) { continue }
            for workspace in workspaceNodes(in: outputNode) {
                let name = workspace["name"] as? String ?? ""
                let visible = isVisible(workspace: workspace, in: outputNode)
                let focusedWorkspace = containsFocus(workspace)
                if !workspaceFilters.isEmpty, !internalOutput {
                    let wanted = workspaceFilters.contains { filter in
                        switch filter {
                        case "focused": return focusedWorkspace
                        case "visible": return visible
                        default: return filter == name || (Int(filter) != nil && Int(filter) == (workspace["num"] as? Int))
                        }
                    }
                    if !wanted { continue }
                }
                for (window, parent) in windows(under: workspace) {
                    let properties = window["window_properties"] as? [String: Any] ?? [:]
                    let bundle = window["app_id"] as? String ?? properties["instance"] as? String ?? ""
                    if let appID, bundle != appID { continue }
                    if onlyFocused, window["focused"] as? Bool != true { continue }
                    rows.append([
                        "window-id": number(window["window"]),
                        "window-title": window["name"] as? String ?? "",
                        "window-role": properties["window_role"] as? String ?? "",
                        "window-marks": (window["marks"] as? [String] ?? []).joined(separator: ","),
                        "window-is-focused": flag(window["focused"]),
                        "window-is-floating": (window["floating"] as? String ?? "").hasSuffix("_on") ? "true" : "false",
                        "window-is-fullscreen": (window["fullscreen_mode"] as? Int ?? 0) != 0 ? "true" : "false",
                        "window-is-urgent": flag(window["urgent"]),
                        "window-layout": parent["layout"] as? String ?? "",
                        "con-id": number(window["id"]),
                        "app-name": properties["class"] as? String ?? "",
                        "app-bundle-id": bundle,
                        "app-pid": number(window["pid"]),
                        "workspace": name,
                        "workspace-number": workspaceNumber(workspace["num"]),
                        "workspace-is-focused": focusedWorkspace ? "true" : "false",
                        "workspace-is-visible": visible ? "true" : "false",
                        "output": outputName,
                    ])
                }
            }
        }
        return format.render(rows)
    }

    // MARK: Outputs

    static func outputs(arguments: [String], outputs: [[String: Any]], workspaces: [[String: Any]]) throws -> String {
        var onlyFocused = false
        var format = try ListingFormat("%{output}%{right-padding} | %{workspace}", variables: outputVariables)
        var flags = Flags(arguments)
        while let flag = flags.next() {
            switch flag {
            case "--focused": onlyFocused = true
            case "--all": onlyFocused = false
            case "--format": format = try ListingFormat(flags.value(flag), variables: outputVariables)
            default: throw flags.unknown(flag)
            }
        }
        let focusedOutput = workspaces.first { $0["focused"] as? Bool == true }?["output"] as? String
        var rows: [[String: String]] = []
        for output in outputs where output["active"] as? Bool != false {
            let name = output["name"] as? String ?? ""
            if name.hasPrefix("__") { continue }
            if onlyFocused, name != focusedOutput { continue }
            let rect = output["rect"] as? [String: Any] ?? [:]
            rows.append([
                "output": name,
                "output-is-primary": flag(output["primary"]),
                "output-is-focused": name == focusedOutput ? "true" : "false",
                "workspace": output["current_workspace"] as? String ?? "",
                "x": number(rect["x"]), "y": number(rect["y"]),
                "width": number(rect["width"]), "height": number(rect["height"]),
            ])
        }
        return format.render(rows)
    }

    // MARK: The i3 tree

    private static func children(of node: [String: Any]) -> [[String: Any]] {
        node["nodes"] as? [[String: Any]] ?? []
    }

    /// The workspaces below a root or output node. i3 puts them inside the output's `content` container.
    static func workspaceNodes(in node: [String: Any]) -> [[String: Any]] {
        if node["type"] as? String == "workspace" { return [node] }
        return children(of: node).flatMap(workspaceNodes)
    }

    /// Every window below a node, with its parent container, tiled ones first and then floating ones.
    static func windows(under node: [String: Any]) -> [(window: [String: Any], parent: [String: Any])] {
        var found: [(window: [String: Any], parent: [String: Any])] = []
        let floating = node["floating_nodes"] as? [[String: Any]] ?? []
        for child in children(of: node) + floating {
            if child["window"] is NSNumber { found.append((child, node)) }
            found += windows(under: child)
        }
        return found
    }

    private static func containsFocus(_ node: [String: Any]) -> Bool {
        if node["focused"] as? Bool == true { return true }
        let floating = node["floating_nodes"] as? [[String: Any]] ?? []
        return (children(of: node) + floating).contains(where: containsFocus)
    }

    /// A workspace is the one its output shows when it heads the focus list of the container that holds it.
    private static func isVisible(workspace: [String: Any], in output: [String: Any]) -> Bool {
        guard let id = workspace["id"] as? Int else { return false }
        func holder(_ node: [String: Any]) -> [String: Any]? {
            if children(of: node).contains(where: { $0["id"] as? Int == id }) { return node }
            return children(of: node).lazy.compactMap(holder).first
        }
        guard let parent = holder(output), let focus = parent["focus"] as? [Int] else { return false }
        return focus.first == id
    }

    // MARK: Values

    private static func flag(_ value: Any?) -> String { value as? Bool == true ? "true" : "false" }

    private static func number(_ value: Any?) -> String {
        (value as? NSNumber)?.stringValue ?? ""
    }

    /// A workspace's number, empty for a workspace whose name does not start with one (i3 reports -1).
    private static func workspaceNumber(_ value: Any?) -> String {
        guard let value = value as? Int, value >= 0 else { return "" }
        return String(value)
    }

    private static func leadingNumber(_ name: String) -> Int? {
        let digits = name.prefix { $0.isASCII && $0.isNumber }
        return digits.isEmpty ? nil : Int(digits)
    }

    /// An output named in full, or by a part of its name, ignoring case.
    private static func matches(_ name: String, _ wanted: String) -> Bool {
        name.caseInsensitiveCompare(wanted) == .orderedSame || name.range(of: wanted, options: .caseInsensitive) != nil
    }
}

/// Reads flags and their values off a query's words.
private struct Flags {
    private var words: [String]

    init(_ words: [String]) { self.words = words }

    mutating func next() -> String? { words.isEmpty ? nil : words.removeFirst() }

    mutating func value(_ flag: String) throws -> String {
        guard let value = next() else { throw ListingError(description: "\(flag) needs a value") }
        return value
    }

    /// `yes` or `no` after the flag; a bare flag means yes.
    mutating func yesNo(_ flag: String) throws -> Bool {
        guard let word = words.first, !word.hasPrefix("--") else { return true }
        words.removeFirst()
        switch word {
        case "yes", "true", "on": return true
        case "no", "false", "off": return false
        default: throw ListingError(description: "\(flag) takes yes or no, not '\(word)'")
        }
    }

    func unknown(_ flag: String) -> ListingError {
        ListingError(description: "unknown option '\(flag)'\n\(Listing.usage)")
    }
}
