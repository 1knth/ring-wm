import RingModel
import Foundation

/// A compiled criteria regular expression. i3 uses PCRE; ring uses NSRegularExpression (ICU), which
/// understands the same everyday syntax, `(?i)` included. Matching is case sensitive unless the pattern says
/// otherwise, as in i3. Two patterns are equal when their sources are.
public struct CriteriaRegex: @unchecked Sendable, Equatable, CustomStringConvertible {
    public let source: String
    private let regex: NSRegularExpression

    /// Throws a message naming the pattern when it does not compile.
    public init(_ source: String) throws(CriteriaError) {
        do {
            regex = try NSRegularExpression(pattern: source)
        } catch {
            throw CriteriaError(message: "Invalid regular expression \"\(source)\"")
        }
        self.source = source
    }

    public func matches(_ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    public var description: String { source }

    public static func == (a: CriteriaRegex, b: CriteriaRegex) -> Bool { a.source == b.source }
}

/// What a criterion value that can say `__focused__` holds.
public enum CriteriaValue<Value: Sendable & Equatable>: Sendable, Equatable {
    /// `__focused__`: the same value as the focused window's.
    case focused
    case value(Value)
}

/// A criteria value that failed to parse.
public struct CriteriaError: Error, Sendable, Equatable {
    public var message: String
}

/// One `key=value` (or flag) inside `[...]`.
public enum Criterion: Sendable, Equatable {
    /// i3's `class`: the app's name.
    case `class`(CriteriaValue<CriteriaRegex>)
    /// i3's `instance`: the bundle identifier.
    case instance(CriteriaValue<CriteriaRegex>)
    case title(CriteriaValue<CriteriaRegex>)
    /// The Accessibility subrole.
    case windowRole(CriteriaValue<CriteriaRegex>)
    case windowType(CriteriaValue<WindowType>)
    case machine(CriteriaValue<CriteriaRegex>)
    /// The WindowServer window number.
    case id(WindowID)
    case conID(CriteriaValue<ConID>)
    case conMark(CriteriaRegex)
    case workspace(CriteriaValue<CriteriaRegex>)
    case urgent(UrgencyOrder)
    /// `floating`, `tiling`, `floating_from=` and `tiling_from=`: one setting in i3, the last one wins.
    case windowMode(WindowMode)
    /// `all`: matches every window.
    case all
    /// sway's `app_id`, ring's name for the bundle identifier.
    case appID(CriteriaValue<CriteriaRegex>)
    case pid(Int32)

    public enum UrgencyOrder: String, Sendable, Equatable {
        /// `latest`, `newest`, `recent` or `last`.
        case latest
        /// `oldest` or `first`.
        case oldest
    }

    public enum WindowMode: Sendable, Equatable {
        case floating, tiling
        case floatingFrom(Origin)
        case tilingFrom(Origin)
    }

    public enum Origin: String, Sendable, Equatable {
        case auto, user
    }

    /// The criteria key, as written in the config.
    public var key: String {
        switch self {
        case .class: "class"
        case .instance: "instance"
        case .title: "title"
        case .windowRole: "window_role"
        case .windowType: "window_type"
        case .machine: "machine"
        case .id: "id"
        case .conID: "con_id"
        case .conMark: "con_mark"
        case .workspace: "workspace"
        case .urgent: "urgent"
        case .windowMode(.floating): "floating"
        case .windowMode(.tiling): "tiling"
        case .windowMode(.floatingFrom): "floating_from"
        case .windowMode(.tilingFrom): "tiling_from"
        case .all: "all"
        case .appID: "app_id"
        case .pid: "pid"
        }
    }

    /// Which slot of i3's `Match` the criterion fills: a later criterion for the same slot replaces an
    /// earlier one.
    var slot: String {
        if case .windowMode = self { return "window_mode" }
        return key
    }

    /// The keys that take `=value`, in the order i3's parser tries them, then ring's.
    static let valueKeys = ["class", "instance", "window_role", "con_id", "id", "window_type", "con_mark", "title",
                            "urgent", "workspace", "machine", "floating_from", "tiling_from", "app_id", "pid"]
    /// The keys that stand alone.
    static let flagKeys = ["tiling", "floating", "all"]

    /// The criterion for one of `flagKeys`.
    static func flag(_ key: String) -> Criterion {
        switch key {
        case "tiling": .windowMode(.tiling)
        case "floating": .windowMode(.floating)
        default: .all
        }
    }

