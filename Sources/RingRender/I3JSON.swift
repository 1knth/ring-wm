import CoreGraphics
import RingModel
import Foundation

/// i3's IPC replies and events as JSON-ready values (https://i3wm.org/docs/ipc.html), shaped so that programs
/// written for i3 work with ring.
///
/// The dumps read the rects the layout pass wrote, so call `render` before asking for one. Nothing here
/// changes the tree.
///
/// Where ring's tree differs from i3's, the dump follows i3:
///
/// - An output's workspaces sit inside a `content` container, which ring's tree does not have. Its id is
///   the output's id negated (`contentID(for:)`), so it is stable and never one of the tree's own ids.
/// - A window's `class` is its app's name and its `instance` the bundle identifier. Window nodes also carry
///   `app_id` (the bundle identifier, as in sway) and `pid`.
/// - `deco_rect` is relative to the parent's rect and `window_rect` to the node's own, as in i3. A window
///   whose title bar is part of its own rect (a `normal` border in a split container) also has i3's
///   `actual_deco_rect`, relative to its own rect.
/// - `current_border_width` of a window is the width it is drawn with, the configured default when the
///   container has none of its own, as i3 stores it; other containers report -1 when they have none.
/// - `urgent` of a split container, a floating wrapper or a workspace says whether anything inside it is
///   urgent, as i3 keeps it.
public enum I3JSON {
    public enum SerializationError: Error, Equatable {
        /// The value holds something JSON cannot express, such as a number that is not finite.
        case notJSON
    }

    /// An event to send to subscribers.
    public struct Event {
        /// The name clients subscribe with: `workspace`, `window` or `output`.
        public let name: String
        /// i3's message type for the event, with the event bit (the highest) set.
        public let type: UInt32
        public let payload: [String: Any]

        public init(name: String, type: UInt32, payload: [String: Any]) {
            self.name = name
            self.type = type
            self.payload = payload
        }
    }

    /// The bit that marks a message type as an event.
    public static let eventMask: UInt32 = 1 << 31

    // MARK: Replies

    /// `GET_TREE`: the whole tree from the root down.
    public static func tree(_ tree: Tree) -> [String: Any] {
        node(tree.root, in: tree)
    }

    /// One container and everything below it, as `GET_TREE` describes it. This is also what events carry.
    /// The container may have left the tree, such as a window that has just closed.
    public static func node(_ con: Con, in tree: Tree) -> [String: Any] {
        var node = commonFields(of: con, in: tree)

        if con.kind == .output {
            // The workspaces are in the synthetic content container.
            node["nodes"] = [content(of: con, in: tree)]
            node["focus"] = [contentID(for: con)]
        } else {
            node["nodes"] = con.nodes.map { self.node($0, in: tree) }
            node["focus"] = con.focusOrder.map(\.id)
        }
        node["floating_nodes"] = con.floatingNodes.map { self.node($0, in: tree) }

        if con.kind != .root, con.kind != .output {
            node["output"] = orNull(con.outputCon?.name)
        }
        if con.kind == .workspace {
            node["num"] = con.num
            // i3's `workspace->gaps`: what the workspace has on top of the global gaps.
            let gaps = ownGaps(of: con, settings: tree.settings)
            node["gaps"] = [
                "inner": gaps.inner,
                "top": gaps.top,
                "right": gaps.right,
                "bottom": gaps.bottom,
                "left": gaps.left,
            ]
        }
        if let format = con.titleFormat {
            node["title_format"] = format
        }
        if drawsOwnTitleBar(con) {
            // i3 reports the title bar as if it sat in the parent, where it was before i3 4.21 drew it into
            // the window's frame, and where it really is relative to the window's own rect.
            let parentOrigin = con.parent?.rect.origin ?? con.rect.origin
            node["deco_rect"] = rect(CGRect(x: con.rect.minX - parentOrigin.x, y: con.rect.minY - parentOrigin.y,
                                            width: con.decoRect.width, height: con.decoRect.height))
            node["actual_deco_rect"] = rect(CGRect(x: con.decoRect.minX - con.rect.minX,
                                                   y: con.decoRect.minY - con.rect.minY,
                                                   width: con.decoRect.width, height: con.decoRect.height))
        }
        if let window = con.window {
            node["window_properties"] = [
                "class": window.appName,
                "instance": window.bundleID,
                "title": window.title,
                "window_role": window.role,
                "machine": "",
                "transient_for": NSNull(),
            ] as [String: Any]
            node["app_id"] = window.bundleID
            node["pid"] = Int(window.pid)
        }
        return node
    }

