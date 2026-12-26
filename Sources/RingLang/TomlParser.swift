import Foundation

struct TomlLocation: Equatable, Sendable {
    var line: Int
    var column: Int
}

struct TomlError: Equatable, Sendable {
    var line: Int
    var column: Int
    var message: String
}

struct TomlEntry: Sendable {
    var key: String
    var keyLocation: TomlLocation
    var value: TomlValue
}

struct TomlTable: Sendable {
    var location: TomlLocation
    var explicit: Bool
    var inline: Bool
    var entries: [TomlEntry] = []

    init(location: TomlLocation = TomlLocation(line: 1, column: 1), explicit: Bool = false, inline: Bool = false) {
        self.location = location
        self.explicit = explicit
        self.inline = inline
    }
}

enum TomlValue: Sendable {
    case string(String, TomlLocation)
    case int(Int, TomlLocation)
    case bool(Bool, TomlLocation)
    case array([TomlValue], TomlLocation)
    case table(TomlTable)
    case tableArray([TomlTable], TomlLocation)

    var location: TomlLocation {
        switch self {
        case .string(_, let loc), .int(_, let loc), .bool(_, let loc),
             .array(_, let loc), .tableArray(_, let loc):
            return loc
        case .table(let table):
            return table.location
        }
    }
}

struct TomlParseResult: Sendable {
    var root: TomlTable
    var errors: [TomlError]
    var lines: [String]
}

struct TomlParser {
    private let scalars: [UnicodeScalar]
    private var index = 0
    private var line = 1
    private var column = 1
    private var root = TomlTable(location: TomlLocation(line: 1, column: 1), explicit: true)
    private var currentTablePath: [String] = []
    private var ignoringTable = false
    private var errors: [TomlError] = []

    private init(_ text: String) {
        self.scalars = Array(text.unicodeScalars)
    }

    static func parse(_ text: String) -> TomlParseResult {
        var parser = TomlParser(text)
        parser.parseDocument()
        let lines = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        return TomlParseResult(root: parser.root, errors: parser.errors, lines: lines)
    }

    private var location: TomlLocation { TomlLocation(line: line, column: column) }

    private func peek(_ offset: Int = 0) -> UnicodeScalar? {
        let target = index + offset
        return target < scalars.count ? scalars[target] : nil
    }

    @discardableResult
    private mutating func advance() -> UnicodeScalar? {
        guard index < scalars.count else { return nil }
        let scalar = scalars[index]
        index += 1
        if scalar == "\r" {
            if index < scalars.count, scalars[index] == "\n" {
                index += 1
            }
            line += 1
            column = 1
        } else if scalar == "\n" {
            line += 1
            column = 1
        } else {
            column += 1
        }
        return scalar
    }

    private func isLineBreak(_ scalar: UnicodeScalar) -> Bool {
        scalar == "\n" || scalar == "\r"
    }

    private func isHorizontalWhitespace(_ scalar: UnicodeScalar) -> Bool {
        scalar == " " || scalar == "\t"
    }

    private func isBareKeyScalar(_ scalar: UnicodeScalar) -> Bool {
        let value = scalar.value
        return (value >= 0x41 && value <= 0x5A)
            || (value >= 0x61 && value <= 0x7A)
            || (value >= 0x30 && value <= 0x39)
            || scalar == "-" || scalar == "_"
    }

    private func isValueDelimiter(_ scalar: UnicodeScalar) -> Bool {
        isHorizontalWhitespace(scalar) || isLineBreak(scalar)
            || scalar == "#" || scalar == "," || scalar == "]" || scalar == "}"
    }

    private mutating func report(_ loc: TomlLocation, _ message: String) {
        errors.append(TomlError(line: loc.line, column: loc.column, message: message))
    }

    private mutating func skipHorizontalWhitespace() {
        while let scalar = peek(), isHorizontalWhitespace(scalar) {
            advance()
        }
    }

    private mutating func skipComment() {
        guard peek() == "#" else { return }
        while let scalar = peek(), !isLineBreak(scalar) {
            advance()
        }
    }

