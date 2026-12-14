import AppKit
import Testing
@testable import RingOverlay

/// Every character is one point wide.
private func characters(_ text: String) -> CGFloat {
    CGFloat(text.count)
}

@Test func textThatFitsIsNotTruncated() {
    #expect(TitleText.truncate("Hello World", toWidth: 11, measure: characters) == "Hello World")
    #expect(TitleText.truncate("Hello World", toWidth: 200, measure: characters) == "Hello World")
}

@Test func truncationKeepsTheLongestPrefixThatFitsWithAnEllipsis() {
    #expect(TitleText.truncate("Hello World", toWidth: 10, measure: characters) == "Hello Wor…")
    #expect(TitleText.truncate("Hello World", toWidth: 9, measure: characters) == "Hello Wo…")
    #expect(TitleText.truncate("Hello World", toWidth: 6, measure: characters) == "Hello…")
    // Whitespace before the ellipsis is dropped.
    #expect(TitleText.truncate("Hello World", toWidth: 7, measure: characters) == "Hello…")
    #expect(TitleText.truncate("Hello World", toWidth: 1, measure: characters) == "…")
}

@Test func truncationGivesNothingWhenNotEvenTheEllipsisFits() {
    #expect(TitleText.truncate("Hello", toWidth: 0.5, measure: characters) == "")
    #expect(TitleText.truncate("Hello", toWidth: 0, measure: characters) == "")
    #expect(TitleText.truncate("Hello", toWidth: -3, measure: characters) == "")
    #expect(TitleText.truncate("Hello", toWidth: .nan, measure: characters) == "")
    #expect(TitleText.truncate("", toWidth: 10, measure: characters) == "")
}

@Test func truncationNeverSplitsACharacter() {
    let family = "👩‍👩‍👧‍👦"
    #expect(TitleText.truncate("\(family)\(family) home", toWidth: 2, measure: characters) == "\(family)…")
    #expect(TitleText.truncate("e\u{301}e\u{301}e\u{301}", toWidth: 2, measure: characters) == "e\u{301}…")
}

@MainActor
@Test func truncationWithARealFontFitsTheWidth() {
    prepareAppKit()
    let renderer = TabRenderer(font: NSFont.systemFont(ofSize: 11), style: TitleBarStyle(), scale: 2)
    let title = "Safari — a page title long enough to be cut off at the end of the tab"
    let full = renderer.measure(title)
    #expect(full > 150)
    let truncated = TitleText.truncate(title, toWidth: 80, measure: renderer.measure)
    #expect(truncated.hasSuffix("…"))
    #expect(truncated.count > 3)
    #expect(renderer.measure(truncated) <= 80)
    #expect(title.hasPrefix(String(truncated.dropLast())))
    // One more character would not have fitted.
    let next = String(title.prefix(truncated.count)) + "…"
    #expect(renderer.measure(next) > 80 || next.dropLast().last?.isWhitespace == true)
}

@Test func marksAreBracketedAndHiddenMarksLeftOut() {
    #expect(TitleText.marksLabel(["a", "_b", "c", ""]) == "[a][c]")
    #expect(TitleText.marksLabel(["_only"]) == "")
    #expect(TitleText.marksLabel([]) == "")
    #expect(TitleText.marksLabel(["two\nlines"]) == "[two lines]")
}

@Test func titlesAreDrawnOnOneLine() {
    #expect(TitleText.singleLine("a\nb\tc\r\nd") == "a b c d")
    #expect(TitleText.singleLine("plain") == "plain")
}

@Test func leftAlignedTitlePutsMarksAtTheRightAndTruncatesTheTitleFirst() {
    let layout = TitleText.layout(title: "abcdefghijklmnopqrstuvwxyz", marks: ["m"], alignment: .left, width: 30, gap: 2, measure: characters)
    #expect(layout.marks == TitleText.Run(text: "[m]", x: 27, width: 3))
    #expect(layout.title == TitleText.Run(text: "abcdefghijklmnopqrstuvwx…", x: 0, width: 25))
}

@Test func rightAlignedTitlePutsMarksAtTheLeft() {
    let layout = TitleText.layout(title: "abc", marks: ["m"], alignment: .right, width: 30, gap: 2, measure: characters)
    #expect(layout.marks == TitleText.Run(text: "[m]", x: 0, width: 3))
    #expect(layout.title == TitleText.Run(text: "abc", x: 27, width: 3))
}

@Test func centredTitleIsCentredInTheSpaceTheMarksLeave() {
    let plain = TitleText.layout(title: "abcd", marks: [], alignment: .center, width: 20, gap: 2, measure: characters)
    #expect(plain.title == TitleText.Run(text: "abcd", x: 8, width: 4))
    #expect(plain.marks == nil)
    let marked = TitleText.layout(title: "abcd", marks: ["xy"], alignment: .center, width: 20, gap: 2, measure: characters)
    #expect(marked.marks == TitleText.Run(text: "[xy]", x: 16, width: 4))
    #expect(marked.title == TitleText.Run(text: "abcd", x: 5, width: 4))
}

@Test func marksTooLongForTheTabAreTruncatedAndTheTitleDropped() {
    let layout = TitleText.layout(title: "title", marks: ["longmark"], alignment: .left, width: 5, gap: 2, measure: characters)
    #expect(layout.marks == TitleText.Run(text: "[lon…", x: 0, width: 5))
    #expect(layout.title == nil)
}

@Test func noWidthMeansNoText() {
    #expect(TitleText.layout(title: "abc", marks: ["m"], alignment: .left, width: 0, gap: 2, measure: characters) == TitleText.Layout())
    #expect(TitleText.layout(title: "abc", marks: [], alignment: .left, width: -5, gap: 2, measure: characters) == TitleText.Layout())
    #expect(TitleText.layout(title: "abc", marks: [], alignment: .left, width: .infinity, gap: 2, measure: characters) == TitleText.Layout())
}

@MainActor
@Test func fontsResolveFromFamilyNames() {
    prepareAppKit()
    #expect(TitleFont.system.resolve() == NSFont.systemFont(ofSize: 11))
    #expect(TitleFont(family: "monospace", size: 8).resolve().isFixedPitch)
    #expect(TitleFont(family: "monospace", size: 8).resolve().pointSize == 8)
    #expect(TitleFont(family: "Menlo", size: 12).resolve().familyName == "Menlo")
    #expect(TitleFont(family: "No Such Family Anywhere", size: 12).resolve() == NSFont.systemFont(ofSize: 12))
    #expect(TitleFont(family: nil, size: -4).resolve().pointSize == 11)
    #expect(TitleFont(family: "serif", size: 10).resolve().pointSize == 10)
}
