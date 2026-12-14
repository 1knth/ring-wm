import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingRender

// i3's title_format placeholders, con_get_tree_representation and marks in title bars.

@Test func expandReplacesEachPlaceholderOnce() {
    func expand(_ format: String, title: String = "Page") -> String {
        Titles.expand(format, title: title, windowClass: "Safari", instance: "com.apple.Safari", machine: "mac")
    }
    #expect(expand("%title") == "Page")
    #expect(expand("[%class] %title (%instance) @%machine") == "[Safari] Page (com.apple.Safari) @mac")
    #expect(expand("100% %title") == "100% Page")
    #expect(expand("%%title") == "%Page")
    #expect(expand("%titles") == "Pages")
    // Placeholders are case sensitive, and unknown ones stay as they are.
    #expect(expand("%Title %foo %") == "%Title %foo %")
    // Text a placeholder brings in is not expanded again.
    #expect(expand("%title", title: "%class") == "%class")
    #expect(expand("") == "")
    #expect(Titles.expand("%machine", title: "", windowClass: "", instance: "") == "")
}

@Test func windowTitleUsesItsTitleFormat() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("Safari", in: workspace, title: "Start Page")
    #expect(Titles.text(for: a) == "Start Page")
    a.titleFormat = "%class: %title <%instance>"
    #expect(Titles.text(for: a) == "Safari: Start Page <com.example.safari>")
}

@Test func splitContainerTitleIsItsTreeRepresentation() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let row = fixture.container(.splith, in: workspace)
    fixture.window("Safari", in: row)
    let column = fixture.container(.splitv, in: row)
    fixture.window("Terminal", in: column)
    fixture.window("Notes", in: column)

    #expect(Titles.text(for: row) == "H[Safari V[Terminal Notes]]")
    row.titleFormat = "<%title> %class/%instance"
    #expect(Titles.text(for: row) == "<H[Safari V[Terminal Notes]]> i3-frame/i3-frame")
}

@Test func treeRepresentationNamesEveryLayout() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    fixture.window("Mail", in: tabs)
    let stack = fixture.container(.stacked, in: tabs)
    fixture.window("Music", in: stack)
    let nameless = fixture.window("", in: stack)
    let empty = fixture.container(.splitv, in: workspace)

    #expect(Titles.representation(of: tabs) == "T[Mail S[Music noinstance]]")
    #expect(Titles.representation(of: nameless) == "noinstance")
    #expect(Titles.representation(of: empty) == "nowin")
    #expect(Titles.representation(of: workspace) == "H[T[Mail S[Music noinstance]] nowin]")
}

@Test func titleBarsShowFormattedTitlesAndVisibleMarks() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("Safari", in: tabs, title: "Docs")
    a.titleFormat = "%class - %title"
    a.marks = ["one", "_hidden", "two"]
    let b = fixture.window("Terminal", in: workspace, title: "zsh", border: .normal)
    b.marks = ["_only"]
    let result = fixture.render()

    let tab = try! #require(result.titleBar(of: tabs.id)?.tabs.first)
    #expect(tab.title == "Safari - Docs")
    #expect(tab.marks == ["one", "two"])
    #expect(result.titleBar(of: b.id)?.tabs.first?.title == "zsh")
    #expect(result.titleBar(of: b.id)?.tabs.first?.marks == [])
}

@Test func marksAreLeftOutWhenShowMarksIsOff() {
    let fixture = Fixture { $0.showMarks = false }
    let a = fixture.window("A", in: fixture.singleWorkspace(), border: .normal)
    a.marks = ["one"]
    let result = fixture.render()
    #expect(result.titleBar(of: a.id)?.tabs.first?.marks == [])
    #expect(Titles.visibleMarks(of: a) == ["one"])
}