    private mutating func skipToNextLine() {
        while let scalar = peek() {
            advance()
            if isLineBreak(scalar) { return }
        }
    }

    private mutating func skipWhitespaceAndComments() {
        while let scalar = peek() {
            if isHorizontalWhitespace(scalar) || isLineBreak(scalar) {
                advance()
            } else if scalar == "#" {
                skipComment()
            } else {
                break
            }
        }
    }

    private mutating func expectEndOfLine() {
        skipHorizontalWhitespace()
        skipComment()
        guard let scalar = peek() else { return }
        if isLineBreak(scalar) {
            advance()
            return
        }
        report(location, "Unexpected trailing character \"\(scalar)\"")
        skipToNextLine()
    }

    private mutating func parseDocument() {
        while true {
            skipWhitespaceAndComments()
            guard let scalar = peek() else { break }
            if scalar == "[" {
                parseTableHeader()
            } else {
                parseKeyValueLine()
            }
        }
    }

    private mutating func parseTableHeader() {
        let headerLoc = location
        advance()
        let isArray = peek() == "["
        if isArray { advance() }

        skipHorizontalWhitespace()
        guard let path = parseKeyPath() else {
            ignoringTable = true
            skipToNextLine()
            return
        }
        skipHorizontalWhitespace()

        if isArray {
            guard peek() == "]", peek(1) == "]" else {
                report(location, "Expected ']]' to close array-of-tables header")
                ignoringTable = true
                skipToNextLine()
                return
            }
            advance()
            advance()
        } else {
            guard peek() == "]" else {
                report(location, "Expected ']' to close table header")
                ignoringTable = true
                skipToNextLine()
                return
            }
            advance()
        }

        expectEndOfLine()

        let ok = Self.applyTableHeader(
            at: path[...],
            in: &root,
            isArray: isArray,
            headerLocation: headerLoc,
            errors: &errors
        )
        if ok {
            currentTablePath = path.map(\.0)
            ignoringTable = false
        } else {
            ignoringTable = true
        }
    }

    private mutating func parseKeyValueLine() {
        guard let keyPath = parseKeyPath() else {
            skipToNextLine()
            return
        }
        skipHorizontalWhitespace()
        guard peek() == "=" else {
            report(location, "Expected '=' after key \"\(keyPath.map(\.0).joined(separator: "."))\"")
            skipToNextLine()
            return
        }
        advance()
        guard let value = parseValue() else {
            skipToNextLine()
            return
        }
        expectEndOfLine()
        guard !ignoringTable else { return }
        Self.insertIntoCurrentTable(
            value,
            keyPath: keyPath,
            tablePath: currentTablePath[...],
            in: &root,
            errors: &errors
        )
    }

    private mutating func parseKeyPath() -> [(String, TomlLocation)]? {
        guard let first = parseKeySegment() else { return nil }
        var segments = [first]
        while true {
            skipHorizontalWhitespace()
            guard peek() == "." else { break }
            advance()
            skipHorizontalWhitespace()
            guard let next = parseKeySegment() else { return nil }
            segments.append(next)
        }
        return segments
    }

    private mutating func parseKeySegment() -> (String, TomlLocation)? {
        let loc = location
        guard let scalar = peek() else {
            report(loc, "Expected a key")
            return nil
        }
        if scalar == "\"" {
            guard let text = parseBasicString() else { return nil }
            return (text, loc)
        }
        if scalar == "'" {
            guard let text = parseLiteralString() else { return nil }
            return (text, loc)
        }
        var key = ""
        while let next = peek(), isBareKeyScalar(next) {
            key.unicodeScalars.append(next)
            advance()
        }
        guard !key.isEmpty else {
            report(loc, "Expected a key, got \"\(scalar)\"")
            return nil
        }
        return (key, loc)
    }

