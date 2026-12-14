import CoreGraphics
import RingModel
import RingRender
import Foundation
import Testing
@testable import RingApp

@Test func sessionIdentityIsStableWhileWindowServerRuns() {
    let first = Session.identity()
    #expect(first != nil)
    #expect(first == Session.identity())
}

@Test func stateFileRoundTripsAndIgnoresGarbage() throws {
    struct Sample: Codable, Equatable { var name: String; var numbers: [Int] }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ring-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = StateFile<Sample>(name: "sample.json", directory: directory)
    #expect(file.load() == nil)
    #expect(file.save(Sample(name: "a", numbers: [1, 2])))
    #expect(file.load() == Sample(name: "a", numbers: [1, 2]))
    try Data("not json".utf8).write(to: file.url)
    #expect(file.load() == nil)
    file.remove()
    #expect(!FileManager.default.fileExists(atPath: file.url.path))
}

@Test func hexColours() {
    #expect(RGBA.hex(0xff8000) == RGBA(red: 1, green: 128.0 / 255, blue: 0, alpha: 1))
}

@Test func focusedTabTitleFallsBackToFocusedInactive() {
    var theme = Theme()
    #expect(theme.colors(for: .focusedTabTitle) == theme.focusedInactive)
    theme.focusedTabTitle = theme.urgent
    #expect(theme.colors(for: .focusedTabTitle) == theme.urgent)
}

/// One output with one workspace holding two windows side by side, the left one focused.
private func twoWindowTree() -> (Tree, RenderResult) {
    let tree = Tree()
    let output = tree.makeCon(.output, layout: .output)
    output.name = "A"
    output.output = OutputInfo(name: "A", uuid: "A", frame: CGRect(x: 0, y: 0, width: 1000, height: 600),
                               visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 600), isPrimary: true, scale: 2)
    output.parent = tree.root
    tree.root.nodes.append(output)
    tree.root.focusOrder.insert(output, at: 0)
    let workspace = tree.makeCon(.workspace, layout: .splith)
    workspace.name = "1"
    workspace.num = 1
    workspace.parent = output
    output.nodes.append(workspace)
    output.focusOrder.append(workspace)
    for (index, id) in [UInt32(11), 12].enumerated() {
        let leaf = tree.makeCon(.con, layout: .splith)
        leaf.window = WindowInfo(id: id, pid: 1, appName: "App", bundleID: "com.example.app", title: "w\(id)",
                                 role: "AXStandardWindow", type: .normal, isResizable: true, hasFullscreenButton: true,
                                 identifier: nil)
        leaf.percent = 0.5
        leaf.borderStyle = index == 0 ? .pixel : .normal
        leaf.borderWidth = 2
        leaf.parent = workspace
        workspace.nodes.append(leaf)
        workspace.focusOrder.append(leaf)
    }
    tree.focused = workspace.nodes[0]
    return (tree, render(tree))
}

@Test func bordersUseChildBorderAndIndicatorColours() throws {
    let (_, result) = twoWindowTree()
    let theme = Theme()
    let drawings = Drawings.borders(result, theme: theme) { _ in 9 }
    let focused = try #require(drawings.first { $0.window == 11 })
    #expect(focused.radius == 9)
    #expect(focused.widths == [2, 2, 2, 2])
    #expect(focused.frame == result.placement(of: 11)?.frame)
    #expect(focused.colors.allSatisfy { $0 == theme.focused.childBorder })
    let other = try #require(drawings.first { $0.window == 12 })
    // Under a title bar the top edge is not drawn.
    #expect(other.widths[0] == 0)
    #expect(other.colors[1] == theme.unfocused.childBorder)
}

@Test func titleBarsAreAnchoredToTheirWindow() throws {
    let (_, result) = twoWindowTree()
    let theme = Theme()
    let bars = Drawings.titleBars(result, theme: theme)
    #expect(bars.count == 1)
    let bar = try #require(bars.first)
    #expect(bar.above == 12)
    #expect(bar.tabs.count == 1)
    #expect(bar.tabs[0].title == "w12")
    #expect(bar.tabs[0].background == theme.unfocused.background)
    #expect(bar.tabs[0].text == theme.unfocused.text)
    #expect(bar.tabs[0].border == theme.unfocused.border)
}
