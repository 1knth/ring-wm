import Foundation
import RingLang
import RingModel

struct BorderCustomization: Equatable {
    var defaultBorder: BorderSetting
    var defaultFloatingBorder: BorderSetting
    var smartBorders: TreeSettings.SmartBorders
    var hideEdgeBorders: TreeSettings.HideEdgeBorders
    var focused: ColorClass
    var focusedInactive: ColorClass
    var unfocused: ColorClass

    static let defaults: BorderCustomization = {
        var value = BorderCustomization(config: Config())
        value.defaultBorder = BorderSetting(style: .none, width: 0)
        value.defaultFloatingBorder = BorderSetting(style: .none, width: 0)
        return value
    }()

    init(config: Config) {
        defaultBorder = config.defaultBorder
        defaultFloatingBorder = config.defaultFloatingBorder
        smartBorders = config.smartBorders
        hideEdgeBorders = config.hideEdgeBorders
        focused = config.colors.focused
        focusedInactive = config.colors.focusedInactive
        unfocused = config.colors.unfocused
    }

    func applied(to config: Config) -> Config {
        var next = config
        next.defaultBorder = defaultBorder
        next.defaultFloatingBorder = defaultFloatingBorder
        next.smartBorders = smartBorders
        next.hideEdgeBorders = hideEdgeBorders
        next.colors.focused = focused
        next.colors.focusedInactive = focusedInactive
        next.colors.unfocused = unfocused
        return next
    }
}

enum BorderConfigPatcher {
    private enum Directive: CaseIterable {
        case defaultBorder
        case defaultFloatingBorder
        case smartBorders
        case hideEdgeBorders
        case clientFocused
        case clientFocusedInactive
        case clientUnfocused

        static func match(_ keyword: String) -> Directive? {
            switch keyword.lowercased() {
            case "default_border", "new_window": .defaultBorder
            case "default_floating_border", "new_float": .defaultFloatingBorder
            case "smart_borders": .smartBorders
            case "hide_edge_borders": .hideEdgeBorders
            case "client.focused": .clientFocused
            case "client.focused_inactive": .clientFocusedInactive
            case "client.unfocused": .clientUnfocused
            default: nil
            }
        }

        func changed(from original: BorderCustomization, to updated: BorderCustomization) -> Bool {
            switch self {
            case .defaultBorder: original.defaultBorder != updated.defaultBorder
            case .defaultFloatingBorder: original.defaultFloatingBorder != updated.defaultFloatingBorder
            case .smartBorders: original.smartBorders != updated.smartBorders
            case .hideEdgeBorders: original.hideEdgeBorders != updated.hideEdgeBorders
            case .clientFocused: original.focused != updated.focused
            case .clientFocusedInactive: original.focusedInactive != updated.focusedInactive
            case .clientUnfocused: original.unfocused != updated.unfocused
            }
        }

        func format(_ value: BorderCustomization) -> String {
            switch self {
            case .defaultBorder:
                return "default_border " + BorderConfigPatcher.formatBorder(value.defaultBorder)
            case .defaultFloatingBorder:
                return "default_floating_border " + BorderConfigPatcher.formatBorder(value.defaultFloatingBorder)
            case .smartBorders:
                return "smart_borders " + BorderConfigPatcher.formatSmartBorders(value.smartBorders)
            case .hideEdgeBorders:
                return "hide_edge_borders \(value.hideEdgeBorders.rawValue)"
            case .clientFocused:
                return "client.focused " + BorderConfigPatcher.formatColorClass(value.focused)
            case .clientFocusedInactive:
                return "client.focused_inactive " + BorderConfigPatcher.formatColorClass(value.focusedInactive)
            case .clientUnfocused:
                return "client.unfocused " + BorderConfigPatcher.formatColorClass(value.unfocused)
            }
        }
    }

    private struct LineDocument {
        var lines: [String]
        let lineEnding: String
        let hasTrailingNewline: Bool
        let wasEmpty: Bool

