import Foundation
import RingLang
import RingModel

struct BorderCustomization: Equatable {
    var defaultBorder: BorderSetting
    var defaultFloatingBorder: BorderSetting
    var cornerRadius: Int
    var smartBorders: TreeSettings.SmartBorders
    var hideEdgeBorders: TreeSettings.HideEdgeBorders
    var focused: ColorClass
    var focusedInactive: ColorClass
    var unfocused: ColorClass

    static let defaults = BorderCustomization(config: Config())

    init(config: Config) {
        defaultBorder = config.defaultBorder
        defaultFloatingBorder = config.defaultFloatingBorder
        cornerRadius = max(0, config.cornerRadius)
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
        next.cornerRadius = max(0, cornerRadius)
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
        case cornerRadius
        case smartBorders
        case hideEdgeBorders
        case clientFocused
        case clientFocusedInactive
        case clientUnfocused

        static func match(_ keyword: String) -> Directive? {
            switch keyword.lowercased() {
            case "default_border", "new_window": .defaultBorder
            case "default_floating_border", "new_float": .defaultFloatingBorder
            case "corner_radius": .cornerRadius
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
            case .cornerRadius: original.cornerRadius != updated.cornerRadius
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
            case .cornerRadius:
                return "corner_radius \(max(0, value.cornerRadius))"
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

    private struct LineSpan {
        var range: ClosedRange<Int>
        var text: String
        var indent: String
    }

    static func patch(_ text: String, from original: BorderCustomization, to updated: BorderCustomization) -> String {
        let changed = Directive.allCases.filter { $0.changed(from: original, to: updated) }
        guard !changed.isEmpty else { return text }

        let hasTrailingNewline = text.hasSuffix("\n")
        var physical = text.components(separatedBy: "\n")
        if hasTrailingNewline { physical.removeLast() }
        let lineEnding = physical.first?.hasSuffix("\r") == true ? "\r\n" : "\n"
        let stripped = physical.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }

        let spans = logicalSpans(stripped)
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

        var output = stripped
        var anchor = anchorLine
        for replacement in replacements.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            let removedCount = replacement.range.count - 1
            output.replaceSubrange(replacement.range, with: [replacement.line])
            if let current = anchor {
                if current >= replacement.range.upperBound {
                    anchor = current - removedCount
                } else if current >= replacement.range.lowerBound {
                    anchor = replacement.range.lowerBound
                }
            }
        }

        if !insertions.isEmpty {
            let index = anchor.map { $0 + 1 } ?? fallbackInsertIndex(in: output)
            output.insert(contentsOf: insertions, at: min(index, output.count))
        }

        if output.isEmpty { return "" }
        let joined = output.joined(separator: lineEnding)
        return hasTrailingNewline || text.isEmpty ? joined + lineEnding : joined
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
}
