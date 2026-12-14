import Foundation
import Testing
@testable import RingIPC

/// A small deterministic generator, so "random" chunkings are the same on every run.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private func decodeAll(_ chunks: [Data], maxPayloadSize: Int = IPCFraming.defaultMaxPayloadSize) throws -> [IPCMessage] {
    var decoder = IPCDecoder(maxPayloadSize: maxPayloadSize)
    var messages: [IPCMessage] = []
    for chunk in chunks { messages += try decoder.decode(chunk) }
    #expect(decoder.bufferedByteCount == 0)
    return messages
}

private let sampleMessages: [IPCMessage] = [
    IPCMessage(type: .runCommand, payload: "focus left".data),
    IPCMessage(type: .getTree),
    IPCMessage(event: .workspace, payload: #"{"change":"focus"}"#.data),
    IPCMessage(type: 4242, payload: Data([0, 1, 2, 0xFF])),
    IPCMessage(type: .getVersion, payload: Data(repeating: 0x61, count: 13)),
    IPCMessage(type: .getMarks, payload: Data(repeating: 0x62, count: 14)),
    IPCMessage(type: .sync, payload: Data(repeating: 0x63, count: 15)),
]

@Suite struct FramingTests {
    @Test func encodedLayoutIsMagicLengthTypePayload() {
        let frame = IPCFraming.encode(type: 0x0102_0304, payload: "abc".data)
        #expect(Array(frame) == frameHeader(length: 3, type: 0x0102_0304) + Array("abc".utf8))
        #expect(frame.count == IPCFraming.headerSize + 3)
        #expect(IPCFraming.encode(type: 7).count == 14)
    }

    @Test func messageTypeNumbersMatchI3() {
        let expected: [(IPCMessageType, UInt32, String)] = [
            (.runCommand, 0, "command"), (.getWorkspaces, 1, "get_workspaces"), (.subscribe, 2, "subscribe"),
            (.getOutputs, 3, "get_outputs"), (.getTree, 4, "get_tree"), (.getMarks, 5, "get_marks"),
            (.getBarConfig, 6, "get_bar_config"), (.getVersion, 7, "get_version"),
            (.getBindingModes, 8, "get_binding_modes"), (.getConfig, 9, "get_config"),
            (.sendTick, 10, "send_tick"), (.sync, 11, "sync"), (.getBindingState, 12, "get_binding_state"),
        ]
        #expect(IPCMessageType.allCases.count == expected.count)
        for (type, number, name) in expected {
            #expect(type.rawValue == number)
            #expect(type.name == name)
            #expect(IPCMessageType(name: name) == type)
            #expect(IPCMessageType(name: name.uppercased()) == type)
        }
        #expect(IPCMessageType(name: "run_command") == .runCommand)
        #expect(IPCMessageType(name: "get_everything") == nil)
    }

    @Test func eventTypesHaveTheHighBitAndI3Names() {
        let expected: [(IPCEventType, UInt32, String)] = [
            (.workspace, 0, "workspace"), (.output, 1, "output"), (.mode, 2, "mode"), (.window, 3, "window"),
            (.barconfigUpdate, 4, "barconfig_update"), (.binding, 5, "binding"), (.shutdown, 6, "shutdown"),
            (.tick, 7, "tick"),
        ]
        #expect(IPCEventType.allCases.count == expected.count)
        for (event, number, name) in expected {
            #expect(event.rawValue == number)
            #expect(event.wireType == 0x8000_0000 | number)
            #expect(event.name == name)
            #expect(IPCEventType(name: name) == event)
            #expect(IPCEventType(wireType: event.wireType) == event)
            #expect(IPCEventType(wireType: number) == nil)
        }
        // Subscription names are matched exactly, as i3 does.
        #expect(IPCEventType(name: "Workspace") == nil)
        #expect(IPCEventType(wireType: 0x8000_0063) == nil)

        let event = IPCMessage(event: .window, payload: "{}".data)
        #expect(event.isEvent)
        #expect(event.eventType == .window)
        #expect(event.messageType == nil)
        let reply = IPCMessage(type: .getTree)
        #expect(!reply.isEvent)
        #expect(reply.messageType == .getTree)
        #expect(reply.eventType == nil)
    }

    @Test func roundTripsInOneChunk() throws {
        let stream = sampleMessages.reduce(into: Data()) { $0.append($1.encoded()) }
        #expect(try decodeAll([stream]) == sampleMessages)
    }

    @Test func roundTripsByteByByte() throws {
        let stream = sampleMessages.reduce(into: Data()) { $0.append($1.encoded()) }
        let chunks = stream.map { Data([$0]) }
        #expect(try decodeAll(chunks) == sampleMessages)
    }

    @Test func roundTripsAcrossEverySplitPoint() throws {
        let messages = Array(sampleMessages.prefix(3))
        let stream = messages.reduce(into: Data()) { $0.append($1.encoded()) }
        for split in 0 ... stream.count {
            let chunks = [stream.prefix(split), stream.dropFirst(split)].map { Data($0) }
            #expect(try decodeAll(chunks) == messages, "split at \(split)")
        }
    }

    @Test func roundTripsRandomChunkingsOfLargeStreams() throws {
        var generator = SplitMix(state: 42)
        var messages: [IPCMessage] = []
        for index in 0 ..< 200 {
            let size = [0, 1, 7, 14, 100, 4096, 70_000, 300_000][index % 8]
            var payload = Data(repeating: UInt8(truncatingIfNeeded: index), count: size)
            if size > 0 { payload[size / 2] = 0xEE }
            messages.append(IPCMessage(type: UInt32(index % 13), payload: payload))
        }
        let stream = messages.reduce(into: Data()) { $0.append($1.encoded()) }
        for _ in 0 ..< 3 {
            var chunks: [Data] = []
            var offset = 0
            while offset < stream.count {
                let length = min(Int.random(in: 1 ... 9_000, using: &generator), stream.count - offset)
                chunks.append(stream.subdata(in: offset ..< offset + length))
                offset += length
            }
            #expect(try decodeAll(chunks) == messages)
        }
    }

    @Test func waitsForTheRestOfAMessage() throws {
        var decoder = IPCDecoder()
        let frame = IPCMessage(type: .runCommand, payload: "nop".data).encoded()
        decoder.append(frame.prefix(10))
        #expect(try decoder.next() == nil)
        decoder.append(frame.dropFirst(10).prefix(5))
        #expect(try decoder.next() == nil)
        #expect(decoder.bufferedByteCount == 15)
        decoder.append(frame.dropFirst(15))
        #expect(try decoder.next() == IPCMessage(type: .runCommand, payload: "nop".data))
        #expect(try decoder.next() == nil)
    }

    @Test func keepsUnknownTypeNumbers() throws {
        let messages = [IPCMessage(type: 13), IPCMessage(type: 0x7FFF_FFFF), IPCMessage(type: 0x8000_0042)]
        let stream = messages.reduce(into: Data()) { $0.append($1.encoded()) }
        let decoded = try decodeAll([stream])
        #expect(decoded.map(\.type) == [13, 0x7FFF_FFFF, 0x8000_0042])
        #expect(decoded[0].messageType == nil)
        #expect(decoded[2].eventType == nil)
    }

    @Test func rejectsABadMagicAtTheFirstWrongByte() throws {
        var decoder = IPCDecoder()
        decoder.append(Data("x".utf8))
        #expect(throws: IPCFramingError.badMagic) { try decoder.next() }
        // The error sticks: the stream has lost its framing.
        decoder.append(IPCMessage(type: .getTree).encoded())
        #expect(throws: IPCFramingError.badMagic) { try decoder.next() }

        var partial = IPCDecoder()
        partial.append(Data("i3-ip".utf8))
        #expect(try partial.next() == nil)
        partial.append(Data("x".utf8) + Data(count: 8))
        #expect(throws: IPCFramingError.badMagic) { try partial.next() }
    }

    @Test func rejectsABadMagicAfterGoodMessages() throws {
        var decoder = IPCDecoder()
        var stream = IPCMessage(type: .getTree).encoded()
        stream.append(Data("I3-IPC".utf8) + Data(count: 8))
        decoder.append(stream)
        #expect(try decoder.next() == IPCMessage(type: .getTree))
        #expect(throws: IPCFramingError.badMagic) { try decoder.next() }
    }

    @Test func rejectsAnOversizedPayloadAsSoonAsTheHeaderArrives() throws {
        #expect(IPCFraming.defaultMaxPayloadSize == 16 * 1024 * 1024)
        #expect(IPCDecoder().maxPayloadSize == 16 * 1024 * 1024)

        var decoder = IPCDecoder(maxPayloadSize: 100)
        decoder.append(frameHeader(length: 101, type: 0))
        #expect(throws: IPCFramingError.payloadTooLarge(length: 101, limit: 100)) { try decoder.next() }
        #expect(decoder.bufferedByteCount == 0)

        var huge = IPCDecoder()
        huge.append(frameHeader(length: UInt32.max, type: 0))
        #expect(throws: IPCFramingError.payloadTooLarge(length: Int(UInt32.max), limit: 16 * 1024 * 1024)) {
            try huge.next()
        }

        var exact = IPCDecoder(maxPayloadSize: 100)
        let message = IPCMessage(type: .runCommand, payload: Data(count: 100))
        #expect(try exact.decode(message.encoded()) == [message])
    }

    @Test func textReplacesInvalidUTF8() {
        let message = IPCMessage(type: .runCommand, payload: Data([0x61, 0xFF, 0x62]))
        #expect(message.text == "a\u{FFFD}b")
    }
}

