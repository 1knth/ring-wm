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
    private struct ByteWriter {
        var ptr: UnsafeMutablePointer<UInt8>
        var count: Int = 0
        var capacity: Int

        init(capacity: Int) {
            let cap = max(capacity, 256)
            self.capacity = cap
            self.ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
        }

        @inline(__always)
        mutating func ensure(_ needed: Int) {
            if count &+ needed <= capacity { return }
            grow(to: count &+ needed)
        }

        @inline(never)
        private mutating func grow(to minCapacity: Int) {
            var newCap = capacity &* 2
            while newCap < minCapacity { newCap &*= 2 }
            let newPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: newCap)
            if count > 0 { newPtr.initialize(from: ptr, count: count) }
            ptr.deallocate()
            ptr = newPtr
            capacity = newCap
        }

        @inline(__always)
        mutating func append(_ byte: UInt8) {
            ensure(1)
            ptr[count] = byte
            count &+= 1
        }

        @inline(__always)
        mutating func appendBytes(_ src: UnsafePointer<UInt8>, count n: Int) {
            guard n > 0 else { return }
            ensure(n)
            ptr.advanced(by: count).initialize(from: src, count: n)
            count &+= n
        }

        @inline(__always)
        mutating func appendStatic(_ s: StaticString) {
            let n = s.utf8CodeUnitCount
            ensure(n)
            ptr.advanced(by: count).initialize(from: s.utf8Start, count: n)
            count &+= n
        }

        @inline(__always)
        mutating func appendBool(_ value: Bool) {
            appendStatic(value ? "true" : "false")
        }

        @inline(__always)
        mutating func appendInt(_ value: Int) {
            appendInt64(Int64(value))
        }

        @inline(__always)
        mutating func appendInt64(_ value: Int64) {
            if value == 0 {
                append(0x30)
                return
            }
            let magnitude: UInt64
            if value < 0 {
                append(0x2D)
                magnitude = UInt64(bitPattern: 0 &- value)
            } else {
                magnitude = UInt64(bitPattern: value)
            }
            appendUInt64(magnitude)
        }

        @inline(__always)
        mutating func appendUInt64(_ value: UInt64) {
            if value < 10 {
                append(UInt8(value) &+ 0x30)
                return
            }
            ensure(20)
            var n = value
            var start = count
            let dest = ptr
            while n > 0 {
                let q = n / 10
                dest[count] = UInt8(n &- q &* 10) &+ 0x30
                count &+= 1
                n = q
            }
            var end = count &- 1
            while start < end {
                let tmp = dest[start]
                dest[start] = dest[end]
                dest[end] = tmp
                start &+= 1
                end &-= 1
            }
        }

        mutating func appendDouble(_ number: Double) -> Bool {
            guard number.isFinite else { return false }
            if number == number.rounded(), abs(number) < 1e15 {
                appendInt64(Int64(number))
                return true
            }
            appendRawString("\(number)")
            return true
        }

        @inline(__always)
        mutating func appendRawString(_ string: String) {
            var s = string
            s.withUTF8 { buf in
                if let base = buf.baseAddress {
                    appendBytes(base, count: buf.count)
                }
            }
        }

        mutating func appendJSONString(_ string: String) {
            append(0x22)
            var s = string
            s.withUTF8 { buf in
                guard let base = buf.baseAddress else { return }
                let n = buf.count
                var start = 0
                var i = 0
                while i < n {
                    let byte = base[i]
                    if byte < 0x20 || byte == 0x22 || byte == 0x5C {
                        if i > start {
                            appendBytes(base.advanced(by: start), count: i &- start)
                        }
                        appendEscaped(byte)
                        start = i &+ 1
                    }
                    i &+= 1
                }
                if start < n {
                    appendBytes(base.advanced(by: start), count: n &- start)
                }
            }
            append(0x22)
        }

        private mutating func appendEscaped(_ byte: UInt8) {
            switch byte {
            case 0x22: appendStatic("\\\"")
            case 0x5C: appendStatic("\\\\")
            case 0x0A: appendStatic("\\n")
            case 0x0D: appendStatic("\\r")
            case 0x09: appendStatic("\\t")
            case 0x08: appendStatic("\\b")
            case 0x0C: appendStatic("\\f")
            default:
                appendStatic("\\u00")
                append(hexDigits[Int(byte >> 4)])
                append(hexDigits[Int(byte & 0xF)])
            }
        }

        mutating func finish() -> Data {
            let result = Data(bytesNoCopy: ptr, count: count, deallocator: .custom { raw, _ in
                raw.deallocate()
            })
            return result
        }
    }

    public static func treeData(_ tree: Tree) -> Data {
        var writer = ByteWriter(capacity: 16384)
        let anyUrgent = hasAnyUrgent(tree.root)
        writeNode(tree.root, in: tree, outputName: nil, anyUrgent: anyUrgent, into: &writer)
        return writer.finish()
    }

    public static func workspacesData(_ tree: Tree) -> Data {
        let focused = tree.focusedWorkspace
        let anyUrgent = hasAnyUrgent(tree.root)
        var writer = ByteWriter(capacity: 1024)
        writer.append(0x5B)
        var first = true
        for output in tree.root.nodes where output.kind == .output && !output.isInternal {
            let visible = tree.visibleWorkspace(of: output)
            for workspace in output.nodes where workspace.kind == .workspace {
                if !first { writer.append(0x2C) }
                first = false
                writer.appendStatic("{\"focused\":")
                writer.appendBool(workspace === focused)
                writer.appendStatic(",\"id\":")
                writer.appendInt(workspace.id)
                writer.appendStatic(",\"name\":")
                writer.appendJSONString(workspace.name)
                writer.appendStatic(",\"num\":")
                writer.appendInt(workspace.num)
                writer.appendStatic(",\"output\":")
                writer.appendJSONString(output.name)
                writer.appendStatic(",\"rect\":")
                writeRect(workspace.rect, into: &writer)
                writer.appendStatic(",\"urgent\":")
                writer.appendBool(anyUrgent && isUrgent(workspace))
                writer.appendStatic(",\"visible\":")
                writer.appendBool(workspace === visible)
                writer.append(0x7D)
            }
        }
        writer.append(0x5D)
        return writer.finish()
    }

    public static func outputsData(_ tree: Tree) -> Data {
        var writer = ByteWriter(capacity: 512)
        writer.append(0x5B)
        var first = true
        for output in tree.root.nodes where output.kind == .output && !output.isInternal {
            if !first { writer.append(0x2C) }
            first = false
            writer.appendStatic("{\"active\":true,\"current_workspace\":")
            if let name = tree.visibleWorkspace(of: output)?.name {
                writer.appendJSONString(name)
            } else {
                writer.appendStatic("null")
            }
            writer.appendStatic(",\"name\":")
            writer.appendJSONString(output.name)
            writer.appendStatic(",\"primary\":")
            writer.appendBool(output.output?.isPrimary ?? false)
            writer.appendStatic(",\"rect\":")
            writeRect(output.output?.frame ?? output.rect, into: &writer)
            writer.append(0x7D)
        }
        writer.append(0x5D)
        return writer.finish()
    }

    public static func marksData(_ tree: Tree) -> Data {
        var writer = ByteWriter(capacity: 256)
        writer.append(0x5B)
        var first = true
        func walk(_ con: Con) {
            for mark in con.marks {
                if !first { writer.append(0x2C) }
                first = false
                writer.appendJSONString(mark)
            }
            for child in con.nodes { walk(child) }
            for child in con.floatingNodes { walk(child) }
        }
        walk(tree.root)
        writer.append(0x5D)
        return writer.finish()
    }

    private static let outputEventBytes = Data("{\"change\":\"unspecified\"}".utf8)

    public static func eventData(_ event: TreeEvent, in tree: Tree) -> Data {
        switch event {
        case .output:
            return outputEventBytes
        case let .workspace(change, current, old):
            var writer = ByteWriter(capacity: 2048)
            writer.appendStatic("{\"change\":")
            writer.appendJSONString(change.rawValue)
            writer.appendStatic(",\"current\":")
            if let current {
                writeNode(current, in: tree, outputName: current.outputCon?.name,
                          anyUrgent: hasAnyUrgent(current), into: &writer)
            } else {
                writer.appendStatic("null")
            }
            writer.appendStatic(",\"old\":")
            if let old {
                writeNode(old, in: tree, outputName: old.outputCon?.name,
                          anyUrgent: hasAnyUrgent(old), into: &writer)
            } else {
                writer.appendStatic("null")
            }
            writer.append(0x7D)
            return writer.finish()
        case let .window(change, container):
            var writer = ByteWriter(capacity: 1024)
            writer.appendStatic("{\"change\":")
            writer.appendJSONString(change.rawValue)
            writer.appendStatic(",\"container\":")
            writeNode(container, in: tree, outputName: container.outputCon?.name,
                      anyUrgent: hasAnyUrgent(container), into: &writer)
            writer.append(0x7D)
            return writer.finish()
        }
    }

    private static func hasAnyUrgent(_ con: Con) -> Bool {
        if con.urgent { return true }
        for child in con.nodes where hasAnyUrgent(child) { return true }
        for child in con.floatingNodes where hasAnyUrgent(child) { return true }
        return false
    }

    @inline(__always)
    private static func appendASCII(_ s: StaticString, into bytes: inout [UInt8]) {
        s.withUTF8Buffer { bytes.append(contentsOf: $0) }
    }

    @inline(__always)
    private static func appendBool(_ value: Bool, into bytes: inout [UInt8]) {
        appendASCII(value ? "true" : "false", into: &bytes)
    }

    private static func appendInt64(_ value: Int64, into bytes: inout [UInt8]) {
        if value == 0 {
            bytes.append(0x30)
            return
        }
        var magnitude: UInt64
        if value < 0 {
            bytes.append(0x2D)
            magnitude = UInt64(bitPattern: 0 &- value)
        } else {
            magnitude = UInt64(bitPattern: value)
        }
        appendUInt64(magnitude, into: &bytes)
    }

    private static func appendUInt64(_ value: UInt64, into bytes: inout [UInt8]) {
        if value < 10 {
            bytes.append(UInt8(value) &+ 0x30)
            return
        }
        var n = value
        var buf: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                  UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
            (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &buf) { raw in
            var idx = 20
            while n > 0 {
                idx &-= 1
                raw[idx] = UInt8(n % 10) &+ 0x30
                n /= 10
            }
            bytes.append(contentsOf: raw[idx..<20])
        }
    }

    @inline(__always)
    private static func writeRect(_ rect: CGRect, into writer: inout ByteWriter) {
        if rect.origin.x == 0 && rect.origin.y == 0 && rect.size.width == 0 && rect.size.height == 0 {
            writer.appendStatic("{\"height\":0,\"width\":0,\"x\":0,\"y\":0}")
            return
        }
        let whole = IntRect(rect)
        writer.appendStatic("{\"height\":")
        writer.appendInt(whole.height)
        writer.appendStatic(",\"width\":")
        writer.appendInt(whole.width)
        writer.appendStatic(",\"x\":")
        writer.appendInt(whole.x)
        writer.appendStatic(",\"y\":")
        writer.appendInt(whole.y)
        writer.append(0x7D)
    }

    @inline(__always)
    private static func borderLiteral(_ style: BorderStyle) -> StaticString {
        switch style {
        case .normal: "\"normal\""
        case .pixel: "\"pixel\""
        case .none: "\"none\""
        }
    }

    @inline(__always)
    private static func floatingLiteral(_ state: FloatingState) -> StaticString {
        switch state {
        case .autoOff: "\"auto_off\""
        case .autoOn: "\"auto_on\""
        case .userOff: "\"user_off\""
        case .userOn: "\"user_on\""
        }
    }

    @inline(__always)
    private static func layoutLiteral(_ layout: Layout) -> StaticString {
        switch layout {
        case .splith: "\"splith\""
        case .splitv: "\"splitv\""
        case .stacked: "\"stacked\""
        case .tabbed: "\"tabbed\""
        case .output: "\"output\""
        }
    }

    @inline(__always)
    private static func orientationLiteral(of con: Con) -> StaticString {
        guard !con.nodes.isEmpty, con.kind != .output else { return "\"none\"" }
        switch con.kind == .root ? .splith : con.layout {
        case .splith, .tabbed: return "\"horizontal\""
        case .splitv, .stacked: return "\"vertical\""
        case .output: return "\"none\""
        }
    }

    @inline(__always)
    private static func scratchpadLiteral(_ state: ScratchpadState) -> StaticString {
        switch state {
        case .none: "\"none\""
        case .fresh: "\"fresh\""
        case .changed: "\"changed\""
        }
    }

    @inline(__always)
    private static func kindLiteral(_ kind: Con.Kind) -> StaticString {
        switch kind {
        case .root: "\"root\""
        case .output: "\"output\""
        case .workspace: "\"workspace\""
        case .con: "\"con\""
        case .floatingCon: "\"floating_con\""
        }
    }

    @inline(__always)
    private static func workspaceLayoutLiteral(_ layout: WorkspaceLayout) -> StaticString {
        switch layout {
        case .default: "\"default\""
        case .stacked: "\"stacking\""
        case .tabbed: "\"tabbed\""
        }
    }

    @inline(__always)
    private static func windowTypeLiteral(_ type: WindowType) -> StaticString {
        switch type {
        case .normal: "\"normal\""
        case .dialog: "\"dialog\""
        case .utility: "\"utility\""
        case .toolbar: "\"toolbar\""
        case .splash: "\"splash\""
        case .menu: "\"menu\""
        case .dropdownMenu: "\"dropdown_menu\""
        case .popupMenu: "\"popup_menu\""
        case .tooltip: "\"tooltip\""
        case .notification: "\"notification\""
        case .unknown: "\"unknown\""
        }
    }

    private static func writeContentNode(of output: Con, in tree: Tree, anyUrgent: Bool, into writer: inout ByteWriter) {
        let area = output.output.map { usableFrame(of: output, info: $0, settings: tree.settings).cgRect } ?? .zero
        writer.appendStatic(
            "{\"border\":\"normal\",\"current_border_width\":-1,\"deco_rect\":{\"height\":0,\"width\":0,\"x\":0,\"y\":0},\"floating\":\"auto_off\",\"floating_nodes\":[],\"focus\":[")
        for (idx, child) in output.focusOrder.enumerated() {
            if idx > 0 { writer.append(0x2C) }
            writer.appendInt(child.id)
        }
        writer.appendStatic("],\"focused\":false,\"fullscreen_mode\":0,\"geometry\":{\"height\":0,\"width\":0,\"x\":0,\"y\":0},\"id\":")
        writer.appendInt(contentID(for: output))
        writer.appendStatic(",\"last_split_layout\":\"splith\",\"layout\":\"splith\",\"marks\":[],\"name\":\"content\",\"nodes\":[")
        for (idx, child) in output.nodes.enumerated() {
            if idx > 0 { writer.append(0x2C) }
            writeNode(child, in: tree, outputName: output.name, anyUrgent: anyUrgent, into: &writer)
        }
        writer.appendStatic("],\"orientation\":")
        writer.appendStatic(output.nodes.isEmpty ? "\"none\"" : "\"horizontal\"")
        writer.appendStatic(",\"output\":")
        writer.appendJSONString(output.name)
        writer.appendStatic(",\"percent\":null,\"rect\":")
        writeRect(area, into: &writer)
        writer.appendStatic(
            ",\"scratchpad_state\":\"none\",\"sticky\":false,\"swallows\":[],\"type\":\"con\",\"urgent\":false,\"window\":null,\"window_icon_padding\":-1,\"window_rect\":{\"height\":0,\"width\":0,\"x\":0,\"y\":0},\"window_type\":null,\"workspace_layout\":\"default\"}")
    }

    private static func writeNode(_ con: Con, in tree: Tree, outputName: String?, anyUrgent: Bool,
                                  into writer: inout ByteWriter) {
        let window = con.window
        let ownTitleBar = window != nil && con.borderStyle == .normal && drawsOwnTitleBar(con)
        writer.append(0x7B)
        var needComma = false
        if ownTitleBar {
            writer.appendStatic("\"actual_deco_rect\":")
            writeRect(CGRect(x: con.decoRect.minX - con.rect.minX,
                             y: con.decoRect.minY - con.rect.minY,
                             width: con.decoRect.width, height: con.decoRect.height), into: &writer)
            needComma = true
        }
        if let window {
            if needComma { writer.append(0x2C) }
            writer.appendStatic("\"app_id\":")
            writer.appendJSONString(window.bundleID)
            needComma = true
        }
        if needComma { writer.append(0x2C) }
        writer.appendStatic("\"border\":")
        writer.appendStatic(borderLiteral(con.borderStyle))
        writer.appendStatic(",\"current_border_width\":")
        let borderWidth = window != nil ? resolvedBorderWidth(of: con, settings: tree.settings) : con.borderWidth
        writer.appendInt(borderWidth)
        writer.appendStatic(",\"deco_rect\":")
        if ownTitleBar {
            let parentOrigin = con.parent?.rect.origin ?? con.rect.origin
            writeRect(CGRect(x: con.rect.minX - parentOrigin.x, y: con.rect.minY - parentOrigin.y,
                             width: con.decoRect.width, height: con.decoRect.height), into: &writer)
        } else {
            writeRect(relativeDecoRect(of: con), into: &writer)
        }
        writer.appendStatic(",\"floating\":")
        writer.appendStatic(floatingLiteral(con.floating))
        writer.appendStatic(",\"floating_nodes\":[")
        let childOutput = con.kind == .output ? con.name : outputName
        for (idx, child) in con.floatingNodes.enumerated() {
            if idx > 0 { writer.append(0x2C) }
            writeNode(child, in: tree, outputName: childOutput, anyUrgent: anyUrgent, into: &writer)
        }
        writer.appendStatic("],\"focus\":[")
        if con.kind == .output {
            writer.appendInt(contentID(for: con))
        } else {
            for (idx, child) in con.focusOrder.enumerated() {
                if idx > 0 { writer.append(0x2C) }
                writer.appendInt(child.id)
            }
        }
        writer.appendStatic("],\"focused\":")
        writer.appendBool(con === tree.focused)
        writer.appendStatic(",\"fullscreen_mode\":")
        writer.appendInt(fullscreenMode(of: con, in: tree))
        if con.kind == .workspace {
            let gaps = ownGaps(of: con, settings: tree.settings)
            writer.appendStatic(",\"gaps\":{\"bottom\":")
            writer.appendInt(gaps.bottom)
            writer.appendStatic(",\"inner\":")
            writer.appendInt(gaps.inner)
            writer.appendStatic(",\"left\":")
            writer.appendInt(gaps.left)
            writer.appendStatic(",\"right\":")
            writer.appendInt(gaps.right)
            writer.appendStatic(",\"top\":")
            writer.appendInt(gaps.top)
            writer.append(0x7D)
        }
        writer.appendStatic(",\"geometry\":")
        writeRect(con.geometry, into: &writer)
        writer.appendStatic(",\"id\":")
        writer.appendInt(con.id)
        writer.appendStatic(",\"last_split_layout\":")
        writer.appendStatic((con.layout.isSplit ? con.layout : con.lastSplitLayout) == .splitv ? "\"splitv\"" : "\"splith\"")
        writer.appendStatic(",\"layout\":")
        writer.appendStatic(con.kind == .root ? "\"splith\"" : layoutLiteral(con.layout))
        writer.appendStatic(",\"marks\":[")
        for (idx, mark) in con.marks.enumerated() {
            if idx > 0 { writer.append(0x2C) }
            writer.appendJSONString(mark)
        }
        writer.appendStatic("],\"name\":")
        if let window {
            writer.appendJSONString(window.title)
        } else if con.name.isEmpty {
            writer.appendStatic("null")
        } else {
            writer.appendJSONString(con.name)
        }
        writer.appendStatic(",\"nodes\":[")
        if con.kind == .output {
            writeContentNode(of: con, in: tree, anyUrgent: anyUrgent, into: &writer)
        } else {
            for (idx, child) in con.nodes.enumerated() {
                if idx > 0 { writer.append(0x2C) }
                writeNode(child, in: tree, outputName: childOutput, anyUrgent: anyUrgent, into: &writer)
            }
        }
        writer.append(0x5D)
        if con.kind == .workspace {
            writer.appendStatic(",\"num\":")
            writer.appendInt(con.num)
        }
        writer.appendStatic(",\"orientation\":")
        writer.appendStatic(orientationLiteral(of: con))
        if con.kind != .root, con.kind != .output {
            writer.appendStatic(",\"output\":")
            if let outputName {
                writer.appendJSONString(outputName)
            } else {
                writer.appendStatic("null")
            }
        }
        writer.appendStatic(",\"percent\":")
        if con.percent != 0, con.percent.isFinite {
            _ = writer.appendDouble(con.percent)
        } else {
            writer.appendStatic("null")
        }
        if let window {
            writer.appendStatic(",\"pid\":")
            writer.appendInt(Int(window.pid))
        }
        writer.appendStatic(",\"rect\":")
        writeRect(con.rect, into: &writer)
        writer.appendStatic(",\"scratchpad_state\":")
        writer.appendStatic(scratchpadLiteral(con.scratchpadState))
        writer.appendStatic(",\"sticky\":")
        writer.appendBool(con.sticky)
        writer.appendStatic(",\"swallows\":[]")
        if let format = con.titleFormat {
            writer.appendStatic(",\"title_format\":")
            writer.appendJSONString(format)
        }
        writer.appendStatic(",\"type\":")
        writer.appendStatic(kindLiteral(con.kind))
        writer.appendStatic(",\"urgent\":")
        writer.appendBool(anyUrgent && isUrgent(con))
        writer.appendStatic(",\"window\":")
        if let window {
            writer.appendUInt64(UInt64(window.id))
        } else {
            writer.appendStatic("null")
        }
        writer.appendStatic(",\"window_icon_padding\":-1")
        if let window {
            writer.appendStatic(",\"window_properties\":{\"class\":")
            writer.appendJSONString(window.appName)
            writer.appendStatic(",\"instance\":")
            writer.appendJSONString(window.bundleID)
            writer.appendStatic(",\"machine\":\"\",\"title\":")
            writer.appendJSONString(window.title)
            writer.appendStatic(",\"transient_for\":null,\"window_role\":")
            writer.appendJSONString(window.role)
            writer.append(0x7D)
        }
        writer.appendStatic(",\"window_rect\":")
        writeRect(relativeWindowRect(of: con), into: &writer)
        writer.appendStatic(",\"window_type\":")
        if let window {
            writer.appendStatic(windowTypeLiteral(window.type))
        } else {
            writer.appendStatic("null")
        }
        writer.appendStatic(",\"workspace_layout\":")
        writer.appendStatic(workspaceLayoutLiteral(con.workspaceLayout))
        writer.append(0x7D)
    }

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
                appendBool(flag, into: &bytes)
            } else if type == Int.self, let number = value as? Int {
                appendInt64(Int64(number), into: &bytes)
            } else if type == UInt32.self, let number = value as? UInt32 {
                appendUInt64(UInt64(number), into: &bytes)
            } else if type == Int32.self, let number = value as? Int32 {
                appendInt64(Int64(number), into: &bytes)
            } else if type == UInt64.self, let number = value as? UInt64 {
                appendUInt64(number, into: &bytes)
            } else if type == Int64.self, let number = value as? Int64 {
                appendInt64(number, into: &bytes)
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
            appendInt64(Int64(number), into: &bytes)
        } else {
            bytes.append(contentsOf: "\(number)".utf8)
        }
        return true
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    private static func write(_ string: String, into bytes: inout [UInt8]) {
        bytes.append(UInt8(ascii: "\""))
        let fastHandled: Bool = string.utf8.withContiguousStorageIfAvailable { buffer in
            var start = 0
            let count = buffer.count
            for i in 0..<count {
                let byte = buffer[i]
                if byte < 0x20 || byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "\\") {
                    if i > start {
                        bytes.append(contentsOf: buffer[start..<i])
                    }
                    appendEscaped(byte, into: &bytes)
                    start = i + 1
                }
            }
            if start < count {
                bytes.append(contentsOf: buffer[start..<count])
            }
            return true
        } ?? false
        if !fastHandled {
            for byte in string.utf8 {
                if byte < 0x20 || byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "\\") {
                    appendEscaped(byte, into: &bytes)
                } else {
                    bytes.append(byte)
                }
            }
        }
        bytes.append(UInt8(ascii: "\""))
    }

    private static func appendEscaped(_ byte: UInt8, into bytes: inout [UInt8]) {
        switch byte {
        case UInt8(ascii: "\""): appendASCII("\\\"", into: &bytes)
        case UInt8(ascii: "\\"): appendASCII("\\\\", into: &bytes)
        case 0x0A: appendASCII("\\n", into: &bytes)
        case 0x0D: appendASCII("\\r", into: &bytes)
        case 0x09: appendASCII("\\t", into: &bytes)
        case 0x08: appendASCII("\\b", into: &bytes)
        case 0x0C: appendASCII("\\f", into: &bytes)
        default:
            appendASCII("\\u00", into: &bytes)
            bytes.append(hexDigits[Int(byte >> 4)])
            bytes.append(hexDigits[Int(byte & 0xF)])
        }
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