    private mutating func parseBasicString() -> String? {
        let startLoc = location
        advance()
        var result = ""
        while let scalar = peek() {
            if scalar == "\"" {
                advance()
                return result
            }
            if isLineBreak(scalar) {
                report(startLoc, "Unterminated string")
                return nil
            }
            if scalar == "\\" {
                let escapeLoc = location
                advance()
                guard let escaped = peek() else {
                    report(startLoc, "Unterminated string")
                    return nil
                }
                if isLineBreak(escaped) {
                    report(escapeLoc, "Invalid escape sequence at end of line")
                    return nil
                }
                advance()
                switch escaped {
                case "\\": result.append("\\")
                case "\"": result.append("\"")
                case "n": result.append("\n")
                case "r": result.append("\r")
                case "t": result.append("\t")
                case "b": result.append("\u{08}")
                case "f": result.append("\u{0C}")
                case "u":
                    guard let decoded = parseUnicodeEscape(digits: 4, at: escapeLoc) else { return nil }
                    result.unicodeScalars.append(decoded)
                case "U":
                    guard let decoded = parseUnicodeEscape(digits: 8, at: escapeLoc) else { return nil }
                    result.unicodeScalars.append(decoded)
                default:
                    report(escapeLoc, "Invalid escape sequence \"\\\(escaped)\"")
                    return nil
                }
            } else {
                result.unicodeScalars.append(scalar)
                advance()
            }
        }
        report(startLoc, "Unterminated string")
        return nil
    }

    private mutating func parseUnicodeEscape(digits: Int, at escapeLoc: TomlLocation) -> UnicodeScalar? {
        var hex = ""
        for _ in 0..<digits {
            guard let scalar = peek(), !isLineBreak(scalar) else {
                report(escapeLoc, "Incomplete Unicode escape")
                return nil
            }
            hex.unicodeScalars.append(scalar)
            advance()
        }
        guard hex.allSatisfy(\.isHexDigit),
              let value = UInt32(hex, radix: 16),
              let decoded = UnicodeScalar(value) else {
            report(escapeLoc, "Invalid Unicode escape \"\(hex)\"")
            return nil
        }
        return decoded
    }

    private mutating func parseLiteralString() -> String? {
        let startLoc = location
        advance()
        var result = ""
        while let scalar = peek() {
            if scalar == "'" {
                advance()
                return result
            }
            if isLineBreak(scalar) {
                report(startLoc, "Unterminated literal string")
                return nil
            }
            result.unicodeScalars.append(scalar)
            advance()
        }
        report(startLoc, "Unterminated literal string")
        return nil
    }

    private mutating func parseValue() -> TomlValue? {
        skipHorizontalWhitespace()
        let loc = location
        guard let scalar = peek() else {
            report(loc, "Expected a value")
            return nil
        }
        switch scalar {
        case "\"":
            return parseBasicString().map { .string($0, loc) }
        case "'":
            return parseLiteralString().map { .string($0, loc) }
        case "[":
            return parseArray()
        case "{":
            return parseInlineTable()
        default:
            var raw = ""
            while let next = peek(), !isValueDelimiter(next) {
                raw.unicodeScalars.append(next)
                advance()
            }
            if raw == "true" { return .bool(true, loc) }
            if raw == "false" { return .bool(false, loc) }
            if let number = parseInt(raw) { return .int(number, loc) }
            report(loc, raw.isEmpty ? "Expected a value" : "Invalid value \"\(raw)\"")
            return nil
        }
    }

    private func parseInt(_ raw: String) -> Int? {
        guard !raw.isEmpty else { return nil }
        var body = Substring(raw)
        var sign = ""
        if body.hasPrefix("+") || body.hasPrefix("-") {
            sign = String(body.removeFirst())
        }
        guard !body.isEmpty, !body.hasPrefix("_"), !body.hasSuffix("_") else { return nil }
        var digits = ""
        var previousWasUnderscore = false
        for character in body {
            if character == "_" {
                if previousWasUnderscore { return nil }
                previousWasUnderscore = true
                continue
            }
            guard character.isASCII, character.isNumber else { return nil }
            previousWasUnderscore = false
            digits.append(character)
        }
        return Int(sign + digits)
    }