        init(_ text: String) {
            wasEmpty = text.isEmpty
            hasTrailingNewline = text.hasSuffix("\n")
            var physical = text.components(separatedBy: "\n")
            if hasTrailingNewline { physical.removeLast() }
            lineEnding = physical.first?.hasSuffix("\r") == true ? "\r\n" : "\n"
            lines = physical.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        }

        func rendered() -> String {
            if lines.isEmpty { return "" }
            let joined = lines.joined(separator: lineEnding)
            return hasTrailingNewline || wasEmpty ? joined + lineEnding : joined
        }
    }

    private struct LineSpan {
        var range: ClosedRange<Int>
        var text: String
        var indent: String
    }

    static let defaultAnimationDuration = 160

    static func patch(
        _ text: String,
        path: String = "",
        from original: BorderCustomization,
        to updated: BorderCustomization
    ) -> String {
        if ConfigLoader.isTomlPath(path) {
            return patchToml(text, from: original, to: updated)
        }
        return patchI3(text, from: original, to: updated)
    }

    static func patchAnimationDuration(_ text: String, path: String = "", duration: Int) -> String {
        let clamped = min(max(duration, 0), 1000)
        if ConfigLoader.isTomlPath(path) {
            return patchTomlAnimationDuration(text, duration: clamped)
        }
        return patchI3AnimationDuration(text, duration: clamped)
    }

