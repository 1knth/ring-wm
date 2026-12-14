import Foundation

/// The command-line client, `ring msg`: the counterpart of `i3-msg`.
public enum MsgCommand {
    public static let usage = "ring msg [-q] [-v] [-h] [-s <socket>] [-t <type>] [-m] [-r] [<message>...]"

    public enum ExitCode {
        public static let success: Int32 = 0
        /// The server could not be reached, the arguments were wrong, or the conversation broke.
        public static let failure: Int32 = 1
        /// The server ran the message and at least one command in it failed.
        public static let commandFailed: Int32 = 2
    }

    /// The message types `-t` accepts, in the order the help lists them.
    static let types: [IPCMessageType] = [
        .runCommand, .getWorkspaces, .getOutputs, .getTree, .getMarks, .getBarConfig, .getVersion,
        .getBindingModes, .getConfig, .sendTick, .subscribe, .getBindingState, .sync,
    ]

    /// Runs `ring msg` and returns the exit code for the process.
    ///
    /// - Parameters:
    ///   - arguments: Everything after `ring msg`.
    ///   - socketPath: Called for the socket to connect to unless `-s` names one.
    ///   - standardOutput: Receives text for standard output, line breaks included. In monitor mode
    ///     each event is one call, so a sink that does not buffer delivers events as they happen.
    ///   - standardError: Receives text for standard error, line breaks included.
    ///   - stdoutIsTerminal: Whether standard output is a terminal. Replies are indented for reading
    ///     when it is, unless `-r` is given.
    ///   - version: Printed by `-v` and `-h`.
    ///   - connectTimeout: How long connecting may take. Nil waits forever.
    ///   - replyTimeout: How long the reply may take. Nil waits forever, as i3-msg does. Waiting for
    ///     subscribed events is never limited.
    public static func run(
        arguments: [String],
        socketPath: () -> String = { IPCSocketPath.resolve() },
        standardOutput: (String) -> Void = MsgCommand.writeToStandardOutput,
        standardError: (String) -> Void = MsgCommand.writeToStandardError,
        stdoutIsTerminal: Bool = isatty(STDOUT_FILENO) != 0,
        version: String = "",
        connectTimeout: TimeInterval? = 5,
        replyTimeout: TimeInterval? = nil
    ) -> Int32 {
        let title = version.isEmpty ? "ring msg" : "ring msg \(version)"
        let invocation: Invocation
        switch parse(arguments) {
        case .version:
            standardOutput(title + "\n")
            return ExitCode.success
        case .help:
            standardOutput(title + "\n" + help)
            return ExitCode.success
        case .usageError(let problem):
            standardError("ring msg: \(problem)\n")
            standardError("usage: \(usage)\n")
            return ExitCode.failure
        case .invocation(let parsed):
            invocation = parsed
        }

        func show(_ payload: Data) {
            if stdoutIsTerminal, !invocation.raw, let indented = IPCJSON.prettyPrinted(payload) {
                standardOutput(indented + "\n")
            } else {
                standardOutput(String(decoding: payload, as: UTF8.self) + "\n")
            }
        }

        let client: IPCClient
        do {
            client = try IPCClient(
                path: invocation.socket ?? socketPath(), connectTimeout: connectTimeout, timeout: replyTimeout)
        } catch {
            standardError("ring msg: \(error)\n")
            return ExitCode.failure
        }
        defer { client.close() }

        do {
            let reply = try client.request(type: invocation.type.rawValue, payload: Data(invocation.payload.utf8))
            switch invocation.type {
            case .runCommand:
                guard let failures = commandFailures(in: reply) else {
                    standardError("ring msg: IPC: could not parse the JSON reply\n")
                    return ExitCode.failure
                }
                for line in failures { standardError(line + "\n") }
                // One failed command does not mean all of them failed, so the reply is shown either way.
                if !invocation.quiet { show(reply) }
                return failures.isEmpty ? ExitCode.success : ExitCode.commandFailed

            case .subscribe:
                guard IPCJSON.successFlag(reply) == true else {
                    let names = IPCEventType.allCases.map(\.name).joined(separator: ", ")
                    standardError("ring msg: the subscription was rejected: "
                        + "the message must be a JSON array of event names (\(names))\n")
                    return ExitCode.failure
                }
                // The reply to the subscription itself is not shown, only the events.
                guard invocation.monitor else {
                    let event = try client.nextEvent()
                    if !invocation.quiet { show(event.payload) }
                    return ExitCode.success
                }
                // One line per event, flushed as it comes, until ring closes the connection. That
                // is how monitoring ends, so it is not an error.
                while true {
                    let event: IPCMessage
                    do {
                        event = try client.nextEvent()
                    } catch IPCClientError.connectionClosed {
                        return ExitCode.success
                    }
                    if !invocation.quiet { standardOutput(event.text + "\n") }
                }

            default:
                if !invocation.quiet { show(reply) }
                return ExitCode.success
            }
        } catch {
            standardError("ring msg: IPC: \(error)\n")
            return ExitCode.failure
        }
    }

