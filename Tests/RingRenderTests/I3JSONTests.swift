import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingRender

// i3's IPC replies and events (https://i3wm.org/docs/ipc.html): field sets, values, relative rects.

private struct Sample {
    let fixture: Fixture
    let output: Con, one: Con, two: Con
    let a: Con, tabs: Con, b: Con, c: Con, floating: Con, d: Con, scratch: Con
    var tree: Tree { fixture.tree }
}

/// Output "Main", visible frame (0, 25, 1000, 575). Workspace "1" (shown, gaps inner 5 and outer 2):
/// Safari with a normal border, a tabbed container of Terminal and Notes, a floating Calculator. Workspace
/// "2" (hidden): Mail. The scratchpad: Music. Terminal has focus.
private func sample() -> Sample {
    let fixture = Fixture { $0.workspaceGaps = ["1": Gaps(inner: 4, top: 2, right: 2, bottom: 2, left: 2)] }
    let output = fixture.output(frame: rect(0, 0, 1000, 600), visibleFrame: rect(0, 25, 1000, 575))
    let one = fixture.workspace("1", on: output)
    one.gapsOffset = Gaps(inner: 1)
    let two = fixture.workspace("2", on: output)
    let a = fixture.window("Safari", in: one, title: "Start", percent: 0.5, border: .normal)
    a.marks = ["x", "_hidden"]
    let tabs = fixture.container(.tabbed, in: one, percent: 0.5)
    let b = fixture.window("Terminal", in: tabs, percent: 0.5)
    let c = fixture.window("Notes", in: tabs, percent: 0.5)
    let floating = fixture.floatingWindow("Calculator", frame: rect(300, 200, 200, 300), on: one)
    let d = fixture.window("Mail", in: two)
    let scratch = fixture.floatingWindow("Music", frame: rect(10, 10, 100, 100), on: fixture.tree.scratchpadWorkspace)
    scratch.marks = ["s"]
    scratch.scratchpadState = .fresh
    fixture.focus(b)
    fixture.render()
    return Sample(fixture: fixture, output: output, one: one, two: two, a: a, tabs: tabs, b: b, c: c,
                  floating: floating, d: d, scratch: scratch)
}

private let commonKeys: Set<String> = [
    "id", "type", "orientation", "scratchpad_state", "percent", "urgent", "marks", "focused", "layout",
    "workspace_layout", "last_split_layout", "border", "current_border_width", "rect", "deco_rect", "window_rect",
    "geometry", "name", "window_icon_padding", "window", "window_type", "nodes", "floating_nodes", "focus",
    "fullscreen_mode", "sticky", "floating", "swallows",
]
private let optionalKeys: Set<String> = [
    "output", "num", "gaps", "window_properties", "app_id", "pid", "title_format", "actual_deco_rect",
]

