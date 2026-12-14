import Foundation

/// One token a parser state accepts, in the vocabulary of i3's parser specs.
enum Token: Equatable {
    /// A keyword, matched as a case-insensitive prefix exactly as i3 does.
    case literal(String)
    case word
    case string
    case number
    /// The end of a command (`,`, `;` or the end of the input) or of a config line.
    case end

    /// How i3 lists the token in "Expected one of these tokens: ...".
    var display: String {
        switch self {
        case .literal(let text): "'\(text)'"
        case .word: "<word>"
        case .string: "<string>"
        case .number: "<number>"
        case .end: "<end>"
        }
    }

    static func literals(_ texts: String...) -> [Token] { texts.map(Token.literal) }
    static func literals(_ texts: [String]) -> [Token] { texts.map(Token.literal) }
}

/// What a token matched.
enum TokenMatch: Equatable {
    /// The literal as it is spelled in the token list, not as typed.
    case literal(String)
    case word(String)
    case string(String)
    case number(Int)
    /// The byte that ended the command: `,`, `;` or NUL. Always NUL for config lines.
    case end(UInt8)
}

/// A parse failure at a byte offset of the scanned input.
struct ScanError: Error, Equatable {
    var position: Int
    var message: String
    /// How many bytes the error is about, for the `^^^` underline. Nil underlines to the end of the input.
    var length: Int?

    static func expected(_ tokens: [Token], at position: Int) -> ScanError {
        ScanError(position: position,
                  message: "Expected one of these tokens: " + tokens.map(\.display).joined(separator: ", "))
    }
}

/// i3's token loop: skip blanks, then try each token of the current state in order and take the first that
/// matches.
struct Scanner {
    enum Flavor {
        /// The command language: `end` is `,`, `;` or the end; strings stop at `,` and `;` and unescape `\\`.
        case command
        /// One logical config line: `end` is the end of the line; strings run to it.
        case config
    }

    let input: [UInt8]
    let flavor: Flavor
    var position = 0
    /// Where the most recent token started, after the blanks before it.
    private(set) var tokenStart = 0
    /// Set when an `end` token matched, to the byte it consumed.
    var consumedEnd: UInt8?

    init(_ text: String, flavor: Flavor) {
        input = Array(text.utf8)
        self.flavor = flavor
    }

    var isAtEnd: Bool { position >= input.count }

    mutating func skipBlanks() {
        while position < input.count {
            let byte = input[position]
            let skip = Byte.isBlank(byte) || (flavor == .command && (byte == Byte.cr || byte == Byte.lf))
            guard skip else { break }
            position += 1
        }
    }

    /// The first of `tokens` that matches at the current position. Throws i3's "Expected one of these
    /// tokens" error, positioned after the blanks, when none does.
    mutating func next(_ tokens: [Token]) throws(ScanError) -> TokenMatch {
        skipBlanks()
        tokenStart = position
        for token in tokens {
            if let match = attempt(token) { return match }
        }
        throw ScanError.expected(tokens, at: position)
    }

    mutating func next(_ tokens: Token...) throws(ScanError) -> TokenMatch { try next(tokens) }

    /// The rest of the input from the current position, without leading blanks. For error recovery and for
    /// i3's `IGNORE_LINE` states.
    mutating func rest() -> String {
        skipBlanks()
        let text = String(decoding: input[min(position, input.count)...], as: UTF8.self)
        position = input.count
        return text
    }

    private mutating func attempt(_ token: Token) -> TokenMatch? {
        switch token {
        case .literal(let text):
            let bytes = Array(text.utf8)
            guard Lex.hasLiteral(input, at: position, bytes) else { return nil }
            position += bytes.count
            return .literal(text)
        case .end:
            let byte = Lex.at(input, position)
            switch flavor {
            case .command:
                guard byte == Byte.nul || byte == Byte.comma || byte == Byte.semicolon else { return nil }
            case .config:
                guard byte == Byte.nul || byte == Byte.lf || byte == Byte.cr else { return nil }
            }
            if position < input.count { position += 1 }
            consumedEnd = flavor == .command ? byte : Byte.nul
            return .end(consumedEnd!)
        case .number:
            guard let (value, end) = Lex.number(input, at: position) else { return nil }
            position = end
            return .number(value)
        case .word, .string:
            var cursor = position
            let asWord = token == .word
            let value = flavor == .command
                ? Lex.commandString(input, &cursor, asWord: asWord)
                : Lex.configString(input, &cursor, asWord: asWord)
            guard let value else { return nil }
            position = cursor
            if Lex.at(input, position) == Byte.quote { position += 1 }
            return asWord ? .word(value) : .string(value)
        }
    }

    /// The character column (0-based) of a byte offset, for messages.
    func column(ofByte offset: Int) -> Int {
        String(decoding: input[0..<min(max(offset, 0), input.count)], as: UTF8.self).count
    }
}