    /// Writes to the process's standard output without buffering.
    public static func writeToStandardOutput(_ text: String) {
        write(text, to: STDOUT_FILENO)
    }

    /// Writes to the process's standard error without buffering.
    public static func writeToStandardError(_ text: String) {
        write(text, to: STDERR_FILENO)
    }

    // MARK: - Replies

    /// The lines i3-msg prints for the commands of a reply that failed: none when all succeeded,
    /// and nil when the reply is not JSON.
    static func commandFailures(in reply: Data) -> [String]? {
        guard let object = try? JSONSerialization.jsonObject(with: reply, options: [.fragmentsAllowed]) else {
            return nil
        }
        var lines: [String] = []
        for case let result as [String: Any] in (object as? [Any]) ?? [object] {
            if result["success"] as? Bool == true { continue }
            // A command that could not be parsed comes with the input and a line of carets under
            // the part the parser stopped at, which line up under the input as printed.
            if result["parse_error"] as? Bool == true || result["input"] != nil {
                lines.append("ERROR: Your command: \(result["input"] as? String ?? "")")
                lines.append("ERROR:               \(result["errorposition"] as? String ?? "")")
            }
            lines.append("ERROR: \(result["error"] as? String ?? "unknown error")")
        }
        return lines
    }

    // MARK: - Arguments

    struct Invocation: Equatable {
        var quiet = false
        var monitor = false
        var raw = false
        var socket: String?
        var type = IPCMessageType.runCommand
        var payload = ""
    }

    enum Parsed: Equatable {
        case invocation(Invocation)
        case version
        case help
        case usageError(String)
    }

    private enum Option: CaseIterable {
        case socket, type, version, quiet, monitor, help, raw

        var name: String {
            switch self {
            case .socket: return "socket"
            case .type: return "type"
            case .version: return "version"
            case .quiet: return "quiet"
            case .monitor: return "monitor"
            case .help: return "help"
            case .raw: return "raw"
            }
        }

        var letter: Character { name.first! }
        var takesValue: Bool { self == .socket || self == .type }
    }