    private mutating func parseArray() -> TomlValue? {
        let loc = location
        advance()
        var items: [TomlValue] = []
        while true {
            skipWhitespaceAndComments()
            guard let scalar = peek() else {
                report(loc, "Unterminated array")
                return nil
            }
            if scalar == "]" {
                advance()
                return .array(items, loc)
            }
            guard let item = parseValue() else {
                recoverInArray()
                return nil
            }
            items.append(item)
            skipWhitespaceAndComments()
            if peek() == "," {
                advance()
                continue
            }
            if peek() == "]" {
                advance()
                return .array(items, loc)
            }
            report(location, "Expected ',' or ']' in array")
            recoverInArray()
            return nil
        }
    }

    private mutating func recoverInArray() {
        var depth = 1
        while let scalar = peek() {
            if scalar == "#" {
                skipComment()
                continue
            }
            if scalar == "\"" {
                advance()
                while let inner = peek(), !isLineBreak(inner) {
                    advance()
                    if inner == "\\" {
                        if let next = peek(), !isLineBreak(next) { advance() }
                    } else if inner == "\"" {
                        break
                    }
                }
                continue
            }
            if scalar == "'" {
                advance()
                while let inner = peek(), !isLineBreak(inner) {
                    advance()
                    if inner == "'" { break }
                }
                continue
            }
            advance()
            if scalar == "[" {
                depth += 1
            } else if scalar == "]" {
                depth -= 1
                if depth == 0 { return }
            }
        }
    }

    private mutating func parseInlineTable() -> TomlValue? {
        let loc = location
        advance()
        var table = TomlTable(location: loc, explicit: true, inline: true)
        while true {
            skipHorizontalWhitespace()
            guard let scalar = peek() else {
                report(loc, "Unterminated inline table")
                return nil
            }
            if scalar == "}" {
                advance()
                return .table(table)
            }
            if isLineBreak(scalar) {
                report(loc, "Unterminated inline table")
                return nil
            }
            guard let keyPath = parseKeyPath() else {
                recoverInInlineTable()
                return nil
            }
            skipHorizontalWhitespace()
            guard peek() == "=" else {
                report(location, "Expected '=' in inline table")
                recoverInInlineTable()
                return nil
            }
            advance()
            guard let value = parseValue() else {
                recoverInInlineTable()
                return nil
            }
            Self.insertValue(value, at: keyPath[...], in: &table, errors: &errors)
            skipHorizontalWhitespace()
            if peek() == "," {
                advance()
                continue
            }
            if peek() == "}" {
                advance()
                return .table(table)
            }
            report(location, "Expected ',' or '}' in inline table")
            recoverInInlineTable()
            return nil
        }
    }

    private mutating func recoverInInlineTable() {
        while let scalar = peek(), !isLineBreak(scalar) {
            advance()
            if scalar == "}" { return }
        }
    }