@Suite struct JSONTests {
    @Test func prettyPrintsWithFourSpacesAndKeepsTokens() throws {
        let input = #"{"a":[1,2.50],"b":{},"c":[],"d":"x,{y}:\"z\\","e":{"f":null, "g" : true}}"#
        let expected = """
        {
            "a": [
                1,
                2.50
            ],
            "b": {},
            "c": [],
            "d": "x,{y}:\\"z\\\\",
            "e": {
                "f": null,
                "g": true
            }
        }
        """
        #expect(IPCJSON.prettyPrinted(input.data) == expected)
        #expect(IPCJSON.prettyPrinted("[]".data) == "[]")
        #expect(IPCJSON.prettyPrinted("\"s\"".data) == "\"s\"")
        #expect(IPCJSON.prettyPrinted("{\"a\":".data) == nil)
        #expect(IPCJSON.prettyPrinted("nope".data) == nil)
    }

    @Test func quotesStrings() {
        #expect(IPCJSON.quoted("a\"b\\c\nd\u{01}é") == #""a\"b\\c\nd\u0001é""#)
    }

    @Test func readsSubscriptions() {
        #expect(IPCJSON.subscription(#"["workspace","tick"]"#.data) == [.workspace, .tick])
        #expect(IPCJSON.subscription("[]".data) == [])
        #expect(IPCJSON.subscription(#"["workspace","bogus"]"#.data) == nil)
        #expect(IPCJSON.subscription(#"["workspace""#.data) == nil)
        #expect(IPCJSON.subscription(#"{"workspace":1}"#.data) == nil)
        #expect(IPCJSON.subscription("[1]".data) == nil)
        #expect(IPCJSON.subscription(Data()) == nil)
    }
}