    /// Reads the arguments the way i3-msg's `getopt_long` does: options may be bundled (`-qr`), may
    /// come after message words, may be spelled out (`--type=get_tree`) or abbreviated (`--ty`), and
    /// `--` ends them. `-v` and `-h` take effect where they stand, ahead of any later mistake. One
    /// addition: a word such as `-10` is part of the message, not a bundle of options.
    static func parse(_ arguments: [String]) -> Parsed {
        var invocation = Invocation()
        var words: [String] = []
        var optionsEnded = false
        var index = 0

        /// Applies one option. Returns what to stop with, or nil to carry on.
        func apply(_ option: Option, _ value: String?) -> Parsed? {
            switch option {
            case .quiet: invocation.quiet = true
            case .monitor: invocation.monitor = true
            case .raw: invocation.raw = true
            case .version: return .version
            case .help: return .help
            case .socket: invocation.socket = value
            case .type:
                guard let type = IPCMessageType(name: value ?? ""), types.contains(type) else {
                    let known = types.map(\.name).joined(separator: ", ")
                    return .usageError("unknown message type \"\(value ?? "")\"\nKnown types: \(known)")
                }
                invocation.type = type
            }
            return nil
        }

        while index < arguments.count {
            let argument = arguments[index]
            index += 1
            if optionsEnded || !isOption(argument) {
                words.append(argument)
            } else if argument == "--" {
                optionsEnded = true
            } else if argument.hasPrefix("--") {
                let body = argument.dropFirst(2)
                let separator = body.firstIndex(of: "=")
                let name = String(body[..<(separator ?? body.endIndex)])
                var value = separator.map { String(body[body.index(after: $0)...]) }
                let matches = Option.allCases.filter { $0.name == name }
                let candidates = matches.isEmpty ? Option.allCases.filter { $0.name.hasPrefix(name) } : matches
                guard candidates.count == 1, let option = candidates.first else {
                    return .usageError("unrecognized option '--\(name)'")
                }
                if option.takesValue {
                    if value == nil {
                        guard index < arguments.count else {
                            return .usageError("option '--\(option.name)' requires an argument")
                        }
                        value = arguments[index]
                        index += 1
                    }
                } else if value != nil {
                    return .usageError("option '--\(option.name)' doesn't allow an argument")
                }
                if let stop = apply(option, value) { return stop }
            } else {
                var letters = argument.dropFirst()
                while let letter = letters.popFirst() {
                    guard let option = Option.allCases.first(where: { $0.letter == letter }) else {
                        return .usageError("invalid option -- '\(letter)'")
                    }
                    var value: String?
                    if option.takesValue {
                        if letters.isEmpty {
                            guard index < arguments.count else {
                                return .usageError("option requires an argument -- '\(letter)'")
                            }
                            value = arguments[index]
                            index += 1
                        } else {
                            // The rest of the bundle is the value, as in `-tget_tree`.
                            value = String(letters)
                            letters = ""
                        }
                    }
                    if let stop = apply(option, value) { return stop }
                }
            }
        }

        if invocation.monitor, invocation.type != .subscribe {
            return .usageError("The monitor option -m is used with -t SUBSCRIBE exclusively.")
        }
        // All words make up the message, so `ring msg mark foo` needs no quoting.
        invocation.payload = words.joined(separator: " ")
        return .invocation(invocation)
    }

    /// Whether an argument is read as options. A lone `-` and negative numbers are message words.
    private static func isOption(_ argument: String) -> Bool {
        guard argument.count > 1, argument.hasPrefix("-") else { return false }
        let rest = argument.dropFirst()
        if let first = rest.first, first.isASCII, first.isNumber { return false }
        if rest.first == ".", let second = rest.dropFirst().first, second.isASCII, second.isNumber { return false }
        return true
    }

    private static var help: String {
        """
        \(usage)

        Sends a message to ring over its i3-compatible IPC socket and prints the reply.

          -q, --quiet            do not print the reply
          -v, --version          print the version and exit
          -h, --help             print this help and exit
          -s, --socket <socket>  the socket to connect to, instead of $RINGSOCK, $I3SOCK or the default
          -t, --type <type>      the type of the message (default: command)
          -m, --monitor          with -t subscribe, print every event, one per line, until
                                 the connection closes (without it, exit after the first)
          -r, --raw              print replies as received, even on a terminal

        Types: \(types.map(\.name).joined(separator: ", "))

        Exit status: 0 on success, 1 if ring cannot be reached or the arguments are wrong,
        2 if a command failed.

        """
    }

    // MARK: - Output

    private static func write(_ text: String, to descriptor: Int32) {
        var remaining = Array(text.utf8)[...]
        while !remaining.isEmpty {
            let (written, code) = remaining.withUnsafeBytes { bytes -> (Int, Int32) in
                let written = Darwin.write(descriptor, bytes.baseAddress, bytes.count)
                return (written, written < 0 ? errno : 0)
            }
            if written > 0 {
                remaining = remaining.dropFirst(written)
            } else if code == EINTR {
                continue
            } else if Posix.isWouldBlock(code) {
                // A terminal or pipe that was made non-blocking. Wait until it takes more.
                var entry = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                _ = poll(&entry, 1, -1)
            } else {
                return
            }
        }
    }
}