@Test func treeDumpHasI3sShape() {
    let sample = sample()
    let dump = I3JSON.tree(sample.tree)

    #expect(dump["id"] as? Int == 0)
    #expect(dump["type"] as? String == "root")
    #expect(dump["name"] as? String == "root")
    #expect(dump["layout"] as? String == "splith")
    #expect(dump["orientation"] as? String == "horizontal")
    #expect(dump["output"] == nil)

    let outputs = dump["nodes"] as! [[String: Any]]
    #expect(outputs.map { $0["name"] as? String } == ["__i3", "Main"])
    for (output, con) in zip(outputs, sample.tree.root.nodes) {
        #expect(output["type"] as? String == "output")
        #expect(output["layout"] as? String == "output")
        #expect(output["orientation"] as? String == "none")
        #expect(output["output"] == nil)
        let children = output["nodes"] as! [[String: Any]]
        #expect(children.count == 1)
        let content = children[0]
        #expect(content["type"] as? String == "con")
        #expect(content["name"] as? String == "content")
        #expect(content["layout"] as? String == "splith")
        #expect(content["id"] as? Int == -con.id)
        #expect(content["id"] as? Int == I3JSON.contentID(for: con))
        #expect(content["output"] as? String == con.name)
        #expect(output["focus"] as? [Int] == [-con.id])
        #expect(content["focus"] as? [Int] == con.focusOrder.map(\.id))
    }

    let scratchContent = (outputs[0]["nodes"] as! [[String: Any]])[0]
    let scratch = (scratchContent["nodes"] as! [[String: Any]])[0]
    #expect(scratch["name"] as? String == "__i3_scratch")
    #expect(scratch["type"] as? String == "workspace")
    #expect(scratch["fullscreen_mode"] as? Int == 1)
    #expect(scratch["num"] as? Int == -1)
    #expect((scratch["floating_nodes"] as? [[String: Any]])?.count == 1)

    let content = (outputs[1]["nodes"] as! [[String: Any]])[0]
    #expect(ipcRect(content["rect"]) == rect(0, 25, 1000, 575))
    #expect((content["nodes"] as! [[String: Any]]).map { $0["name"] as? String } == ["1", "2"])

    let ids = allNodes(dump).compactMap { $0["id"] as? Int }
    #expect(ids.count == allNodes(dump).count)
    #expect(Set(ids).count == ids.count)
    #expect(Set(ids).isSuperset(of: sample.tree.allCons.map(\.id)))
}