    private static func applyTableHeader(
        at path: ArraySlice<(String, TomlLocation)>,
        in table: inout TomlTable,
        isArray: Bool,
        headerLocation: TomlLocation,
        errors: inout [TomlError]
    ) -> Bool {
        guard let (key, keyLoc) = path.first else { return false }
        if path.count == 1 {
            if isArray {
                let element = TomlTable(location: headerLocation, explicit: true)
                if let existingIndex = table.entries.firstIndex(where: { $0.key == key }) {
                    guard case .tableArray(var array, let arrayLoc) = table.entries[existingIndex].value else {
                        errors.append(TomlError(line: headerLocation.line, column: headerLocation.column, message: "Key \"\(key)\" is already defined and is not an array of tables"))
                        return false
                    }
                    array.append(element)
                    table.entries[existingIndex].value = .tableArray(array, arrayLoc)
                    return true
                }
                table.entries.append(TomlEntry(key: key, keyLocation: keyLoc, value: .tableArray([element], headerLocation)))
                return true
            }
            if let existingIndex = table.entries.firstIndex(where: { $0.key == key }) {
                guard case .table(var existing) = table.entries[existingIndex].value else {
                    errors.append(TomlError(line: headerLocation.line, column: headerLocation.column, message: "Key \"\(key)\" is already defined"))
                    return false
                }
                if existing.explicit {
                    errors.append(TomlError(line: headerLocation.line, column: headerLocation.column, message: "Duplicate table \"\(key)\""))
                    return false
                }
                existing.explicit = true
                existing.location = headerLocation
                table.entries[existingIndex].value = .table(existing)
                return true
            }
            let created = TomlTable(location: headerLocation, explicit: true)
            table.entries.append(TomlEntry(key: key, keyLocation: keyLoc, value: .table(created)))
            return true
        }

        let rest = path.dropFirst()
        if let existingIndex = table.entries.firstIndex(where: { $0.key == key }) {
            switch table.entries[existingIndex].value {
            case .table(var sub):
                if sub.inline {
                    errors.append(TomlError(line: headerLocation.line, column: headerLocation.column, message: "Cannot extend inline table \"\(key)\""))
                    return false
                }
                let ok = applyTableHeader(at: rest, in: &sub, isArray: isArray, headerLocation: headerLocation, errors: &errors)
                table.entries[existingIndex].value = .table(sub)
                return ok
            case .tableArray(var array, let arrayLoc) where !array.isEmpty:
                var last = array.removeLast()
                let ok = applyTableHeader(at: rest, in: &last, isArray: isArray, headerLocation: headerLocation, errors: &errors)
                array.append(last)
                table.entries[existingIndex].value = .tableArray(array, arrayLoc)
                return ok
            default:
                errors.append(TomlError(line: headerLocation.line, column: headerLocation.column, message: "Cannot define table under non-table key \"\(key)\""))
                return false
            }
        }

        var sub = TomlTable(location: keyLoc, explicit: false)
        let ok = applyTableHeader(at: rest, in: &sub, isArray: isArray, headerLocation: headerLocation, errors: &errors)
        table.entries.append(TomlEntry(key: key, keyLocation: keyLoc, value: .table(sub)))
        return ok
    }

    private static func insertIntoCurrentTable(
        _ value: TomlValue,
        keyPath: [(String, TomlLocation)],
        tablePath: ArraySlice<String>,
        in table: inout TomlTable,
        errors: inout [TomlError]
    ) {
        guard let head = tablePath.first else {
            insertValue(value, at: keyPath[...], in: &table, errors: &errors)
            return
        }
        guard let existingIndex = table.entries.firstIndex(where: { $0.key == head }) else { return }
        let rest = tablePath.dropFirst()
        switch table.entries[existingIndex].value {
        case .table(var sub):
            insertIntoCurrentTable(value, keyPath: keyPath, tablePath: rest, in: &sub, errors: &errors)
            table.entries[existingIndex].value = .table(sub)
        case .tableArray(var array, let arrayLoc) where !array.isEmpty:
            var last = array.removeLast()
            insertIntoCurrentTable(value, keyPath: keyPath, tablePath: rest, in: &last, errors: &errors)
            array.append(last)
            table.entries[existingIndex].value = .tableArray(array, arrayLoc)
        default:
            break
        }
    }

    private static func insertValue(
        _ value: TomlValue,
        at path: ArraySlice<(String, TomlLocation)>,
        in table: inout TomlTable,
        errors: inout [TomlError]
    ) {
        guard let first = path.first else { return }
        let (key, keyLoc) = first
        if path.count == 1 {
            if table.entries.contains(where: { $0.key == key }) {
                errors.append(TomlError(line: keyLoc.line, column: keyLoc.column, message: "Duplicate key \"\(key)\""))
                return
            }
            table.entries.append(TomlEntry(key: key, keyLocation: keyLoc, value: value))
            return
        }

        let rest = path.dropFirst()
        if let existingIndex = table.entries.firstIndex(where: { $0.key == key }) {
            guard case .table(var sub) = table.entries[existingIndex].value, !sub.inline else {
                errors.append(TomlError(line: keyLoc.line, column: keyLoc.column, message: "Cannot assign dotted key under \"\(key)\""))
                return
            }
            insertValue(value, at: rest, in: &sub, errors: &errors)
            table.entries[existingIndex].value = .table(sub)
            return
        }

        var sub = TomlTable(location: keyLoc, explicit: false)
        insertValue(value, at: rest, in: &sub, errors: &errors)
        table.entries.append(TomlEntry(key: key, keyLocation: keyLoc, value: .table(sub)))
    }
}
