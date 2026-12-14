import Foundation

/// The little JSON the protocol layer itself has to read and write.
enum IPCJSON {
    /// A JSON string literal, quotes included.
    static func quoted(_ string: String) -> String {
        var result = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case "\u{08}": result += "\\b"
            case "\u{0C}": result += "\\f"
            default:
                if scalar.value < 0x20 {
                    result += "\\u00"
                    result += String(scalar.value >> 4, radix: 16)
                    result += String(scalar.value & 0xF, radix: 16)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        result += "\""
        return result
    }

    /// The `success` member of a reply such as `{"success": true}`, or nil when the reply is not an
    /// object with a boolean `success`.
    static func successFlag(_ data: Data) -> Bool? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let reply = object as? [String: Any]
        else { return nil }
        return reply["success"] as? Bool
    }

    /// The event names of a SUBSCRIBE payload, or nil when it is not a JSON array made only of
    /// known event names.
    static func subscription(_ data: Data) -> Set<IPCEventType>? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let names = object as? [Any]
        else { return nil }
        var events = Set<IPCEventType>()
        for item in names {
            guard let name = item as? String, let event = IPCEventType(name: name) else { return nil }
            events.insert(event)
        }
        return events
    }

    /// Re-indents JSON text for reading, four spaces a level as i3-msg does. Only the whitespace
    /// between tokens changes: member order, number spelling and string escapes are kept exactly.
    /// Returns nil when the data is not valid JSON.
    static func prettyPrinted(_ data: Data) -> String? {
        guard (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil else { return nil }

        var output: [UInt8] = []
        output.reserveCapacity(data.count * 2)
        var depth = 0
        var inString = false
        var escaped = false
        // Set by an opening bracket. The line break after it is held back until the next token shows
        // the container is not empty, so empty ones print as `{}` and `[]`.
        var justOpened = false

        func newline() {
            output.append(UInt8(ascii: "\n"))
            output.append(contentsOf: repeatElement(UInt8(ascii: " "), count: depth * 4))
        }

        for byte in data {
            if inString {
                output.append(byte)
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
                continue
            }
            switch byte {
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"):
                continue
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                if !justOpened { newline() }
                justOpened = false
                output.append(byte)
            case UInt8(ascii: ","):
                output.append(byte)
                newline()
            case UInt8(ascii: ":"):
                output.append(byte)
                output.append(UInt8(ascii: " "))
            default:
                if justOpened {
                    newline()
                    justOpened = false
                }
                output.append(byte)
                if byte == UInt8(ascii: "{") || byte == UInt8(ascii: "[") {
                    depth += 1
                    justOpened = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = true
                }
            }
        }
        return String(decoding: output, as: UTF8.self)
    }
}