    /// `GET_WORKSPACES`: every workspace on a real output, in output order and then in the output's order.
    public static func workspaces(_ tree: Tree) -> [[String: Any]] {
        let focused = tree.focusedWorkspace
        return tree.workspaces.map { workspace -> [String: Any] in
            [
                "id": workspace.id,
                "num": workspace.num,
                "name": workspace.name,
                "visible": tree.isVisible(workspace: workspace),
                "focused": workspace === focused,
                "urgent": isUrgent(workspace),
                "rect": rect(workspace.rect),
                "output": orNull(workspace.parent?.name),
            ]
        }
    }

    /// `GET_OUTPUTS`: the real outputs. All of them are active; ring does not keep disconnected ones.
    public static func outputs(_ tree: Tree) -> [[String: Any]] {
        tree.outputs.map { output -> [String: Any] in
            [
                "name": output.name,
                "active": true,
                "primary": output.output?.isPrimary ?? false,
                "current_workspace": orNull(tree.visibleWorkspace(of: output)?.name),
                "rect": rect(output.output?.frame ?? output.rect),
            ]
        }
    }

    /// `GET_MARKS`: every mark in the tree, the scratchpad included.
    public static func marks(_ tree: Tree) -> [String] {
        tree.allCons.flatMap(\.marks)
    }

    // MARK: Events

    /// The event i3 would send for something the tree operations did.
    public static func event(_ event: TreeEvent, in tree: Tree) -> Event {
        switch event {
        case let .workspace(change, current, old):
            return Event(name: "workspace", type: eventMask | 0, payload: [
                "change": change.rawValue,
                "current": orNull(current.map { node($0, in: tree) }),
                "old": orNull(old.map { node($0, in: tree) }),
            ])
        case .output:
            return Event(name: "output", type: eventMask | 1, payload: ["change": "unspecified"])
        case let .window(change, container):
            return Event(name: "window", type: eventMask | 3, payload: [
                "change": change.rawValue,
                "container": node(container, in: tree),
            ])
        }
    }

    // MARK: Serialization

    /// The bytes to send for a reply or an event payload. Keys are sorted, so equal values give equal bytes.
    ///
    /// Written out directly: a bar asks for the whole tree after every window and binding event, and
    /// `JSONSerialization` takes several times as long over it. A value this writer does not know is left to
    /// `JSONSerialization`.
    public static func data(_ value: Any) throws -> Data {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(8192)
        if write(value, into: &bytes) { return Data(bytes) }
        guard JSONSerialization.isValidJSONObject(value) else { throw SerializationError.notJSON }
        return try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Appends `value` as JSON. False when it holds something that is not a string, number, boolean, null,
    /// array or dictionary with string keys, or a number JSON cannot say.
    private static func write(_ value: Any, into bytes: inout [UInt8]) -> Bool {
        switch value {
        case let string as String:
            write(string, into: &bytes)
        case let dictionary as [String: Any]:
            bytes.append(UInt8(ascii: "{"))
            var first = true
            // By UTF-8 bytes: any order would do, as long as it is always the same one.
            for key in dictionary.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
                if !first { bytes.append(UInt8(ascii: ",")) }
                first = false
                write(key, into: &bytes)
                bytes.append(UInt8(ascii: ":"))
                guard let member = dictionary[key], write(member, into: &bytes) else { return false }
            }
            bytes.append(UInt8(ascii: "}"))
        case let array as [Any]:
            bytes.append(UInt8(ascii: "["))
            for (index, element) in array.enumerated() {
                if index > 0 { bytes.append(UInt8(ascii: ",")) }
                guard write(element, into: &bytes) else { return false }
            }
            bytes.append(UInt8(ascii: "]"))
        case is NSNull:
            bytes.append(contentsOf: "null".utf8)
        default:
            // By the value's own type, not by what it can be cast to: an `NSNumber` casts to `Bool` and `Int`
            // alike, and is left to `JSONSerialization`.
            let type = type(of: value)
            if type == Bool.self, let flag = value as? Bool {
                bytes.append(contentsOf: (flag ? "true" : "false").utf8)
            } else if type == Int.self, let number = value as? Int {
                bytes.append(contentsOf: String(number).utf8)
            } else if type == UInt32.self, let number = value as? UInt32 {
                bytes.append(contentsOf: String(number).utf8)
            } else if type == Int32.self, let number = value as? Int32 {
                bytes.append(contentsOf: String(number).utf8)
            } else if type == UInt64.self, let number = value as? UInt64 {
                bytes.append(contentsOf: String(number).utf8)
            } else if type == Int64.self, let number = value as? Int64 {
                bytes.append(contentsOf: String(number).utf8)
            } else if type == Double.self, let number = value as? Double {
                return write(number, into: &bytes)
            } else if type == CGFloat.self, let number = value as? CGFloat {
                return write(Double(number), into: &bytes)
            } else {
                return false
            }
        }
        return true
    }