@Suite struct SocketPathTests {
    @Test func defaultPathIsUnderTMPDIR() {
        #expect(IPCSocketPath.defaultPath(environment: ["TMPDIR": "/var/folders/xy/T/"], uid: 501)
            == "/var/folders/xy/T/ring-501/ipc.sock")
        #expect(IPCSocketPath.defaultPath(environment: ["TMPDIR": "/tmp"], uid: 7) == "/tmp/ring-7/ipc.sock")
        #expect(IPCSocketPath.defaultPath(environment: ["TMPDIR": "/"], uid: 7) == "/ring-7/ipc.sock")
    }

    @Test func defaultPathWithoutTMPDIRUsesTheUserTemporaryDirectory() {
        let path = IPCSocketPath.defaultPath(environment: [:], uid: getuid())
        #expect(path.hasSuffix("/ring-\(getuid())/ipc.sock"))
        #expect(path.hasPrefix("/"))
        #expect(!path.contains("//"))
        #expect(path.utf8.count <= IPCSocketPath.maxLength)
    }

    @Test func clientsPreferRINGSOCKThenI3SOCK() {
        let base = ["TMPDIR": "/tmp"]
        #expect(IPCSocketPath.resolve(environment: base, uid: 1) == "/tmp/ring-1/ipc.sock")
        #expect(IPCSocketPath.resolve(environment: base.merging(["I3SOCK": "/i3"]) { $1 }, uid: 1) == "/i3")
        #expect(IPCSocketPath.resolve(
            environment: base.merging(["I3SOCK": "/i3", "RINGSOCK": "/d"]) { $1 }, uid: 1) == "/d")
        #expect(IPCSocketPath.resolve(environment: base.merging(["RINGSOCK": ""]) { $1 }, uid: 1)
            == "/tmp/ring-1/ipc.sock")
        #expect(IPCSocketPath.maxLength == 103)
    }
}
