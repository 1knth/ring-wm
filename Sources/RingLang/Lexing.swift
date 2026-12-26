import Foundation

// Byte-level helpers shared by the command parser and the config parser. Both follow i3's C parsers closely,
// so they work on UTF-8 bytes the way i3 does: a position past the end of the input reads as a NUL byte.

enum Byte {
    static let nul: UInt8 = 0
    static let tab: UInt8 = 0x09
    static let lf: UInt8 = 0x0A
    static let cr: UInt8 = 0x0D
    static let space: UInt8 = 0x20
    static let quote: UInt8 = 0x22
    static let hash: UInt8 = 0x23
    static let plus: UInt8 = 0x2B
    static let comma: UInt8 = 0x2C
    static let minus: UInt8 = 0x2D
    static let semicolon: UInt8 = 0x3B
    static let atSign: UInt8 = 0x40
    static let backslash: UInt8 = 0x5C
    static let closeBracket: UInt8 = 0x5D

    static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }
    static func isBlank(_ byte: UInt8) -> Bool { byte == space || byte == tab }
    /// ASCII lower case, other bytes unchanged. What `strncasecmp` compares.
    static func lower(_ byte: UInt8) -> UInt8 { byte >= 0x41 && byte <= 0x5A ? byte + 0x20 : byte }
    /// What ends an unquoted `word` token in both of i3's parsers.
    static func endsWord(_ byte: UInt8) -> Bool {
        byte == space || byte == tab || byte == closeBracket || byte == comma || byte == semicolon
            || byte == cr || byte == lf || byte == nul
    }
}

enum Lex {
    @inline(__always)
    static func at(_ input: [UInt8], _ index: Int) -> UInt8 { index < input.count ? input[index] : 0 }

    /// Whether `literal` is at `position`, ASCII case ignored, with no word boundary required after it: i3
    /// matches keywords as prefixes.
    static func hasLiteral(_ input: [UInt8], at position: Int, _ literal: [UInt8]) -> Bool {
        guard position + literal.count <= input.count else { return false }
        for index in 0..<literal.count where Byte.lower(input[position + index]) != Byte.lower(literal[index]) {
            return false
        }
        return true
    }

    @inline(__always)
    static func hasLoweredLiteral(_ input: [UInt8], at position: Int, _ lowered: [UInt8]) -> Bool {
        let count = lowered.count
        guard position + count <= input.count else { return false }
        for index in 0..<count where Byte.lower(input[position + index]) != lowered[index] {
            return false
        }
        return true
    }

    /// A decimal number with an optional sign at `position`, as `strtol` reads one. Returns the value and the
    /// position after it, or nil when there are no digits or the value does not fit.
    static func number(_ input: [UInt8], at position: Int) -> (value: Int, end: Int)? {
        var index = position
        var negative = false
        if at(input, index) == Byte.minus || at(input, index) == Byte.plus {
            negative = at(input, index) == Byte.minus
            index += 1
        }
        let digits = index
        var value = 0
        while Byte.isDigit(at(input, index)) {
            let (scaled, overflowScale) = value.multipliedReportingOverflow(by: 10)
            let (next, overflowAdd) = scaled.addingReportingOverflow(Int(input[index] - 0x30))
            if overflowScale || overflowAdd { return nil }
            value = next
            index += 1
        }
        guard index > digits else { return nil }
        return (negative ? -value : value, index)
    }

    /// The command parser's `string` and `word` tokens (i3's `parse_string`). A token that starts with a
    /// double quote runs to the closing quote (or the end of the input); otherwise a string runs to `;`, `,`
    /// or the end of the line and a word to the next delimiter. `\"` and `\\` are unescaped, every other
    /// backslash is kept. `position` moves past the token, not past a closing quote.
    ///
    /// One deliberate difference from i3: trailing blanks of an unquoted string are dropped, so
    /// `workspace 1 , kill` names workspace "1", not "1 ".
    static func commandString(_ input: [UInt8], _ position: inout Int, asWord: Bool) -> String? {
        let start = position
        var beginning = position
        var quoted = false
        if at(input, position) == Byte.quote {
            quoted = true
            beginning += 1
            position += 1
            while at(input, position) != Byte.nul && at(input, position) != Byte.quote {
                if at(input, position) == Byte.backslash && at(input, position + 1) != Byte.nul { position += 1 }
                position += 1
            }
            position = min(position, input.count)
        } else if asWord {
            while !Byte.endsWord(at(input, position)) { position += 1 }
        } else {
            while true {
                let byte = at(input, position)
                if byte == Byte.semicolon || byte == Byte.comma || byte == Byte.nul || byte == Byte.cr
                    || byte == Byte.lf { break }
                position += 1
            }
        }
        var end = position
        if !quoted && !asWord {
            while end > beginning && Byte.isBlank(input[end - 1]) { end -= 1 }
        }
        guard end > beginning else {
            position = start
            return nil
        }
        return unescape(input, beginning, end, backslashToo: true)
    }

