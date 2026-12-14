import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingRender

// The saved-state codec: round trips, versions, garbage and impossible trees.

/// Every field of a container that is not derived, with its place in the tree by id.
private struct Fields: Equatable {
    var id: ConID, kind: Con.Kind, parent: ConID?
    var nodes: [ConID], floatingNodes: [ConID], focusOrder: [ConID]
    var layout: Layout, lastSplitLayout: Layout, workspaceLayout: WorkspaceLayout, percent: Double
    var rect: CGRect, windowRect: CGRect, decoRect: CGRect, geometry: CGRect
    var name: String, num: Int, window: WindowInfo?, output: OutputInfo?, marks: [String]
    var fullscreenMode: FullscreenMode, floating: FloatingState, sticky: Bool, scratchpadState: ScratchpadState
    var urgent: Bool, urgentSince: Date?, borderStyle: BorderStyle, borderWidth: Int, titleFormat: String?
    var gapsOffset: Gaps

    init(_ con: Con) {
        id = con.id
        kind = con.kind
        parent = con.parent?.id
        nodes = con.nodes.map(\.id)
        floatingNodes = con.floatingNodes.map(\.id)
        focusOrder = con.focusOrder.map(\.id)
        layout = con.layout
        lastSplitLayout = con.lastSplitLayout
        workspaceLayout = con.workspaceLayout
        percent = con.percent
        rect = con.rect
        windowRect = con.windowRect
        decoRect = con.decoRect
        geometry = con.geometry
        name = con.name
        num = con.num
        window = con.window
        output = con.output
        marks = con.marks
        fullscreenMode = con.fullscreenMode
        floating = con.floating
        sticky = con.sticky
        scratchpadState = con.scratchpadState
        urgent = con.urgent
        urgentSince = con.urgentSince
        borderStyle = con.borderStyle
        borderWidth = con.borderWidth
        titleFormat = con.titleFormat
        gapsOffset = con.gapsOffset
    }
}

/// Two outputs, three workspaces, nested tabbed and split containers, a floating window, a fullscreen
/// window on a hidden workspace, a scratchpad window, and every field set to something other than its
/// default somewhere.
private func richFixture() -> Fixture {
    let fixture = Fixture {
        $0.gaps = Gaps(inner: 6, top: 3, right: 3, bottom: 3, left: 3)
        $0.workspaceGaps = ["2: web": Gaps(inner: 2)]
        $0.hideEdgeBorders = .vertical
    }
    let left = fixture.output("Left", frame: rect(0, 0, 1440, 900), visibleFrame: rect(0, 25, 1440, 875))
    let right = fixture.output("Right", frame: rect(1440, -200, 1920, 1080), primary: false)
    let one = fixture.workspace("1", on: left)
    let web = fixture.workspace("2: web", on: left)
    web.gapsOffset = Gaps(inner: 3, top: 1, right: 2, bottom: 3, left: 4)
    web.workspaceLayout = .tabbed
    let three = fixture.workspace("3", on: right, layout: .splitv)

    let a = fixture.window("Safari", in: one, title: "Docs", percent: 0.4, border: .normal)
    a.marks = ["docs", "_x"]
    a.titleFormat = "%class: %title"
    a.urgent = true
    a.urgentSince = Date(timeIntervalSinceReferenceDate: 812_345_678.25)
    a.geometry = rect(10, 20, 800, 600)
    let tabs = fixture.container(.tabbed, in: one, percent: 0.6)
    tabs.lastSplitLayout = .splitv
    fixture.window("Terminal", in: tabs, percent: 0.5)
    let column = fixture.container(.splitv, in: tabs, percent: 0.5)
    let c = fixture.window("Notes", in: column, percent: 0.3)
    let d = fixture.window("Mail", in: column, percent: 0.7)
    d.borderWidth = 5
    d.borderStyle = .none
    let floating = fixture.floatingWindow("Calculator", frame: rect(300, 200, 250, 300), on: one, border: .normal)
    floating.sticky = true
    floating.window?.type = .utility
    floating.floating = .autoOn

    let e = fixture.window("Xcode", in: web)
    e.fullscreenMode = .output
    let g = fixture.window("Finder", in: three)
    g.window = WindowInfo(id: g.windowID, pid: 77, appName: "Finder", bundleID: "com.apple.finder", title: "Home",
                          role: "AXDialog", type: .dialog, isResizable: false, hasFullscreenButton: false,
                          identifier: "main")
    g.floating = .userOff

    let s = fixture.floatingWindow("Music", frame: rect(100, 100, 400, 300), on: fixture.tree.scratchpadWorkspace)
    s.scratchpadState = .changed
    s.marks = ["music"]
    s.rect = rect(100, 100, 400, 300)
    s.windowRect = rect(102, 102, 396, 296)

    fixture.focus(c)
    fixture.tree.previousWorkspaceName = "2: web"
    return fixture
}