    /// The criterion for `key` (one of `valueKeys` or `flagKeys`) and its value, as i3's
    /// `match_parse_property` reads them.
    static func make(key: String, value: String?) throws(CriteriaError) -> Criterion {
        guard let value else { return flag(key) }
        let focused = value == "__focused__"
        func regex() throws(CriteriaError) -> CriteriaValue<CriteriaRegex> {
            focused ? .focused : .value(try CriteriaRegex(value))
        }
        switch key {
        case "class": return .class(try regex())
        case "instance": return .instance(try regex())
        case "window_role": return .windowRole(try regex())
        case "title": return .title(try regex())
        case "machine": return .machine(try regex())
        case "workspace": return .workspace(try regex())
        case "app_id": return .appID(try regex())
        case "con_mark": return .conMark(try CriteriaRegex(value))
        case "window_type":
            if focused { return .windowType(.focused) }
            guard let type = WindowType(rawValue: value.lowercased()), type != .unknown else {
                throw CriteriaError(message: "unknown window_type value \"\(value)\"")
            }
            return .windowType(.value(type))
        case "con_id":
            if focused { return .conID(.focused) }
            guard let id = Lex.wholeNumber(value, base: 0), id >= 0 else {
                throw CriteriaError(message: "invalid con_id value \"\(value)\"")
            }
            return .conID(.value(id))
        case "id":
            guard let id = Lex.wholeNumber(value, base: 0), id >= 0, id <= Int(UInt32.max) else {
                throw CriteriaError(message: "invalid id value \"\(value)\"")
            }
            return .id(WindowID(id))
        case "pid":
            guard let pid = Lex.wholeNumber(value, base: 10), pid >= 0, pid <= Int(Int32.max) else {
                throw CriteriaError(message: "invalid pid value \"\(value)\"")
            }
            return .pid(Int32(pid))
        case "urgent":
            switch value.lowercased() {
            case "latest", "newest", "recent", "last": return .urgent(.latest)
            case "oldest", "first": return .urgent(.oldest)
            default:
                throw CriteriaError(message: "unknown urgent value \"\(value)\" (expected latest, newest, recent, "
                    + "last, oldest or first)")
            }
        case "floating_from", "tiling_from":
            guard let origin = Origin(rawValue: value.lowercased()) else {
                throw CriteriaError(message: "invalid \(key) value \"\(value)\" (expected auto or user)")
            }
            return .windowMode(key == "floating_from" ? .floatingFrom(origin) : .tilingFrom(origin))
        default:
            throw CriteriaError(message: "unknown criterion \"\(key)\"")
        }
    }
}

/// `[class="Firefox" title="Inbox"]`: what windows a command or rule applies to. Every criterion must match.
public struct Criteria: Sendable, Equatable, CustomStringConvertible {
    public private(set) var criteria: [Criterion] = []

    public init(_ criteria: [Criterion] = []) {
        for criterion in criteria { add(criterion) }
    }

    /// Adds a criterion. As in i3, it replaces an earlier one for the same key (and `floating`, `tiling`,
    /// `floating_from` and `tiling_from` all share one key).
    public mutating func add(_ criterion: Criterion) {
        criteria.removeAll { $0.slot == criterion.slot }
        criteria.append(criterion)
    }

    /// No criteria at all: i3's `match_is_empty`. Commands with empty criteria apply to the focused container.
    public var isEmpty: Bool { criteria.isEmpty }

    /// Whether the criteria can only be checked against windows. i3 refuses `assign` with a window mode.
    var hasWindowMode: Bool { criteria.contains { if case .windowMode = $0 { true } else { false } } }

    /// Parses `[...]`, brackets included, as a command would. For tests and for tools; the command and config
    /// parsers read criteria inline.
    public static func parse(_ text: String) throws(CommandParseError) -> Criteria {
        var scanner = Scanner(text, flavor: .command)
        do throws(ScanError) {
            _ = try scanner.next(.literal("["))
            let criteria = try parseCriteria(&scanner)
            _ = try scanner.next(.end)
            guard scanner.isAtEnd else { throw ScanError.expected([.end], at: scanner.position) }
            return criteria
        } catch {
            throw CommandParseError(input: text, error: error, scanner: scanner)
        }
    }