    private static func write(_ number: Double, into bytes: inout [UInt8]) -> Bool {
        guard number.isFinite else { return false }
        if number == number.rounded(), abs(number) < 1e15 {
            // A whole number is written without a fraction, as `JSONSerialization` writes it.
            bytes.append(contentsOf: String(Int64(number)).utf8)
        } else {
            bytes.append(contentsOf: "\(number)".utf8)
        }
        return true
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    private static func write(_ string: String, into bytes: inout [UInt8]) {
        bytes.append(UInt8(ascii: "\""))
        for byte in string.utf8 {
            switch byte {
            case UInt8(ascii: "\""): bytes.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\"")])
            case UInt8(ascii: "\\"): bytes.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\\")])
            case 0x0A: bytes.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "n")])
            case 0x0D: bytes.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "r")])
            case 0x09: bytes.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "t")])
            case 0x08: bytes.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "b")])
            case 0x0C: bytes.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "f")])
            case 0..<0x20:
                bytes.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "u"), UInt8(ascii: "0"), UInt8(ascii: "0"),
                                          hexDigits[Int(byte >> 4)], hexDigits[Int(byte & 0xF)]])
            default:
                bytes.append(byte)
            }
        }
        bytes.append(UInt8(ascii: "\""))
    }

    /// The id of the synthetic `content` container the dump puts between an output and its workspaces.
    public static func contentID(for output: Con) -> ConID {
        -output.id
    }

    // MARK: Nodes

    /// The fields every node has, apart from its children.
    private static func commonFields(of con: Con, in tree: Tree) -> [String: Any] {
        [
            "id": con.id,
            "type": typeName(con.kind),
            "orientation": orientation(of: con),
            "scratchpad_state": con.scratchpadState.rawValue,
            "percent": percent(con.percent),
            "urgent": isUrgent(con),
            "marks": con.marks,
            "focused": con === tree.focused,
            "layout": layoutName(of: con),
            "workspace_layout": con.workspaceLayout.rawValue,
            "last_split_layout": lastSplitLayout(of: con),
            "border": con.borderStyle.rawValue,
            "current_border_width": con.window != nil
                ? resolvedBorderWidth(of: con, settings: tree.settings) : con.borderWidth,
            "rect": rect(con.rect),
            "deco_rect": rect(relativeDecoRect(of: con)),
            "window_rect": rect(relativeWindowRect(of: con)),
            "geometry": rect(con.geometry),
            "name": name(of: con),
            "window_icon_padding": -1,
            "window": orNull(con.window.map { Int($0.id) }),
            "window_type": orNull(con.window?.type.rawValue),
            "fullscreen_mode": fullscreenMode(of: con, in: tree),
            "sticky": con.sticky,
            "floating": floatingName(con.floating),
            "swallows": [Any](),
        ]
    }

    /// i3's `content` container: the one child of an output, holding its workspaces.
    private static func content(of output: Con, in tree: Tree) -> [String: Any] {
        let area = output.output.map { usableFrame(of: output, info: $0, settings: tree.settings).cgRect } ?? .zero
        let zero = rect(.zero)
        return [
            "id": contentID(for: output),
            "type": "con",
            "orientation": output.nodes.isEmpty ? "none" : "horizontal",
            "scratchpad_state": "none",
            "percent": NSNull(),
            "urgent": false,
            "marks": [String](),
            "focused": false,
            "output": output.name,
            "layout": "splith",
            "workspace_layout": "default",
            "last_split_layout": "splith",
            "border": "normal",
            "current_border_width": -1,
            "rect": rect(area),
            "deco_rect": zero,
            "window_rect": zero,
            "geometry": zero,
            "name": "content",
            "window_icon_padding": -1,
            "window": NSNull(),
            "window_type": NSNull(),
            "nodes": output.nodes.map { node($0, in: tree) },
            "floating_nodes": [Any](),
            "focus": output.focusOrder.map(\.id),
            "fullscreen_mode": 0,
            "sticky": false,
            "floating": "auto_off",
            "swallows": [Any](),
        ]
    }

    // MARK: Fields

    private static func typeName(_ kind: Con.Kind) -> String {
        switch kind {
        case .root: "root"
        case .output: "output"
        case .workspace: "workspace"
        case .con: "con"
        case .floatingCon: "floating_con"
        }
    }

    /// i3's root is a horizontal split of outputs; only outputs have the `output` layout.
    private static func layoutName(of con: Con) -> String {
        con.kind == .root ? Layout.splith.rawValue : con.layout.rawValue
    }

    /// i3's `con_is_split` and `con_orientation`: `none` unless the container arranges tiling children.
    private static func orientation(of con: Con) -> String {
        guard !con.nodes.isEmpty, con.kind != .output else { return "none" }
        switch con.kind == .root ? .splith : con.layout {
        case .splith, .tabbed: return "horizontal"
        case .splitv, .stacked: return "vertical"
        case .output: return "none"
        }
    }

    /// A split container's own layout, as i3 reports it; for a tabbed or stacked one, the split layout it
    /// goes back to.
    private static func lastSplitLayout(of con: Con) -> String {
        (con.layout.isSplit ? con.layout : con.lastSplitLayout) == .splitv ? "splitv" : "splith"
    }

    /// i3 reports a container without a share as null.
    private static func percent(_ value: Double) -> Any {
        guard value != 0, value.isFinite else { return NSNull() }
        return value
    }

    /// A window's title, else the container's name, else null: split containers have no name.
    private static func name(of con: Con) -> Any {
        if let window = con.window { return window.title }
        return con.name.isEmpty ? NSNull() : con.name
    }

    /// i3's numbers: 0 none, 1 fullscreen on its output, 2 global. i3 marks the workspace each output shows
    /// with 1 and every other workspace with 0; its scratchpad workspace is always 1.
    private static func fullscreenMode(of con: Con, in tree: Tree) -> Int {
        if con.kind == .workspace {
            return tree.isVisible(workspace: con) || con.isInternal ? 1 : 0
        }
        switch con.fullscreenMode {
        case .none: return 0
        case .output: return 1
        case .global: return 2
        }
    }

    private static func floatingName(_ state: FloatingState) -> String {
        switch state {
        case .autoOff: "auto_off"
        case .autoOn: "auto_on"
        case .userOff: "user_off"
        case .userOn: "user_on"
        }
    }

    private static func relativeDecoRect(of con: Con) -> CGRect {
        guard !con.decoRect.isEmpty else { return .zero }
        // A container that has left the tree has nothing to be relative to: keep the size.
        guard let parent = con.parent else { return CGRect(origin: .zero, size: con.decoRect.size) }
        return con.decoRect.offsetBy(dx: -parent.rect.minX, dy: -parent.rect.minY)
    }

    private static func relativeWindowRect(of con: Con) -> CGRect {
        guard con.window != nil, !con.windowRect.isEmpty else { return .zero }
        return con.windowRect.offsetBy(dx: -con.rect.minX, dy: -con.rect.minY)
    }

    private static func rect(_ rect: CGRect) -> [String: Any] {
        let whole = IntRect(rect)
        return ["x": whole.x, "y": whole.y, "width": whole.width, "height": whole.height]
    }

    private static func orNull(_ value: Any?) -> Any {
        value ?? NSNull()
    }
}