@Test func snapshotRoundTripRebuildsTheSameTree() throws {
    let original = richFixture().tree
    let originalResult = render(original)

    let data = try snapshot(of: original).encoded()
    let restored = try restore(try TreeSnapshot(data: data), settings: original.settings)

    // Rects come back too, so the restored tree describes the screen before it is rendered.
    #expect(try I3JSON.data(I3JSON.tree(restored)) == I3JSON.data(I3JSON.tree(original)))
    #expect(render(restored) == originalResult)
    #expect(try I3JSON.data(I3JSON.tree(restored)) == I3JSON.data(I3JSON.tree(original)))
    #expect(try I3JSON.data(I3JSON.workspaces(restored)) == I3JSON.data(I3JSON.workspaces(original)))
    #expect(try I3JSON.data(I3JSON.outputs(restored)) == I3JSON.data(I3JSON.outputs(original)))

    #expect(restored.allCons.map(Fields.init) == original.allCons.map(Fields.init))
    #expect(snapshot(of: restored) == snapshot(of: original))
    #expect(restored.focused.id == original.focused.id)
    #expect(restored.focused === restored.con(id: original.focused.id))
    #expect(restored.previousWorkspaceName == "2: web")
    #expect(restored.scratchpadWorkspace.name == Tree.scratchpadWorkspaceName)
    #expect(restored.scratchpadWorkspace.floatingNodes.count == 1)
    #expect(restored.events.isEmpty)
    #expect(restored.settings == original.settings)
}

@Test func restoredTreeIsWiredTogether() throws {
    let original = richFixture().tree
    let restored = try restore(snapshot(of: original), settings: original.settings)

    for con in restored.allCons {
        for child in con.nodes + con.floatingNodes {
            #expect(child.parent === con)
        }
        let children = Set((con.nodes + con.floatingNodes).map(ObjectIdentifier.init))
        #expect(con.focusOrder.allSatisfy { children.contains(ObjectIdentifier($0)) })
    }
    #expect(restored.root.parent == nil)
    // New containers get ids above every restored one.
    let highest = original.allCons.map(\.id).max()!
    #expect(restored.makeCon(.con).id == highest + 1)
}

@Test func restoringAnEmptyTreeWorks() throws {
    let tree = Tree()
    let restored = try restore(TreeSnapshot(data: snapshot(of: tree).encoded()))
    #expect(restored.allCons.map(Fields.init) == tree.allCons.map(Fields.init))
    #expect(restored.focused === restored.root)
    #expect(restored.makeCon(.con).id == 3)
}

@Test func unknownVersionsAreRejected() throws {
    let data = try snapshot(of: richFixture().tree).encoded()
    var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    for version in [0, 2, 99, -1] {
        object["version"] = version
        let changed = try JSONSerialization.data(withJSONObject: object)
        #expect(thrownError { _ = try TreeSnapshot(data: changed) } as? SavedStateError
            == .unsupportedVersion(version))
    }

    var future = snapshot(of: Tree())
    future.version = 2
    #expect(thrownError { _ = try restore(future) } as? SavedStateError == .unsupportedVersion(2))
    #expect(SavedStateError.unsupportedVersion(2).description.contains("version 2"))
}