    private static let criteriaTokens: [Token] = Token.literals(Criterion.valueKeys.filter { $0 != "app_id" && $0 != "pid" })
        + Token.literals(Criterion.flagKeys) + Token.literals("app_id", "pid", "]")
    private static let equalsTokens: [Token] = [.literal("=")]
    private static let wordTokens: [Token] = [.word]

    static func parseCriteria(_ scanner: inout Scanner) throws(ScanError) -> Criteria {
        var criteria = Criteria()
        while true {
            guard case .literal(let key) = try scanner.next(Self.criteriaTokens) else { continue }
            if key == "]" { return criteria }
            if Criterion.flagKeys.contains(key) {
                criteria.add(Criterion.flag(key))
                continue
            }
            _ = try scanner.next(Self.equalsTokens)
            guard case .word(let value) = try scanner.next(Self.wordTokens) else { continue }
            do {
                criteria.add(try Criterion.make(key: key, value: value))
            } catch {
                throw ScanError(position: scanner.tokenStart, message: error.message,
                                length: scanner.position - scanner.tokenStart)
            }
        }
    }

    /// The criteria in command syntax: `[class="^Firefox$" floating]`.
    public var description: String {
        "[" + criteria.map(Self.format).joined(separator: " ") + "]"
    }

    private static func format(_ criterion: Criterion) -> String {
        func regex(_ value: CriteriaValue<CriteriaRegex>) -> String {
            switch value {
            case .focused: "__focused__"
            case .value(let regex): CommandSyntax.quoted(regex.source)
            }
        }
        let key = criterion.key
        switch criterion {
        case .class(let value), .instance(let value), .title(let value), .windowRole(let value),
             .machine(let value), .workspace(let value), .appID(let value):
            return "\(key)=\(regex(value))"
        case .conMark(let value): return "\(key)=\(CommandSyntax.quoted(value.source))"
        case .windowType(.focused): return "\(key)=__focused__"
        case .windowType(.value(let type)): return "\(key)=\(type.rawValue)"
        case .id(let id): return "\(key)=\(id)"
        case .conID(.focused): return "\(key)=__focused__"
        case .conID(.value(let id)): return "\(key)=\(id)"
        case .pid(let pid): return "\(key)=\(pid)"
        case .urgent(let order): return "\(key)=\(order.rawValue)"
        case .windowMode(.floatingFrom(let origin)), .windowMode(.tilingFrom(let origin)):
            return "\(key)=\(origin.rawValue)"
        case .windowMode(.floating), .windowMode(.tiling), .all: return key
        }
    }
}

/// One container that criteria are matched against. The caller builds these from the tree: one per window
/// leaf, and one per split container that has marks or an id worth matching.
public struct MatchCandidate: Sendable, Equatable {
    public var conID: ConID
    /// Nil for a container without a window.
    public var windowID: WindowID?
    /// The app's name: i3's `class`.
    public var appName: String
    /// The bundle identifier: i3's `instance` and sway's `app_id`.
    public var bundleID: String
    public var title: String
    /// The Accessibility subrole: i3's `window_role`.
    public var role: String
    public var windowType: WindowType
    /// The host the window belongs to. Every macOS window is local, so this is the local host name.
    public var machine: String
    public var pid: Int32
    public var marks: [String]
    /// The name of the container's workspace, nil when it has none.
    public var workspace: String?
    public var floating: FloatingState
    /// When the window became urgent, in any monotonic unit; nil when it is not urgent.
    public var urgentSince: Double?

    public init(conID: ConID, windowID: WindowID? = nil, appName: String = "", bundleID: String = "",
                title: String = "", role: String = "", windowType: WindowType = .normal, machine: String = "",
                pid: Int32 = 0, marks: [String] = [], workspace: String? = nil, floating: FloatingState = .autoOff,
                urgentSince: Double? = nil) {
        self.conID = conID
        self.windowID = windowID
        self.appName = appName
        self.bundleID = bundleID
        self.title = title
        self.role = role
        self.windowType = windowType
        self.machine = machine
        self.pid = pid
        self.marks = marks
        self.workspace = workspace
        self.floating = floating
        self.urgentSince = urgentSince
    }

    /// A candidate for a window leaf.
    public init(conID: ConID, window: WindowInfo, machine: String = "", marks: [String] = [],
                workspace: String? = nil, floating: FloatingState = .autoOff, urgentSince: Double? = nil) {
        self.init(conID: conID, windowID: window.id, appName: window.appName, bundleID: window.bundleID,
                  title: window.title, role: window.role, windowType: window.type, machine: machine,
                  pid: window.pid, marks: marks, workspace: workspace, floating: floating,
                  urgentSince: urgentSince)
    }

