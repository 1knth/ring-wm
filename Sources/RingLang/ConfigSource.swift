import Foundation

/// How the config parser reaches files: reading the main config and whatever `include` names. Tests use
/// `inMemory`; the app uses `live`.
public struct ConfigFileSystem: Sendable {
    /// The contents of a file, nil when it does not exist or cannot be read.
    public var read: @Sendable (String) -> String?
    /// The existing paths an absolute glob pattern matches, sorted. A pattern without glob characters matches
    /// itself when the file exists.
    public var glob: @Sendable (String) -> [String]
    /// The path that identifies a file, for `include` cycle protection: symlinks and `..` resolved.
    public var canonicalPath: @Sendable (String) -> String
    /// What `~` expands to.
    public var homeDirectory: String

    public init(read: @escaping @Sendable (String) -> String?, glob: @escaping @Sendable (String) -> [String],
                canonicalPath: @escaping @Sendable (String) -> String, homeDirectory: String) {
        self.read = read
        self.glob = glob
        self.canonicalPath = canonicalPath
        self.homeDirectory = homeDirectory
    }

    /// The real file system.
    public static var live: ConfigFileSystem {
        ConfigFileSystem(
            read: { path in try? String(contentsOfFile: path, encoding: .utf8) },
            glob: { pattern in
                var result = glob_t()
                defer { globfree(&result) }
                guard Darwin.glob(pattern, 0, nil, &result) == 0 else { return [] }
                return (0..<Int(result.gl_pathc)).compactMap { index in
                    result.gl_pathv[index].map { String(cString: $0) }
                }
            },
            canonicalPath: { path in URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path },
            homeDirectory: NSHomeDirectory())
    }

    /// A file system made of the given files, keyed by absolute path.
    public static func inMemory(_ files: [String: String], homeDirectory: String = "/Users/test") -> ConfigFileSystem {
        let normalized = Dictionary(files.map { (normalize($0.key), $0.value) }, uniquingKeysWith: { $1 })
        return ConfigFileSystem(
            read: { path in normalized[normalize(path)] },
            glob: { pattern in
                let pattern = normalize(pattern)
                return normalized.keys.filter { fnmatch(pattern, $0, FNM_PATHNAME) == 0 }.sorted()
            },
            canonicalPath: { normalize($0) },
            homeDirectory: homeDirectory)
    }

    private static func normalize(_ path: String) -> String { (path as NSString).standardizingPath }

    /// `pattern` with `~` expanded and made absolute against `directory`.
    func absolutePattern(_ pattern: String, relativeTo directory: String) -> String {
        var expanded = pattern
        if expanded == "~" {
            expanded = homeDirectory
        } else if expanded.hasPrefix("~/") {
            expanded = homeDirectory + expanded.dropFirst()
        }
        if !expanded.hasPrefix("/") { expanded = (directory as NSString).appendingPathComponent(expanded) }
        return expanded
    }
}

/// A config line after `\` continuations are joined, with the number of the physical line it starts on.
struct LogicalLine {
    var text: String
    var number: Int
}

enum ConfigPreprocessor {
    /// Splits a file into logical lines. A line ending in `\` continues on the next one (the backslash and
    /// the line break are dropped, the next line's indentation kept), except in comments, as in i3.
    static func logicalLines(_ text: String) -> [LogicalLine] {
        var physical = text.components(separatedBy: "\n")
        if physical.last == "" { physical.removeLast() }
        var lines: [LogicalLine] = []
        var pending: LogicalLine?
        for (index, raw) in physical.enumerated() {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            var current = pending.map { LogicalLine(text: $0.text + line, number: $0.number) }
                ?? LogicalLine(text: line, number: index + 1)
            pending = nil
            let isComment = current.text.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("#")
            if current.text.hasSuffix("\\") && !isComment && index + 1 < physical.count {
                current.text.removeLast()
                pending = current
                continue
            }
            lines.append(current)
        }
        if let pending { lines.append(pending) }
        return lines
    }

    /// The first blank-separated word of a line and the rest after it, blanks trimmed.
    static func splitWord(_ text: Substring) -> (word: Substring, rest: Substring) {
        let trimmed = text.drop(while: { $0 == " " || $0 == "\t" })
        let word = trimmed.prefix(while: { $0 != " " && $0 != "\t" })
        var rest = trimmed.dropFirst(word.count).drop(while: { $0 == " " || $0 == "\t" })
        while let last = rest.last, last == " " || last == "\t" { rest = rest.dropLast() }
        return (word, rest)
    }
}

/// The config's `set` variables, i3's way: kept longest name first, matched without regard to ASCII case, and
/// replaced textually, nearest occurrence first. A value is inserted as is; variables inside it are not
/// expanded again.
struct ConfigVariables {
    private(set) var entries: [(name: String, value: String)] = []

    /// Defines or redefines a variable. Redefinition keeps the position; a new name goes before the first
    /// entry that is not longer than it.
    mutating func set(_ name: String, _ value: String) {
        if let index = entries.firstIndex(where: { $0.name == name }) {
            entries[index].value = value
            return
        }
        let index = entries.firstIndex { name.utf8.count >= $0.name.utf8.count } ?? entries.count
        entries.insert((name, value), at: index)
    }

    func value(of name: String) -> String? { entries.first { $0.name == name }?.value }

    func substitute(_ line: String) -> String {
        guard !entries.isEmpty, line.contains("$") else { return line }
        let input = Array(line.utf8)
        let names = entries.map { Array($0.name.utf8) }
        let values = entries.map { Array($0.value.utf8) }
        var output: [UInt8] = []
        output.reserveCapacity(input.count)
        var walk = 0
        while walk < input.count {
            var nearest: (index: Int, position: Int)?
            for (index, name) in names.enumerated() {
                guard let position = find(name, in: input, from: walk) else { continue }
                if nearest == nil || position < nearest!.position { nearest = (index, position) }
            }
            guard let nearest else {
                output.append(contentsOf: input[walk...])
                break
            }
            output.append(contentsOf: input[walk..<nearest.position])
            output.append(contentsOf: values[nearest.index])
            walk = nearest.position + names[nearest.index].count
        }
        return String(decoding: output, as: UTF8.self)
    }

    /// `strcasestr`: the first position at or after `start` where `needle` occurs, ASCII case ignored.
    private func find(_ needle: [UInt8], in haystack: [UInt8], from start: Int) -> Int? {
        guard !needle.isEmpty, haystack.count - start >= needle.count else { return nil }
        for position in start...(haystack.count - needle.count)
        where Lex.hasLiteral(haystack, at: position, needle) {
            return position
        }
        return nil
    }
}