@Test func garbageIsRejectedAsMalformed() throws {
    let valid = try snapshot(of: richFixture().tree).encoded()
    let validText = String(decoding: valid, as: UTF8.self)
    let samples: [Data] = [
        Data(),
        Data("not json".utf8),
        Data("[1, 2, 3]".utf8),
        Data("{}".utf8),
        Data(#"{"version": "1"}"#.utf8),
        Data(#"{"version": 1}"#.utf8),
        valid.prefix(valid.count / 2),
        Data(validText.replacingOccurrences(of: #""layout":"tabbed""#, with: #""layout":"diagonal""#).utf8),
        Data(validText.replacingOccurrences(of: #""focused":"#, with: #""focus":"#).utf8),
    ]
    for data in samples {
        let error = thrownError { _ = try TreeSnapshot(data: data) }
        #expect(isMalformed(error), "\(String(decoding: data.prefix(40), as: UTF8.self)): \(String(describing: error))")
    }
    #expect(SavedStateError.malformed("x").description == "saved state is malformed: x")
}

@Test func numbersJSONCannotHoldAreRefused() {
    let tree = richFixture().tree
    tree.workspaces[0].nodes[0].percent = .infinity
    #expect(isMalformed(thrownError { _ = try snapshot(of: tree).encoded() }))
    #expect(isMalformed(thrownError { _ = try restore(snapshot(of: tree)) }))
}

/// A tree to break: output "Main", workspace "1" with A and a column holding B, and a floating F.
private struct Parts {
    let snapshot: TreeSnapshot
    let output: ConID, workspace: ConID, a: ConID, column: ConID, b: ConID, wrapper: ConID, scratchpad: ConID
}

private func parts() -> Parts {
    let fixture = Fixture()
    let output = fixture.output()
    let workspace = fixture.workspace("1", on: output)
    let a = fixture.window("A", in: workspace)
    let column = fixture.container(.splitv, in: workspace)
    let b = fixture.window("B", in: column)
    let floating = fixture.floatingWindow("F", frame: rect(0, 0, 100, 100), on: workspace)
    fixture.focus(b)
    return Parts(snapshot: snapshot(of: fixture.tree), output: output.id, workspace: workspace.id, a: a.id,
                 column: column.id, b: b.id, wrapper: floating.parent!.id,
                 scratchpad: fixture.tree.scratchpadWorkspace.id)
}

@discardableResult
private func edit(_ node: inout TreeSnapshot.Node, _ id: ConID, _ change: (inout TreeSnapshot.Node) -> Void) -> Bool {
    if node.id == id {
        change(&node)
        return true
    }
    for index in node.nodes.indices where edit(&node.nodes[index], id, change) { return true }
    for index in node.floatingNodes.indices where edit(&node.floatingNodes[index], id, change) { return true }
    return false
}

private func node(_ id: ConID, in snapshot: TreeSnapshot) -> TreeSnapshot.Node? {
    func find(_ node: TreeSnapshot.Node) -> TreeSnapshot.Node? {
        if node.id == id { return node }
        return (node.nodes + node.floatingNodes).lazy.compactMap(find).first
    }
    return find(snapshot.root)
}

/// The reason `restore` gives for a broken snapshot, nil if it restores.
private func failure(_ breakIt: (inout TreeSnapshot, Parts) -> Void) -> String? {
    let parts = parts()
    var snapshot = parts.snapshot
    breakIt(&snapshot, parts)
    switch thrownError({ _ = try restore(snapshot) }) as? SavedStateError {
    case let .malformed(reason)?: return reason
    case .unsupportedVersion?: return "version"
    case nil: return nil
    }
}

@Test func impossibleTreesAreRejected() {
    #expect(failure { _, _ in } == nil)

    #expect(failure { s, p in
        edit(&s.root, p.column) { $0.id = p.a }
        edit(&s.root, p.workspace) { $0.focusOrder = $0.focusOrder.map { $0 == p.column ? p.a : $0 } }
    }?.contains("used twice") == true)
    #expect(failure { s, p in
        let window = node(p.a, in: s)!.window
        edit(&s.root, p.b) { $0.window = window }
    }?.contains("in the tree twice") == true)
    #expect(failure { s, p in
        edit(&s.root, p.workspace) { $0.focusOrder.removeLast() }
    }?.contains("focus order") == true)
    #expect(failure { s, p in
        edit(&s.root, p.workspace) { $0.focusOrder.append(p.b) }
    }?.contains("focus order") == true)
    #expect(failure { s, p in
        edit(&s.root, p.a) { $0.kind = .workspace }
    }?.contains("as a child") == true)
    #expect(failure { s, p in
        let wrapper = node(p.wrapper, in: s)!
        edit(&s.root, p.column) { $0.floatingNodes.append(wrapper) }
    }?.contains("floating children") == true)
    #expect(failure { s, p in
        edit(&s.root, p.wrapper) { $0.kind = .con }
    }?.contains("among its floating") == true)
    #expect(failure { s, p in
        edit(&s.root, p.workspace) { $0.window = WindowInfo(id: 5000, pid: 1, appName: "X") }
    }?.contains("holds a window but is a workspace") == true)
    #expect(failure { s, p in
        edit(&s.root, p.column) { $0.window = WindowInfo(id: 5000, pid: 1, appName: "X") }
    }?.contains("has children") == true)
    #expect(failure { s, p in
        edit(&s.root, p.output) { $0.output = nil }
    }?.contains("no display information") == true)
    #expect(failure { s, p in
        edit(&s.root, p.a) { $0.id = -5 }
        edit(&s.root, p.workspace) { $0.focusOrder = $0.focusOrder.map { $0 == p.a ? -5 : $0 } }
    }?.contains("negative id") == true)
    #expect(failure { s, p in
        edit(&s.root, p.b) { $0.percent = .nan }
    }?.contains("percent") == true)
    #expect(failure { s, _ in
        let internalID = s.root.nodes[0].id
        s.root.nodes.removeFirst()
        s.root.focusOrder.removeAll { $0 == internalID }
    }?.contains("__i3") == true)
    #expect(failure { s, p in
        edit(&s.root, p.scratchpad) { $0.name = "scratch" }
    }?.contains("scratchpad workspace") == true)
    #expect(failure { s, _ in s.focused = 9999 }?.contains("focused container") == true)
    #expect(failure { s, _ in s.root.id = 3 }?.contains("not 0") == true)
    #expect(failure { s, _ in s.root.kind = .output }?.contains("not the root") == true)
}