    public var hasWindow: Bool { windowID != nil }
}

extension Criteria {
    /// Whether the candidate matches, as i3's `cmd_criteria_match_windows` decides it. `focused` is the
    /// focused container, for `__focused__`.
    ///
    /// A container without a window is only checked against `con_id` and `con_mark`, and matches when at
    /// least one of the two is given and passes; every other criterion is about windows and is not looked
    /// at, exactly as in i3. `urgent=latest|oldest` only checks that the window is urgent here; `filter`
    /// applies the "newest/oldest of all" part.
    public func matches(_ candidate: MatchCandidate, focused: MatchCandidate?) -> Bool {
        var accepted = false
        for criterion in criteria {
            switch criterion {
            case .conID(let value):
                accepted = true
                switch value {
                case .focused: if focused?.conID != candidate.conID { return false }
                case .value(let id): if id != candidate.conID { return false }
                }
            case .conMark(let regex):
                // i3 skips the mark check for containers that have no marks and are not windows.
                guard !candidate.marks.isEmpty || candidate.hasWindow else { continue }
                accepted = true
                if !candidate.marks.contains(where: regex.matches) { return false }
            default:
                continue
            }
        }
        guard candidate.hasWindow else { return accepted }
        return matchesWindow(candidate, focused: focused)
    }

    private func matchesWindow(_ candidate: MatchCandidate, focused: MatchCandidate?) -> Bool {
        func check(_ value: CriteriaValue<CriteriaRegex>, _ keyPath: KeyPath<MatchCandidate, String>) -> Bool {
            switch value {
            case .focused:
                guard let focused, focused.hasWindow else { return false }
                return focused[keyPath: keyPath] == candidate[keyPath: keyPath]
            case .value(let regex):
                return regex.matches(candidate[keyPath: keyPath])
            }
        }
        for criterion in criteria {
            let passes: Bool
            switch criterion {
            case .class(let value): passes = check(value, \.appName)
            case .instance(let value): passes = check(value, \.bundleID)
            case .appID(let value): passes = check(value, \.bundleID)
            case .title(let value): passes = check(value, \.title)
            case .windowRole(let value): passes = check(value, \.role)
            case .machine(let value): passes = check(value, \.machine)
            case .windowType(.focused):
                passes = focused?.hasWindow == true && focused?.windowType == candidate.windowType
                    && candidate.windowType != .unknown
            case .windowType(.value(let type)): passes = candidate.windowType == type
            case .id(let id): passes = candidate.windowID == id
            case .pid(let pid): passes = candidate.pid == pid
            case .conID, .conMark:
                passes = true // checked in matches(_:focused:)
            case .workspace(.focused):
                passes = candidate.workspace != nil && focused?.workspace == candidate.workspace
            case .workspace(.value(let regex)):
                passes = candidate.workspace.map(regex.matches) ?? false
            case .urgent:
                passes = candidate.urgentSince != nil
            case .windowMode(let mode):
                switch mode {
                case .floating: passes = candidate.floating.isFloating
                case .tiling: passes = !candidate.floating.isFloating
                case .floatingFrom(.auto): passes = candidate.floating == .autoOn
                case .floatingFrom(.user): passes = candidate.floating == .userOn
                case .tilingFrom(.auto): passes = candidate.floating == .autoOff
                case .tilingFrom(.user): passes = candidate.floating == .userOff
                }
            case .all:
                passes = true
            }
            if !passes { return false }
        }
        return true
    }

    /// The candidates that match, in their order. `urgent=latest` keeps only the urgent window(s) that became
    /// urgent last among all candidates, `urgent=oldest` the one(s) that did first, as in i3.
    public func filter(_ candidates: [MatchCandidate], focused: MatchCandidate?) -> [MatchCandidate] {
        var matched = candidates.filter { matches($0, focused: focused) }
        for case .urgent(let order) in criteria {
            let times = candidates.filter(\.hasWindow).compactMap(\.urgentSince)
            guard let extreme = order == .latest ? times.max() : times.min() else { return [] }
            matched = matched.filter { !$0.hasWindow || $0.urgentSince == extreme }
        }
        return matched
    }
}