    /// The config parser's `string` and `word` tokens. A string runs to the end of the line, a quoted token to
    /// the next quote that has no backslash before it, and only `\"` is unescaped. The caller hands in one
    /// logical line, so a missing closing quote costs that line, not the rest of the file. Trailing blanks of
    /// an unquoted string are dropped.
    static func configString(_ input: [UInt8], _ position: inout Int, asWord: Bool) -> String? {
        let start = position
        var beginning = position
        var quoted = false
        if at(input, position) == Byte.quote {
            quoted = true
            beginning += 1
            position += 1
            while true {
                let byte = at(input, position)
                if byte == Byte.nul || byte == Byte.lf || byte == Byte.cr { break }
                if byte == Byte.quote && input[position - 1] != Byte.backslash { break }
                position += 1
            }
            position = min(position, input.count)
        } else if asWord {
            while !Byte.endsWord(at(input, position)) { position += 1 }
        } else {
            while true {
                let byte = at(input, position)
                if byte == Byte.nul || byte == Byte.cr || byte == Byte.lf { break }
                position += 1
            }
        }
        var end = position
        if !quoted && !asWord {
            while end > beginning && Byte.isBlank(input[end - 1]) { end -= 1 }
        }
        guard end > beginning else {
            position = start
            return nil
        }
        return unescape(input, beginning, end, backslashToo: false)
    }

    private static func unescape(_ input: [UInt8], _ beginning: Int, _ end: Int, backslashToo: Bool) -> String {
        var hasBackslash = false
        var scan = beginning
        while scan < end {
            if input[scan] == Byte.backslash {
                hasBackslash = true
                break
            }
            scan += 1
        }
        if !hasBackslash {
            return String(decoding: input[beginning..<end], as: UTF8.self)
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(end - beginning)
        var index = beginning
        while index < end {
            if input[index] == Byte.backslash, index + 1 < end,
               input[index + 1] == Byte.quote || (backslashToo && input[index + 1] == Byte.backslash) {
                index += 1
            }
            bytes.append(input[index])
            index += 1
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// i3's `parse_long`: the whole string is one number. Base 0 also takes `0x` hexadecimal and leading-zero
    /// octal, as `strtol` does.
    static func wholeNumber(_ text: String, base: Int = 10) -> Int? {
        var digits = Substring(text)
        var negative = false
        if digits.hasPrefix("+") || digits.hasPrefix("-") {
            negative = digits.hasPrefix("-")
            digits = digits.dropFirst()
        }
        var radix = base
        if base == 0 {
            if digits.hasPrefix("0x") || digits.hasPrefix("0X") {
                radix = 16
                digits = digits.dropFirst(2)
            } else if digits.hasPrefix("0") && digits.count > 1 {
                radix = 8
                digits = digits.dropFirst()
            } else {
                radix = 10
            }
        }
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let value = Int(digits, radix: radix) else { return nil }
        return negative ? -value : value
    }

    /// i3's `ws_name_to_number`: the non-negative number a workspace name starts with, or nil.
    static func workspaceNumber(_ name: String) -> Int? {
        let bytes = Array(name.utf8)
        var index = 0
        while Byte.isBlank(at(bytes, index)) || at(bytes, index) == Byte.lf || at(bytes, index) == Byte.cr {
            index += 1
        }
        guard let (value, _) = number(bytes, at: index), value >= 0, value <= Int(Int32.max) else { return nil }
        return value
    }
}

/// The number a workspace name starts with, as i3 reads it: `3` for "3" and for "3: mail", nil for "mail".
public func workspaceNumber(ofName name: String) -> Int? { Lex.workspaceNumber(name) }

/// i3's boolean words. `eval_boolstr` takes the true ones as true and everything else as false.
let trueWords = ["1", "yes", "true", "on", "enable", "active"]
let falseWords = ["0", "no", "false", "off", "disable", "inactive"]

func isTrueWord(_ word: String) -> Bool { trueWords.contains(word.lowercased()) }
func isFalseWord(_ word: String) -> Bool { falseWords.contains(word.lowercased()) }
