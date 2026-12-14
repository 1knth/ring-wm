import Foundation
import Testing
@testable import RingIPC

private struct MsgResult: Sendable {
    var code: Int32
    var out: String
    var err: String
}

/// Runs `ring msg` against `path`. Everything written is also appended to `live`, if given, so a
/// test can watch a run that has not finished.
private func msg(
    _ arguments: [String],
    path: String,
    terminal: Bool = false,
    live: Locked<String>? = nil
) -> MsgResult {
    var out = ""
    var err = ""
    let code = MsgCommand.run(
        arguments: arguments,
        socketPath: { path },
        standardOutput: { text in
            out += text
            live?.withLock { $0 += text }
        },
        standardError: { err += $0 },
        stdoutIsTerminal: terminal,
        version: "1.2.3",
        connectTimeout: patience,
        replyTimeout: patience
    )
    return MsgResult(code: code, out: out, err: err)
}

/// Answers like a small i3: commands by name, queries with something recognisable.
private func fakeI3(type: UInt32, payload: Data, reply: @escaping IPCServer.Reply) {
    let text = payload.text
    switch IPCMessageType(rawValue: type) {
    case .runCommand?:
        switch text {
        case "fail":
            reply(#"[{"success":true},{"success":false,"error":"No window matches"},{"success":false,"error":"Second"}]"#.data)
        case "parse":
            reply(#"[{"success":false,"parse_error":true,"error":"Expected one of these tokens: <end>","input":"focus sideways","errorposition":"      ^^^^^^^^"}]"#.data)
        case "garbage":
            reply("this is not JSON".data)
        default:
            reply(#"[{"success":true}]"#.data)
        }
    case .getTree?:
        reply(#"{"id":1,"nodes":[{"id":2,"nodes":[]}],"name":"root"}"#.data)
    case .getConfig?:
        reply(("{\"config\":" + IPCJSON.quoted(text) + "}").data)
    default:
        reply(#"{"type":\#(type)}"#.data)
    }
}

private let failureLines = "ERROR: No window matches\nERROR: Second\n"

@Suite struct MsgTests {
    @Test func runsACommand() throws {
        let harness = try Harness(handler: fakeI3)
        defer { harness.stop() }
        let result = msg(["focus", "left"], path: harness.path)
        #expect(result.code == 0)
        #expect(result.out == "[{\"success\":true}]\n")
        #expect(result.err == "")
    }

    @Test func reportsFailedCommandsAndExitsWithTwo() throws {
        let harness = try Harness(handler: fakeI3)
        defer { harness.stop() }
        let result = msg(["fail"], path: harness.path)
        #expect(result.code == 2)
        #expect(result.err == failureLines)
        // One failed command does not mean all failed, so the reply is still shown.
        #expect(result.out.hasPrefix("[{\"success\":true},{\"success\":false"))
    }

    @Test func pointsAtParseErrorsLikeI3Msg() throws {
        let harness = try Harness(handler: fakeI3)
        defer { harness.stop() }
        let result = msg(["parse"], path: harness.path)
        #expect(result.code == 2)
        // The carets line up under the command because both lines have the same prefix width.
        let pointer = "ERROR:               " + "      ^^^^^^^^"
        #expect(result.err == "ERROR: Your command: focus sideways\n\(pointer)\nERROR: Expected one of these tokens: <end>\n")
        #expect(pointer.firstIndex(of: "^")!.utf16Offset(in: pointer) == "ERROR: Your command: focus ".utf16.count)
    }

    @Test func quietPrintsNothingOnSuccessButStillReportsFailures() throws {
        let harness = try Harness(handler: fakeI3)
        defer { harness.stop() }
        let success = msg(["-q", "nop"], path: harness.path)
        #expect(success.code == 0)
        #expect(success.out == "")
        #expect(success.err == "")
        let query = msg(["--quiet", "-t", "get_tree"], path: harness.path)
        #expect(query.code == 0)
        #expect(query.out == "")
        let failure = msg(["-q", "fail"], path: harness.path)
        #expect(failure.code == 2)
        #expect(failure.out == "")
        #expect(failure.err == failureLines)
    }

    @Test func rejectsACommandReplyThatIsNotJSON() throws {
        let harness = try Harness(handler: fakeI3)
        defer { harness.stop() }
        let result = msg(["garbage"], path: harness.path)
        #expect(result.code == 1)
        #expect(result.err.contains("could not parse the JSON reply"))
    }

    @Test func prettyPrintsForATerminalUnlessRaw() throws {
        let harness = try Harness(handler: fakeI3)
        defer { harness.stop() }
        let raw = #"{"id":1,"nodes":[{"id":2,"nodes":[]}],"name":"root"}"# + "\n"
        let pretty = """
        {
            "id": 1,
            "nodes": [
                {
                    "id": 2,
                    "nodes": []
                }
            ],
            "name": "root"
        }

        """
        #expect(msg(["-t", "get_tree"], path: harness.path, terminal: true).out == pretty)
        #expect(msg(["-t", "get_tree", "-r"], path: harness.path, terminal: true).out == raw)
        #expect(msg(["--raw", "-t", "get_tree"], path: harness.path, terminal: true).out == raw)
        #expect(msg(["-t", "get_tree"], path: harness.path, terminal: false).out == raw)
        #expect(msg(["nop"], path: harness.path, terminal: true).out == "[\n    {\n        \"success\": true\n    }\n]\n")
    }

    @Test func joinsTheRemainingArgumentsAndIgnoresTypeCase() throws {
        let harness = try Harness(handler: fakeI3)
        defer { harness.stop() }
        let result = msg(["-t", "GET_CONFIG", "a", "b  c", "d"], path: harness.path)
        #expect(result.code == 0)
        #expect(result.out == "{\"config\":\"a b  c d\"}\n")
        #expect(msg(["-t", "Get_Config"], path: harness.path).out == "{\"config\":\"\"}\n")
    }

    @Test func sendsEveryQueryTypeWithItsNumber() throws {
        let harness = try Harness(handler: fakeI3)
        defer { harness.stop() }
        let types: [(String, UInt32)] = [
            ("get_workspaces", 1), ("get_outputs", 3), ("get_marks", 5), ("get_bar_config", 6),
            ("get_version", 7), ("get_binding_modes", 8), ("send_tick", 10), ("sync", 11),
            ("get_binding_state", 12),
        ]
        for (name, number) in types {
            let result = msg(["-t", name], path: harness.path)
            #expect(result.code == 0, "\(name)")
            #expect(result.out == "{\"type\":\(number)}\n", "\(name)")
        }
        #expect(msg(["-t", "command", "nop"], path: harness.path).out == "[{\"success\":true}]\n")
        #expect(msg(["-t", "run_command", "nop"], path: harness.path).out == "[{\"success\":true}]\n")
    }

    @Test func subscribePrintsTheFirstEventAndExits() throws {
        let harness = try Harness(handler: fakeI3)
        defer { harness.stop() }
        let path = harness.path
        let run = Background { msg(["-t", "subscribe", #"[ "workspace" ]"#], path: path) }
        #expect(eventually { harness.server.subscriberCount(for: .workspace) == 1 })
        harness.server.broadcast(event: .workspace, payload: #"{"change":"focus"}"#.data)
        harness.server.broadcast(event: .workspace, payload: #"{"change":"init"}"#.data)
        let result = try #require(run.wait())
        #expect(result.code == 0)
        #expect(result.out == "{\"change\":\"focus\"}\n")
        #expect(result.err == "")
        #expect(eventually { harness.server.clientCount == 0 })
    }

    @Test func monitorPrintsEveryEventUntilTheConnectionCloses() throws {
        let harness = try Harness(handler: fakeI3)
        defer { harness.stop() }
        let path = harness.path
        let live = Locked("")
        // On a terminal too, each event is one line.
        let run = Background {
            msg(["-t", "subscribe", "-m", #"["window","mode"]"#], path: path, terminal: true, live: live)
        }
        #expect(eventually { harness.server.subscriberCount(for: .mode) == 1 })
        harness.server.broadcast(event: .window, payload: #"{"change":"new","n":1}"#.data)
        harness.server.broadcast(event: .workspace, payload: #"{"change":"ignored"}"#.data)
        harness.server.broadcast(event: .mode, payload: #"{"change":"resize"}"#.data)
        harness.server.broadcast(event: .window, payload: #"{"change":"close"}"#.data)
        let expected = """
        {"change":"new","n":1}
        {"change":"resize"}
        {"change":"close"}

        """
        #expect(eventually { live.current == expected })
        harness.server.stop()
        let result = try #require(run.wait())
        #expect(result.code == 0)
        #expect(result.out == expected)
        #expect(result.err == "")
    }

    @Test func quietMonitorPrintsNothing() throws {
        let harness = try Harness(handler: fakeI3)
        defer { harness.stop() }
        let path = harness.path
        let run = Background { msg(["-qmt", "subscribe", #"["tick"]"#], path: path) }
        #expect(eventually { harness.server.subscriberCount(for: .tick) == 1 })
        harness.server.broadcastTick(payload: "x")
        harness.server.stop()
        let result = try #require(run.wait())
        #expect(result.code == 0)
        #expect(result.out == "")
    }

    @Test func subscribeWithoutMonitorFailsIfTheConnectionClosesFirst() throws {
        let harness = try Harness(handler: fakeI3)
        defer { harness.stop() }
        let path = harness.path
        let run = Background { msg(["-t", "subscribe", #"["shutdown"]"#], path: path) }
        #expect(eventually { harness.server.subscriberCount(for: .shutdown) == 1 })
        harness.server.stop()
        let result = try #require(run.wait())
        #expect(result.code == 1)
        #expect(result.err.contains("closed"))
    }

    @Test func reportsARejectedSubscription() throws {
        let harness = try Harness(handler: fakeI3)
        defer { harness.stop() }
        for payload in ["[workspace", #"["nonsense"]"#, ""] {
            let result = msg(["-t", "subscribe", payload], path: harness.path)
            #expect(result.code == 1)
            #expect(result.err.contains("subscription was rejected"))
            #expect(result.out == "")
        }
    }

    @Test func monitorNeedsSubscribe() {
        let resolved = Locked(0)
        var err = ""
        let code = MsgCommand.run(
            arguments: ["-m", "nop"],
            socketPath: {
                resolved.withLock { $0 += 1 }
                return "/nonexistent"
            },
            standardOutput: { _ in },
            standardError: { err += $0 },
            stdoutIsTerminal: false
        )
        #expect(code == 1)
        #expect(err.contains("The monitor option -m is used with -t SUBSCRIBE exclusively."))
        #expect(resolved.current == 0)
    }

    @Test func rejectsUsageErrors() {
        let cases: [([String], String)] = [
            (["-t", "get_everything"], "unknown message type \"get_everything\""),
            (["-x"], "invalid option -- 'x'"),
            (["--bogus"], "unrecognized option '--bogus'"),
            (["-t"], "option requires an argument -- 't'"),
            (["--socket"], "option '--socket' requires an argument"),
            (["--quiet=yes"], "option '--quiet' doesn't allow an argument"),
        ]
        for (arguments, problem) in cases {
            let result = msg(arguments, path: "/nonexistent")
            #expect(result.code == 1, "\(arguments)")
            #expect(result.err.contains(problem), "\(arguments): \(result.err)")
            #expect(result.err.contains("usage: ring msg"))
            #expect(result.out == "")
        }
    }

    @Test func printsVersionAndHelp() {
        let version = msg(["-v"], path: "/nonexistent")
        #expect(version.code == 0)
        #expect(version.out == "ring msg 1.2.3\n")
        let help = msg(["nop", "--help"], path: "/nonexistent")
        #expect(help.code == 0)
        #expect(help.out.hasPrefix("ring msg 1.2.3\n" + MsgCommand.usage + "\n"))
        #expect(help.out.contains("get_binding_state"))
        // Help and version act where they stand, ahead of a later mistake.
        #expect(msg(["-h", "-x"], path: "/nonexistent").code == 0)
    }

    @Test func failsWithOneWhenItCannotConnect() throws {
        let directory = try TestDirectory()
        defer { directory.remove() }
        let path = directory.file("s")
        let result = msg(["nop"], path: path)
        #expect(result.code == 1)
        #expect(result.err.contains("not running"))
        #expect(result.err.contains(path))
        #expect(result.out == "")
    }

    @Test func socketOptionOverridesTheResolver() throws {
        let harness = try Harness(handler: fakeI3)
        defer { harness.stop() }
        #expect(msg(["-s", harness.path, "nop"], path: "/nonexistent").code == 0)
        #expect(msg(["--socket=" + harness.path, "nop"], path: "/nonexistent").code == 0)
        #expect(msg(["nop", "--socket", harness.path], path: "/nonexistent").code == 0)
        #expect(msg(["-s" + harness.path, "nop"], path: "/nonexistent").code == 0)
    }

    @Test func failsWithOneOnAProtocolError() throws {
        let directory = try TestDirectory()
        defer { directory.remove() }
        let path = directory.file("s")
        let fake = try FakeServer(path: path) { fd in
            guard let request = FakeServer.readRequest(fd) else { return }
            if request.text == "close" { return }
            FakeServer.write(Data("not i3-ipc at all".utf8), to: fd)
        }
        defer { fake.close() }
        let garbled = msg(["nop"], path: path)
        #expect(garbled.code == 1)
        #expect(garbled.err.contains("protocol error"))
        let closed = msg(["close"], path: path)
        #expect(closed.code == 1)
        #expect(closed.err.contains("closed"))
    }

    @Test func parsesOptionsTheWayGetoptLongDoes() {
        typealias Invocation = MsgCommand.Invocation
        func parsed(_ arguments: [String]) -> Invocation? {
            if case .invocation(let invocation) = MsgCommand.parse(arguments) { return invocation }
            return nil
        }
        #expect(parsed([]) == Invocation())
        #expect(parsed(["focus", "-q", "left"]) == Invocation(quiet: true, payload: "focus left"))
        #expect(parsed(["-qr", "x"]) == Invocation(quiet: true, raw: true, payload: "x"))
        #expect(parsed(["-tget_tree"]) == Invocation(type: .getTree))
        #expect(parsed(["--ty=get_marks"]) == Invocation(type: .getMarks))
        #expect(parsed(["--type", "sync"]) == Invocation(type: .sync))
        #expect(parsed(["--mon", "-t", "subscribe", "[]"]) == Invocation(monitor: true, type: .subscribe, payload: "[]"))
        #expect(parsed(["--", "-q", "--raw"]) == Invocation(payload: "-q --raw"))
        #expect(parsed(["resize", "grow", "-10", "-", "-.5"]) == Invocation(payload: "resize grow -10 - -.5"))
        #expect(parsed(["-s", "/a", "-s", "/b"]) == Invocation(socket: "/b"))
        #expect(parsed(["-s", "-q"]) == Invocation(socket: "-q"))
        #expect(MsgCommand.parse(["-v", "-t", "nope"]) == .version)
        #expect(MsgCommand.parse(["--he"]) == .help)
        // `--s` could be `--socket` only; `--r` only `--raw`. Something shared by none is unknown.
        #expect(parsed(["--s", "/x"]) == Invocation(socket: "/x"))
        #expect(parsed(["--r"]) == Invocation(raw: true))
    }
}