@Test func everyNodeHasI3sFields() {
    let sample = sample()
    sample.a.titleFormat = "%title"
    let nodes = allNodes(I3JSON.tree(sample.tree))
    #expect(nodes.count == sample.tree.allCons.count + 2)

    for node in nodes {
        let keys = Set(node.keys)
        let type = node["type"] as? String ?? "?"
        #expect(keys.isSuperset(of: commonKeys), "\(type) lacks \(commonKeys.subtracting(keys))")
        #expect(keys.isSubset(of: commonKeys.union(optionalKeys)), "\(type) has \(keys.subtracting(commonKeys))")
        #expect(keys.contains("output") == (type != "root" && type != "output"))
        #expect(keys.contains("num") == (type == "workspace"))
        #expect(keys.contains("gaps") == (type == "workspace"))
        let hasWindow = !isNull(node["window"])
        for key in ["window_properties", "app_id", "pid"] {
            #expect(keys.contains(key) == hasWindow, "\(key) on \(type)")
        }

        #expect(["root", "output", "con", "floating_con", "workspace"].contains(type))
        #expect(["splith", "splitv", "stacked", "tabbed", "output"].contains(node["layout"] as? String ?? ""))
        #expect(["default", "stacked", "tabbed"].contains(node["workspace_layout"] as? String ?? ""))
        #expect(["splith", "splitv"].contains(node["last_split_layout"] as? String ?? ""))
        #expect(["normal", "none", "pixel"].contains(node["border"] as? String ?? ""))
        #expect(["none", "horizontal", "vertical"].contains(node["orientation"] as? String ?? ""))
        #expect(["none", "fresh", "changed"].contains(node["scratchpad_state"] as? String ?? ""))
        #expect(["auto_off", "auto_on", "user_off", "user_on"].contains(node["floating"] as? String ?? ""))
        #expect([0, 1, 2].contains(node["fullscreen_mode"] as? Int ?? -1))
        #expect(isNull(node["percent"]) || node["percent"] is Double)
        #expect(node["urgent"] is Bool && node["focused"] is Bool && node["sticky"] is Bool)
        #expect(node["marks"] is [String])
        #expect((node["swallows"] as? [Any])?.isEmpty == true)
        for key in ["rect", "deco_rect", "window_rect", "geometry"] {
            #expect(ipcRect(node[key]) != nil, "\(key) of \(type)")
        }
        if keys.contains("actual_deco_rect") { #expect(ipcRect(node["actual_deco_rect"]) != nil) }

        // `focus` names exactly the children, tiling and floating.
        let children = (node["nodes"] as! [[String: Any]]) + (node["floating_nodes"] as! [[String: Any]])
        let focus = node["focus"] as? [Int] ?? []
        #expect(Set(focus) == Set(children.compactMap { $0["id"] as? Int }))
        #expect(focus.count == children.count)

        if let properties = node["window_properties"] as? [String: Any] {
            #expect(Set(properties.keys) == ["class", "instance", "title", "window_role", "machine", "transient_for"])
            #expect(isNull(properties["transient_for"]))
            #expect(node["window"] is Int && node["window_type"] is String && node["pid"] is Int)
        } else {
            #expect(isNull(node["window_type"]))
        }
    }
}

@Test func windowNodeValues() {
    let sample = sample()
    let dump = I3JSON.tree(sample.tree)
    let a = try! #require(dumpedNode(sample.a.id, in: dump))

    #expect(a["type"] as? String == "con")
    #expect(a["window"] as? Int == Int(sample.a.windowID))
    #expect(a["window_type"] as? String == "normal")
    #expect(a["name"] as? String == "Start")
    #expect(a["border"] as? String == "normal")
    // The width the window is drawn with, not ring's -1.
    #expect(a["current_border_width"] as? Int == 2)
    #expect(a["percent"] as? Double == 0.5)
    #expect(a["marks"] as? [String] == ["x", "_hidden"])
    #expect(a["focused"] as? Bool == false)
    #expect(a["urgent"] as? Bool == false)
    #expect(a["floating"] as? String == "auto_off")
    #expect(a["fullscreen_mode"] as? Int == 0)
    #expect(a["scratchpad_state"] as? String == "none")
    #expect(a["orientation"] as? String == "none")
    #expect(a["output"] as? String == "Main")
    #expect(a["app_id"] as? String == "com.example.safari")
    #expect(a["pid"] as? Int == Int(sample.a.window!.pid))
    #expect((a["nodes"] as? [Any])?.isEmpty == true)
    #expect((a["focus"] as? [Int]) == [])
    let properties = a["window_properties"] as! [String: Any]
    #expect(properties["class"] as? String == "Safari")
    #expect(properties["instance"] as? String == "com.example.safari")
    #expect(properties["title"] as? String == "Start")
    #expect(properties["window_role"] as? String == "AXStandardWindow")
    #expect(properties["machine"] as? String == "")

    #expect(dumpedNode(sample.b.id, in: dump)?["focused"] as? Bool == true)
    #expect(allNodes(dump).filter { $0["focused"] as? Bool == true }.count == 1)

    let floating = try! #require(dumpedNode(sample.floating.id, in: dump))
    #expect(floating["floating"] as? String == "user_on")
    let wrapper = try! #require(dumpedNode(sample.floating.parent!.id, in: dump))
    #expect(wrapper["type"] as? String == "floating_con")
    #expect(ipcRect(wrapper["rect"]) == rect(300, 200, 200, 300))
    #expect((wrapper["nodes"] as? [[String: Any]])?.first?["id"] as? Int == sample.floating.id)

    let scratch = try! #require(dumpedNode(sample.scratch.id, in: dump))
    #expect(scratch["scratchpad_state"] as? String == "fresh")
    #expect(scratch["output"] as? String == "__i3")
}

@Test func containerAndWorkspaceNodeValues() {
    let sample = sample()
    let dump = I3JSON.tree(sample.tree)

    let tabs = try! #require(dumpedNode(sample.tabs.id, in: dump))
    #expect(tabs["layout"] as? String == "tabbed")
    #expect(tabs["orientation"] as? String == "horizontal")
    #expect(tabs["last_split_layout"] as? String == "splith")
    #expect(isNull(tabs["window"]))
    #expect(isNull(tabs["name"]))
    #expect(tabs["current_border_width"] as? Int == -1)
    #expect(tabs["focus"] as? [Int] == [sample.b.id, sample.c.id])
    #expect((tabs["nodes"] as? [[String: Any]])?.map { $0["id"] as? Int } == [sample.b.id, sample.c.id])

    let one = try! #require(dumpedNode(sample.one.id, in: dump))
    #expect(one["type"] as? String == "workspace")
    #expect(one["name"] as? String == "1")
    #expect(one["num"] as? Int == 1)
    #expect(one["layout"] as? String == "splith")
    #expect(one["orientation"] as? String == "horizontal")
    #expect(one["output"] as? String == "Main")
    #expect(one["fullscreen_mode"] as? Int == 1)
    #expect(ipcRect(one["rect"]) == rect(2, 27, 996, 571))
    #expect(one["gaps"] as? [String: Int] == ["inner": 5, "top": 2, "right": 2, "bottom": 2, "left": 2])
    #expect((one["floating_nodes"] as? [[String: Any]])?.first?["type"] as? String == "floating_con")
    #expect(one["focus"] as? [Int] == sample.one.focusOrder.map(\.id))

    let two = try! #require(dumpedNode(sample.two.id, in: dump))
    #expect(two["fullscreen_mode"] as? Int == 0)
    #expect(two["gaps"] as? [String: Int] == ["inner": 0, "top": 0, "right": 0, "bottom": 0, "left": 0])

    let output = try! #require(dumpedNode(sample.output.id, in: dump))
    #expect(ipcRect(output["rect"]) == rect(0, 0, 1000, 600))
    #expect(isNull(output["percent"]))
}

@Test func layoutNamesAndOrientations() {
    let fixture = Fixture()
    let output = fixture.output()
    let empty = fixture.workspace("1", on: output)
    let workspace = fixture.workspace("2", on: output, layout: .splitv)
    let stack = fixture.container(.stacked, in: workspace)
    stack.lastSplitLayout = .splitv
    fixture.window("A", in: stack)
    let column = fixture.container(.splitv, in: workspace)
    column.lastSplitLayout = .splith
    fixture.window("B", in: column)
    let dump = I3JSON.tree(fixture.tree)

    #expect(dumpedNode(empty.id, in: dump)?["orientation"] as? String == "none")
    #expect(dumpedNode(workspace.id, in: dump)?["orientation"] as? String == "vertical")
    #expect(dumpedNode(stack.id, in: dump)?["layout"] as? String == "stacked")
    #expect(dumpedNode(stack.id, in: dump)?["orientation"] as? String == "vertical")
    #expect(dumpedNode(stack.id, in: dump)?["last_split_layout"] as? String == "splitv")
    // A split container's own layout is the one it reports.
    #expect(dumpedNode(column.id, in: dump)?["last_split_layout"] as? String == "splitv")
}

@Test func rectsAreRelativeAsInI3() {
    let sample = sample()
    let dump = I3JSON.tree(sample.tree)

    // A normal border in a split: the title bar is part of the window's rect (i3 4.21 and later).
    #expect(sample.a.rect == rect(7, 32, 491, 561))
    let a = try! #require(dumpedNode(sample.a.id, in: dump))
    #expect(ipcRect(a["rect"]) == rect(7, 32, 491, 561))
    #expect(ipcRect(a["deco_rect"]) == rect(5, 5, 491, 22))
    #expect(ipcRect(a["actual_deco_rect"]) == rect(0, 0, 491, 22))
    #expect(ipcRect(a["window_rect"]) == rect(2, 22, 487, 537))

    // Tabs are relative to the tabbed container, windows to their own rect.
    #expect(sample.tabs.rect == rect(502, 32, 491, 561))
    let b = try! #require(dumpedNode(sample.b.id, in: dump))
    #expect(ipcRect(b["rect"]) == rect(502, 54, 491, 539))
    #expect(ipcRect(b["deco_rect"]) == rect(0, 0, 245, 22))
    #expect(ipcRect(b["window_rect"]) == rect(2, 0, 487, 537))
    #expect(b["actual_deco_rect"] == nil)
    #expect(ipcRect(dumpedNode(sample.c.id, in: dump)?["deco_rect"]) == rect(245, 0, 246, 22))

    let floating = try! #require(dumpedNode(sample.floating.id, in: dump))
    #expect(ipcRect(floating["rect"]) == rect(300, 200, 200, 300))
    #expect(ipcRect(floating["window_rect"]) == rect(2, 2, 196, 296))
    #expect(ipcRect(floating["deco_rect"]) == .zero)

    let one = try! #require(dumpedNode(sample.one.id, in: dump))
    #expect(ipcRect(one["deco_rect"]) == .zero)
    #expect(ipcRect(one["window_rect"]) == .zero)
}

@Test func urgencyAndFullscreenModesAreReportedAsI3KeepsThem() {
    let sample = sample()
    sample.c.urgent = true
    sample.d.fullscreenMode = .global
    sample.b.fullscreenMode = .output
    let dump = I3JSON.tree(sample.tree)

    #expect(dumpedNode(sample.c.id, in: dump)?["urgent"] as? Bool == true)
    #expect(dumpedNode(sample.tabs.id, in: dump)?["urgent"] as? Bool == true)
    #expect(dumpedNode(sample.one.id, in: dump)?["urgent"] as? Bool == true)
    #expect(dumpedNode(sample.output.id, in: dump)?["urgent"] as? Bool == false)
    #expect(dumpedNode(sample.two.id, in: dump)?["urgent"] as? Bool == false)
    #expect(dumpedNode(sample.b.id, in: dump)?["fullscreen_mode"] as? Int == 1)
    #expect(dumpedNode(sample.d.id, in: dump)?["fullscreen_mode"] as? Int == 2)

    // A stale flag on a container is not believed once nothing inside it is urgent.
    sample.c.urgent = false
    sample.tabs.urgent = true
    #expect(dumpedNode(sample.tabs.id, in: I3JSON.tree(sample.tree))?["urgent"] as? Bool == false)
}

@Test func getWorkspacesReply() {
    let sample = sample()
    sample.d.urgent = true
    let reply = I3JSON.workspaces(sample.tree)

    #expect(reply.count == 2)
    for workspace in reply {
        #expect(Set(workspace.keys) == ["id", "num", "name", "visible", "focused", "urgent", "rect", "output"])
    }
    #expect(reply[0]["id"] as? Int == sample.one.id)
    #expect(reply[0]["num"] as? Int == 1)
    #expect(reply[0]["name"] as? String == "1")
    #expect(reply[0]["visible"] as? Bool == true)
    #expect(reply[0]["focused"] as? Bool == true)
    #expect(reply[0]["urgent"] as? Bool == false)
    #expect(ipcRect(reply[0]["rect"]) == rect(2, 27, 996, 571))
    #expect(reply[0]["output"] as? String == "Main")
    #expect(reply[1]["name"] as? String == "2")
    #expect(reply[1]["visible"] as? Bool == false)
    #expect(reply[1]["focused"] as? Bool == false)
    #expect(reply[1]["urgent"] as? Bool == true)
}

@Test func getOutputsReply() {
    let fixture = Fixture()
    let main = fixture.output("Main", frame: rect(0, 0, 1000, 600), visibleFrame: rect(0, 25, 1000, 575))
    fixture.output("Side", frame: rect(1000, 0, 800, 600), primary: false)
    fixture.workspace("3", on: main)
    fixture.render()
    let reply = I3JSON.outputs(fixture.tree)

    #expect(reply.count == 2)
    for output in reply {
        #expect(Set(output.keys) == ["name", "active", "primary", "current_workspace", "rect"])
        #expect(output["active"] as? Bool == true)
    }
    #expect(reply[0]["name"] as? String == "Main")
    #expect(reply[0]["primary"] as? Bool == true)
    #expect(reply[0]["current_workspace"] as? String == "3")
    #expect(ipcRect(reply[0]["rect"]) == rect(0, 0, 1000, 600))
    #expect(reply[1]["name"] as? String == "Side")
    #expect(reply[1]["primary"] as? Bool == false)
    #expect(isNull(reply[1]["current_workspace"]))
}

@Test func getMarksReplyListsEveryMark() {
    let sample = sample()
    sample.tabs.marks = ["group"]
    // In tree order: the scratchpad's output comes first.
    #expect(I3JSON.marks(sample.tree) == ["s", "x", "_hidden", "group"])
}

@Test func workspaceEventsCarryFullDumps() {
    let sample = sample()
    let event = I3JSON.event(.workspace(.focus, current: sample.one, old: sample.two), in: sample.tree)
    #expect(event.name == "workspace")
    #expect(event.type == 0x8000_0000)
    #expect(Set(event.payload.keys) == ["change", "current", "old"])
    #expect(event.payload["change"] as? String == "focus")
    let current = event.payload["current"] as! [String: Any]
    #expect(current["id"] as? Int == sample.one.id)
    #expect((current["nodes"] as? [[String: Any]])?.count == 2)
    #expect((event.payload["old"] as? [String: Any])?["id"] as? Int == sample.two.id)

    let initial = I3JSON.event(.workspace(.`init`, current: sample.two, old: nil), in: sample.tree)
    #expect(initial.payload["change"] as? String == "init")
    #expect(isNull(initial.payload["old"]))
    let reload = I3JSON.event(.workspace(.reload, current: nil, old: nil), in: sample.tree)
    #expect(isNull(reload.payload["current"]))
}

@Test func windowAndOutputEvents() {
    let sample = sample()
    let event = I3JSON.event(.window(.fullscreenMode, container: sample.a), in: sample.tree)
    #expect(event.name == "window")
    #expect(event.type == 0x8000_0003)
    #expect(Set(event.payload.keys) == ["change", "container"])
    #expect(event.payload["change"] as? String == "fullscreen_mode")
    #expect((event.payload["container"] as? [String: Any])?["id"] as? Int == sample.a.id)

    let output = I3JSON.event(.output, in: sample.tree)
    #expect(output.name == "output")
    #expect(output.type == 0x8000_0001)
    #expect(output.payload as? [String: String] == ["change": "unspecified"])
}

@Test func closedWindowCanStillBeDescribed() {
    let sample = sample()
    let gone = sample.tree.makeCon(.con)
    gone.window = WindowInfo(id: 999, pid: 1, appName: "Gone", title: "Bye")
    gone.rect = rect(100, 100, 300, 200)
    gone.decoRect = rect(100, 100, 300, 22)
    let event = I3JSON.event(.window(.close, container: gone), in: sample.tree)
    let container = event.payload["container"] as! [String: Any]

    #expect(container["change"] == nil)
    #expect(isNull(container["output"]))
    #expect(container["window"] as? Int == 999)
    #expect(ipcRect(container["deco_rect"]) == rect(0, 0, 300, 22))
    #expect(try! JSONSerialization.jsonObject(with: I3JSON.data(event.payload)) is [String: Any])
}

@Test func serializationGivesStableJSON() throws {
    let sample = sample()
    let data = try I3JSON.data(I3JSON.tree(sample.tree))
    let parsed = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(parsed["type"] as? String == "root")
    #expect(allNodes(parsed).count == allNodes(I3JSON.tree(sample.tree)).count)
    #expect(try I3JSON.data(I3JSON.tree(sample.tree)) == data)
    #expect(String(decoding: try I3JSON.data(I3JSON.marks(sample.tree)), as: UTF8.self) == #"["s","x","_hidden"]"#)
    #expect(String(decoding: try I3JSON.data(["a/b": 1]), as: UTF8.self) == #"{"a/b":1}"#)

    #expect(thrownError { _ = try I3JSON.data(["x": Double.nan]) } as? I3JSON.SerializationError == .notJSON)
    #expect(thrownError { _ = try I3JSON.data(Date()) } as? I3JSON.SerializationError == .notJSON)
}

@Test func percentIsNullWithoutAShare() {
    let sample = sample()
    sample.b.percent = .nan
    let dump = I3JSON.tree(sample.tree)
    #expect(isNull(dumpedNode(sample.b.id, in: dump)?["percent"]))
    #expect(isNull(dumpedNode(sample.d.id, in: dump)?["percent"]))
    #expect(dumpedNode(sample.c.id, in: dump)?["percent"] as? Double == 0.5)
}

@Test func theWriterSaysWhatJSONSerializationWouldRead() throws {
    let value: [String: Any] = [
        "text": "a \"quoted\" back\\slash / slash\nnew line\ttab \u{01} é 日本 🙂",
        "numbers": [0, -7, 3.5, 1.0, 0.1, 1e-7, 123456789012, UInt32(4_000_000_000), CGFloat(2.25)] as [Any],
        "flags": [true, false],
        "nothing": NSNull(),
        "empty": [String: Any](),
        "list": [Any](),
        "nested": ["b": ["c": [1, 2, 3]], "a": "first"] as [String: Any],
    ]
    let data = try I3JSON.data(value)
    let read = try JSONSerialization.jsonObject(with: data) as? NSDictionary
    #expect(read == value as NSDictionary)
    // Keys in one fixed order, no spaces, a whole number without a fraction.
    #expect(String(decoding: try I3JSON.data(["b": 1.0, "a": [true, NSNull()]] as [String: Any]), as: UTF8.self) == #"{"a":[true,null],"b":1}"#)
    // What it does not know is left to JSONSerialization, and what that refuses is refused.
    #expect(String(decoding: try I3JSON.data(["n": NSNumber(value: 5)]), as: UTF8.self) == #"{"n":5}"#)
    #expect(throws: I3JSON.SerializationError.notJSON) { try I3JSON.data(["d": Date()]) }
    #expect(throws: I3JSON.SerializationError.notJSON) { try I3JSON.data(["x": Double.nan]) }
}

@Test func directStreamingMatchesDictionarySerializationByteForByte() throws {
    let sample = sample()
    sample.a.titleFormat = "%title"
    sample.b.window?.title = "a \"quoted\" \\ \n\t\u{01} title"
    sample.c.urgent = true
    sample.d.fullscreenMode = .global

    #expect(I3JSON.treeData(sample.tree) == (try I3JSON.data(I3JSON.tree(sample.tree))))
    #expect(I3JSON.workspacesData(sample.tree) == (try I3JSON.data(I3JSON.workspaces(sample.tree))))
    #expect(I3JSON.outputsData(sample.tree) == (try I3JSON.data(I3JSON.outputs(sample.tree))))
    #expect(I3JSON.marksData(sample.tree) == (try I3JSON.data(I3JSON.marks(sample.tree))))

    let wsEvent = TreeEvent.workspace(.focus, current: sample.one, old: sample.two)
    #expect(I3JSON.eventData(wsEvent, in: sample.tree) == (try I3JSON.data(I3JSON.event(wsEvent, in: sample.tree).payload)))
    let wsNilEvent = TreeEvent.workspace(.`init`, current: sample.one, old: nil)
    #expect(I3JSON.eventData(wsNilEvent, in: sample.tree) == (try I3JSON.data(I3JSON.event(wsNilEvent, in: sample.tree).payload)))
    let winEvent = TreeEvent.window(.focus, container: sample.a)
    #expect(I3JSON.eventData(winEvent, in: sample.tree) == (try I3JSON.data(I3JSON.event(winEvent, in: sample.tree).payload)))
    let outEvent = TreeEvent.output
    #expect(I3JSON.eventData(outEvent, in: sample.tree) == (try I3JSON.data(I3JSON.event(outEvent, in: sample.tree).payload)))

    sample.d.parent = nil
    let detachedEvent = TreeEvent.window(.close, container: sample.d)
    #expect(I3JSON.eventData(detachedEvent, in: sample.tree) == (try I3JSON.data(I3JSON.event(detachedEvent, in: sample.tree).payload)))
}