    private static func patchTomlAnimationDuration(_ text: String, duration: Int) -> String {
        var document = LineDocument(text)
        var arrayDepth = 0
        var firstSectionIndex: Int?
        var existing: (index: Int, indent: String)?
        var lastTopLevelContent: Int?

        for (index, line) in document.lines.enumerated() {
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            if arrayDepth == 0 {
                if trimmed.hasPrefix("[") {
                    firstSectionIndex = index
                    break
                }
                if !trimmed.isEmpty, !trimmed.hasPrefix("#") {
                    lastTopLevelContent = index
                    if let (path, _) = parseTomlAssignment(trimmed), path == ["animation_duration"] {
                        let indent = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
                        existing = (index, indent)
                    }
                }
            }
            arrayDepth = max(0, arrayDepth + bracketDelta(in: line))
        }

        if let existing {
            document.lines[existing.index] = "\(existing.indent)animation_duration = \(duration)"
            return document.rendered()
        }

        let formatted = "animation_duration = \(duration)"
        if let lastTopLevelContent {
            document.lines.insert(formatted, at: lastTopLevelContent + 1)
        } else if let firstSectionIndex {
            var insertAt = firstSectionIndex
            while insertAt > 0, document.lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                insertAt -= 1
            }
            document.lines.insert(formatted, at: insertAt)
        } else {
            document.lines.insert(formatted, at: fallbackInsertIndex(in: document.lines))
        }
        return document.rendered()
    }

    private static func patchI3AnimationDuration(_ text: String, duration: Int) -> String {
        var document = LineDocument(text)
        let spans = logicalSpans(document.lines)
        var matches: [LineSpan] = []
        var blockDepth = 0
        var waitingBrace = false

        for span in spans {
            let trimmed = span.text.drop(while: { $0 == " " || $0 == "\t" })
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let word = String(trimmed.prefix(while: { $0 != " " && $0 != "\t" }))
            let rest = trimmed.dropFirst(word.count)
            let lowered = word.lowercased()

            if waitingBrace {
                if trimmed.hasPrefix("{") {
                    waitingBrace = false
                    advanceBlock(trimmed, depth: &blockDepth, waitingBrace: &waitingBrace)
                }
                continue
            }
            if blockDepth > 0 {
                if lowered == "}" || trimmed.hasPrefix("}") {
                    blockDepth = max(0, blockDepth - 1)
                } else if lowered == "colors" {
                    advanceBlock(rest, depth: &blockDepth, waitingBrace: &waitingBrace)
                }
                continue
            }
            if lowered == "mode" || lowered == "bar" {
                advanceBlock(rest, depth: &blockDepth, waitingBrace: &waitingBrace)
                continue
            }
            if lowered == "animation_duration" {
                matches.append(span)
            }
        }

        if let last = matches.last {
            document.lines.replaceSubrange(last.range, with: ["\(last.indent)animation_duration \(duration)"])
            for duplicate in matches.dropLast().reversed() {
                document.lines.removeSubrange(duplicate.range)
            }
            return document.rendered()
        }

        document.lines.insert("animation_duration \(duration)", at: fallbackInsertIndex(in: document.lines))
        return document.rendered()
    }

    private static func patchI3(_ text: String, from original: BorderCustomization, to updated: BorderCustomization) -> String {
        let changed = Directive.allCases.filter { $0.changed(from: original, to: updated) }
        guard !changed.isEmpty else { return text }

        var document = LineDocument(text)

        let spans = logicalSpans(document.lines)
        var lastMatch: [Directive: LineSpan] = [:]
        var anchorLine: Int?
        var blockDepth = 0
        var waitingBrace = false

        for span in spans {
            let trimmed = span.text.drop(while: { $0 == " " || $0 == "\t" })
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let word = String(trimmed.prefix(while: { $0 != " " && $0 != "\t" }))
            let rest = trimmed.dropFirst(word.count)
            let lowered = word.lowercased()

            if waitingBrace {
                if trimmed.hasPrefix("{") {
                    waitingBrace = false
                    advanceBlock(trimmed, depth: &blockDepth, waitingBrace: &waitingBrace)
                }
                continue
            }

            if blockDepth > 0 {
                if lowered == "}" || trimmed.hasPrefix("}") {
                    blockDepth = max(0, blockDepth - 1)
                } else if lowered == "colors" {
                    advanceBlock(rest, depth: &blockDepth, waitingBrace: &waitingBrace)
                }
                continue
            }

            if lowered == "mode" || lowered == "bar" {
                advanceBlock(rest, depth: &blockDepth, waitingBrace: &waitingBrace)
                continue
            }

            if let directive = Directive.match(word) {
                lastMatch[directive] = span
                anchorLine = span.range.upperBound
            } else if lowered.hasPrefix("client.") {
                anchorLine = span.range.upperBound
            }
        }

        var replacements: [(range: ClosedRange<Int>, line: String)] = []
        var insertions: [String] = []
        for directive in changed {
            let formatted = directive.format(updated)
            if let existing = lastMatch[directive] {
                replacements.append((existing.range, existing.indent + formatted))
            } else {
                insertions.append(formatted)
            }
        }

        var anchor = anchorLine
        for replacement in replacements.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            let removedCount = replacement.range.count - 1
            document.lines.replaceSubrange(replacement.range, with: [replacement.line])
            if let current = anchor {
                if current >= replacement.range.upperBound {
                    anchor = current - removedCount
                } else if current >= replacement.range.lowerBound {
                    anchor = replacement.range.lowerBound
                }
            }
        }

        if !insertions.isEmpty {
            let index = anchor.map { $0 + 1 } ?? fallbackInsertIndex(in: document.lines)
            document.lines.insert(contentsOf: insertions, at: min(index, document.lines.count))
        }

        return document.rendered()
    }

    private static func logicalSpans(_ lines: [String]) -> [LineSpan] {
        var spans: [LineSpan] = []
        var start: Int?
        var combined = ""
        var indent = ""

        for (index, line) in lines.enumerated() {
            if start == nil {
                start = index
                indent = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
                combined = line
            } else {
                combined += line
            }
            let isComment = combined.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("#")
            if combined.hasSuffix("\\") && !isComment && index + 1 < lines.count {
                combined.removeLast()
                continue
            }
            spans.append(LineSpan(range: start!...index, text: combined, indent: indent))
            start = nil
            combined = ""
            indent = ""
        }
        if let start {
            spans.append(LineSpan(range: start...(lines.count - 1), text: combined, indent: indent))
        }
        return spans
    }

    private static func advanceBlock(_ rest: Substring, depth: inout Int, waitingBrace: inout Bool) {
        var inQuotes = false
        var escaped = false
        var opened = false
        for character in rest {
            if escaped {
                escaped = false
                continue
            }
            if character == "\\" && inQuotes {
                escaped = true
                continue
            }
            if character == "\"" {
                inQuotes.toggle()
                continue
            }
            guard !inQuotes else { continue }
            if character == "{" {
                depth += 1
                opened = true
            } else if character == "}" && opened {
                depth = max(0, depth - 1)
            }
        }
        if !opened { waitingBrace = true }
    }

    private static func fallbackInsertIndex(in lines: [String]) -> Int {
        var index = 0
        while index < lines.count {
            let trimmed = lines[index].drop(while: { $0 == " " || $0 == "\t" })
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                index += 1
                continue
            }
            break
        }
        return index
    }

    private static func formatBorder(_ setting: BorderSetting) -> String {
        switch setting.style {
        case .none: "none"
        case .pixel: "pixel \(max(0, setting.width))"
        case .normal: "normal \(max(0, setting.width))"
        }
    }

    private static func formatSmartBorders(_ value: TreeSettings.SmartBorders) -> String {
        switch value {
        case .off: "off"
        case .on: "on"
        case .noGaps: "no_gaps"
        }
    }

    private static func formatColorClass(_ colors: ColorClass) -> String {
        [colors.border, colors.background, colors.text, colors.indicator, colors.childBorder]
            .map(\.description)
            .joined(separator: " ")
    }

    private static func patchToml(_ text: String, from original: BorderCustomization, to updated: BorderCustomization) -> String {
        struct TomlUpdate {
            var key: String
            var value: String
            var insertIfMissing: Bool
        }

        var updates: [TomlUpdate] = []
        func appendBorderUpdates(from old: BorderSetting, to new: BorderSetting, styleKey: String, widthKey: String) {
            guard old != new else { return }
            if old.style != new.style {
                updates.append(TomlUpdate(key: styleKey, value: "\"\(new.style.rawValue)\"", insertIfMissing: true))
            }
            if new.style != .none {
                updates.append(TomlUpdate(key: widthKey, value: "\(max(0, new.width))", insertIfMissing: true))
            } else {
                updates.append(TomlUpdate(key: widthKey, value: "0", insertIfMissing: false))
            }
        }
        appendBorderUpdates(from: original.defaultBorder, to: updated.defaultBorder, styleKey: "style", widthKey: "width")
        appendBorderUpdates(
            from: original.defaultFloatingBorder,
            to: updated.defaultFloatingBorder,
            styleKey: "floating_style",
            widthKey: "floating_width"
        )
        if original.smartBorders != updated.smartBorders {
            updates.append(TomlUpdate(key: "smart", value: "\"\(formatSmartBorders(updated.smartBorders))\"", insertIfMissing: true))
        }
        if original.hideEdgeBorders != updated.hideEdgeBorders {
            updates.append(TomlUpdate(key: "hide_edge", value: "\"\(updated.hideEdgeBorders.rawValue)\"", insertIfMissing: true))
        }
        if original.focused.childBorder != updated.focused.childBorder {
            updates.append(TomlUpdate(key: "focused", value: "\"\(updated.focused.childBorder.description)\"", insertIfMissing: true))
        }
        if original.unfocused.childBorder != updated.unfocused.childBorder {
            updates.append(TomlUpdate(key: "unfocused", value: "\"\(updated.unfocused.childBorder.description)\"", insertIfMissing: true))
        }
        if original.focusedInactive.childBorder != updated.focusedInactive.childBorder {
            updates.append(TomlUpdate(key: "inactive", value: "\"\(updated.focusedInactive.childBorder.description)\"", insertIfMissing: true))
        }
        if original.focused.indicator != updated.focused.indicator {
            updates.append(TomlUpdate(key: "indicator", value: "\"\(updated.focused.indicator.description)\"", insertIfMissing: true))
        }
        guard !updates.isEmpty else { return text }

        var document = LineDocument(text)

        var migrated: [(key: String, value: String)] = []
        var topLevelRemovals: [Int] = []
        var topLevelArrayDepth = 0

        for (index, line) in document.lines.enumerated() {
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            if topLevelArrayDepth == 0 {
                if trimmed.hasPrefix("[") { break }
                if !trimmed.isEmpty, !trimmed.hasPrefix("#"), let (path, value) = parseTomlAssignment(trimmed) {
                    var extracted: [(key: String, value: String)]?
                    if path.count == 2, path[0] == "borders" {
                        extracted = [(path[1], value)]
                    } else if path == ["borders"] {
                        extracted = parseTomlInlineTableEntries(value)
                    }
                    if let extracted {
                        for entry in extracted {
                            if let existing = migrated.firstIndex(where: { $0.key == entry.key }) {
                                migrated[existing].value = entry.value
                            } else {
                                migrated.append(entry)
                            }
                        }
                        topLevelRemovals.append(index)
                    }
                }
            }
            topLevelArrayDepth = max(0, topLevelArrayDepth + bracketDelta(in: line))
        }

        for index in topLevelRemovals.reversed() {
            document.lines.remove(at: index)
        }

        var arrayDepth = 0
        var inBorders = false
        var bordersHeaderIndex: Int?
        var bordersLastContentIndex: Int?
        var sectionIndent: String?
        var existingKeys: [String: (index: Int, indent: String)] = [:]

        for (index, line) in document.lines.enumerated() {
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            if arrayDepth == 0 {
                if trimmed.hasPrefix("[[") {
                    inBorders = false
                } else if let header = parseTomlTableHeader(trimmed) {
                    if header == "borders" {
                        inBorders = true
                        bordersHeaderIndex = index
                        bordersLastContentIndex = index
                    } else {
                        inBorders = false
                    }
                } else if inBorders, !trimmed.isEmpty, !trimmed.hasPrefix("#") {
                    bordersLastContentIndex = index
                    let indent = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
                    if sectionIndent == nil { sectionIndent = indent }
                    if let (path, _) = parseTomlAssignment(trimmed), path.count == 1 {
                        existingKeys[path[0]] = (index, indent)
                    }
                }
            }
            arrayDepth = max(0, arrayDepth + bracketDelta(in: line))
        }

        if let headerIndex = bordersHeaderIndex {
            var insertions: [String] = []
            var handledUpdates: Set<String> = []
            let indent = sectionIndent ?? ""
            for entry in migrated where existingKeys[entry.key] == nil {
                if let update = updates.first(where: { $0.key == entry.key }) {
                    insertions.append("\(indent)\(entry.key) = \(update.value)")
                    handledUpdates.insert(entry.key)
                } else {
                    insertions.append("\(indent)\(entry.key) = \(entry.value)")
                }
            }
            for update in updates where !handledUpdates.contains(update.key) {
                if let existing = existingKeys[update.key] {
                    document.lines[existing.index] = "\(existing.indent)\(update.key) = \(update.value)"
                } else if update.insertIfMissing {
                    insertions.append("\(indent)\(update.key) = \(update.value)")
                }
            }
            if !insertions.isEmpty {
                let insertAt = (bordersLastContentIndex ?? headerIndex) + 1
                document.lines.insert(contentsOf: insertions, at: min(insertAt, document.lines.count))
            }
        } else {
            var entries = migrated
            for update in updates {
                if let existingIndex = entries.firstIndex(where: { $0.key == update.key }) {
                    entries[existingIndex].value = update.value
                } else if update.insertIfMissing {
                    entries.append((update.key, update.value))
                }
            }
            if !entries.isEmpty {
                if let last = document.lines.last, !last.trimmingCharacters(in: .whitespaces).isEmpty {
                    document.lines.append("")
                }
                document.lines.append("[borders]")
                for entry in entries {
                    document.lines.append("\(entry.key) = \(entry.value)")
                }
            }
        }

        return document.rendered()
    }

    private static func parseTomlTableHeader(_ trimmed: Substring) -> String? {
        guard trimmed.hasPrefix("["), !trimmed.hasPrefix("[[") else { return nil }
        let content = stripTomlComment(trimmed)
        guard content.hasSuffix("]") else { return nil }
        let inner = content.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
        return unquoteTomlKey(inner)
    }

    private static func parseTomlAssignment(_ trimmed: Substring) -> (path: [String], value: String)? {
        var equalsIndex: Substring.Index?
        scanUnquoted(trimmed) { index, ch in
            if ch == "#" { return false }
            if ch == "=" {
                equalsIndex = index
                return false
            }
            return true
        }
        guard let equalsIndex else { return nil }
        let rawKey = trimmed[..<equalsIndex]
        var path: [String] = []
        var start = rawKey.startIndex
        scanUnquoted(rawKey) { index, ch in
            if ch == "." {
                path.append(unquoteTomlKey(rawKey[start..<index].trimmingCharacters(in: .whitespaces)))
                start = rawKey.index(after: index)
            }
            return true
        }
        path.append(unquoteTomlKey(rawKey[start..<rawKey.endIndex].trimmingCharacters(in: .whitespaces)))
        guard path.allSatisfy({ !$0.isEmpty }) else { return nil }
        let value = String(stripTomlComment(trimmed[trimmed.index(after: equalsIndex)...]))
        return (path, value)
    }

    private static func parseTomlInlineTableEntries(_ rawValue: String) -> [(key: String, value: String)]? {
        guard rawValue.hasPrefix("{"), rawValue.hasSuffix("}") else { return nil }
        let inner = rawValue.dropFirst().dropLast()
        var segments: [Substring] = []
        var start = inner.startIndex
        var depth = 0
        scanUnquoted(inner) { index, ch in
            if ch == "[" || ch == "{" {
                depth += 1
            } else if ch == "]" || ch == "}" {
                depth = max(0, depth - 1)
            } else if ch == "," && depth == 0 {
                segments.append(inner[start..<index])
                start = inner.index(after: index)
            }
            return true
        }
        segments.append(inner[start..<inner.endIndex])

        var entries: [(key: String, value: String)] = []
        for segment in segments {
            let trimmed = segment.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            guard let (path, value) = parseTomlAssignment(Substring(trimmed)), path.count == 1 else { continue }
            entries.append((path[0], value))
        }
        return entries
    }

    private static func unquoteTomlKey(_ raw: String) -> String {
        if raw.count >= 2, (raw.hasPrefix("\"") && raw.hasSuffix("\"")) || (raw.hasPrefix("'") && raw.hasSuffix("'")) {
            return String(raw.dropFirst().dropLast())
        }
        return raw
    }

    private static func stripTomlComment(_ text: Substring) -> Substring {
        var end = text.endIndex
        scanUnquoted(text) { index, ch in
            if ch == "#" {
                end = index
                return false
            }
            return true
        }
        return Substring(text[..<end].trimmingCharacters(in: .whitespaces))
    }

    private static func bracketDelta(in line: String) -> Int {
        var delta = 0
        scanUnquoted(Substring(line)) { _, ch in
            if ch == "#" { return false }
            if ch == "[" { delta += 1 }
            else if ch == "]" { delta -= 1 }
            return true
        }
        return delta
    }

    private static func scanUnquoted(_ text: Substring, _ visit: (Substring.Index, Character) -> Bool) {
        var inDouble = false
        var inSingle = false
        var escaped = false
        for index in text.indices {
            let ch = text[index]
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" && inDouble {
                escaped = true
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
            } else if ch == "'" && !inDouble {
                inSingle.toggle()
            } else if !inDouble && !inSingle, !visit(index, ch) {
                return
            }
        }
    }
}
