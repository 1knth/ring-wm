import RingModel
import Testing
@testable import RingLang

private func regex(_ source: String) -> CriteriaValue<CriteriaRegex> {
    .value(try! CriteriaRegex(source))
}

@Test func everyCriteriaKeyParses() throws {
    let criteria = try Criteria.parse("""
        [class="^Firefox$" instance="org.mozilla" title="(?i)inbox" window_role="AXDialog" window_type=dialog \
        machine="host" id=12 con_id=5 con_mark="m.*" workspace="^1" urgent=latest tiling_from=user \
        app_id="com\\.apple\\..*" pid=42 all]
        """)
    #expect(criteria.criteria == [
        .class(regex("^Firefox$")), .instance(regex("org.mozilla")), .title(regex("(?i)inbox")),
        .windowRole(regex("AXDialog")), .windowType(.value(.dialog)), .machine(regex("host")), .id(12),
        .conID(.value(5)), .conMark(try CriteriaRegex("m.*")), .workspace(regex("^1")), .urgent(.latest),
        .windowMode(.tilingFrom(.user)), .appID(regex("com\\.apple\\..*")), .pid(42), .all,
    ])
}

@Test func criteriaFlagsAndWindowModesShareASlot() throws {
    #expect(try Criteria.parse("[floating]").criteria == [.windowMode(.floating)])
    #expect(try Criteria.parse("[tiling]").criteria == [.windowMode(.tiling)])
    #expect(try Criteria.parse("[floating_from=auto]").criteria == [.windowMode(.floatingFrom(.auto))])
    #expect(try Criteria.parse("[floating tiling_from=auto]").criteria == [.windowMode(.tilingFrom(.auto))])
    // A later value for the same key replaces the earlier one, as in i3.
    #expect(try Criteria.parse("[class=a class=b]").criteria == [.class(regex("b"))])
    #expect(try Criteria.parse("[ class = \"a\" ]").criteria == [.class(regex("a"))])
}

@Test func focusedValuesParse() throws {
    let criteria = try Criteria.parse("""
        [class=__focused__ instance=__focused__ app_id=__focused__ title=__focused__ window_role=__focused__ \
        window_type=__focused__ machine=__focused__ workspace=__focused__ con_id=__focused__]
        """)
    #expect(criteria.criteria == [
        .class(.focused), .instance(.focused), .appID(.focused), .title(.focused), .windowRole(.focused),
        .windowType(.focused), .machine(.focused), .workspace(.focused), .conID(.focused),
    ])
}

@Test func criteriaValuesAreValidated() {
    let cases: [(String, String)] = [
        ("[window_type=window]", "unknown window_type value \"window\""),
        ("[con_id=abc]", "invalid con_id value \"abc\""),
        ("[id=-1]", "invalid id value \"-1\""),
        ("[pid=abc]", "invalid pid value \"abc\""),
        ("[urgent=sometimes]", "unknown urgent value \"sometimes\""),
        ("[floating_from=robot]", "invalid floating_from value \"robot\""),
        ("[tiling_from=robot]", "invalid tiling_from value \"robot\""),
        ("[title=\"[unclosed\"]", "Invalid regular expression \"[unclosed\""),
        ("[con_mark=\"(\"]", "Invalid regular expression \"(\""),
    ]
    for (input, prefix) in cases {
        do {
            _ = try Criteria.parse(input)
            Issue.record("\(input) parsed")
        } catch {
            #expect(error.message.hasPrefix(prefix), "\(input): \(error.message)")
            #expect(error.position == input.firstIndex(of: "=").map { input.distance(from: input.startIndex, to: $0) + 1 })
        }
    }
}

@Test func urgentSynonyms() throws {
    for word in ["latest", "newest", "recent", "last", "LATEST"] {
        #expect(try Criteria.parse("[urgent=\(word)]").criteria == [.urgent(.latest)])
    }
    for word in ["oldest", "first"] {
        #expect(try Criteria.parse("[urgent=\(word)]").criteria == [.urgent(.oldest)])
    }
    #expect(try Criteria.parse("[con_id=0x10 id=0x20]").criteria == [.conID(.value(16)), .id(32)])
}

@Test func criteriaPrintAndRoundTrip() throws {
    let inputs = [
        "[class=\"^Firefox$\" floating]",
        "[title=\"a \\\"quoted\\\" \\\\d+\" window_type=popup_menu urgent=oldest]",
        "[con_id=__focused__ con_mark=\"x\" workspace=__focused__ floating_from=user pid=7 id=99 all]",
        "[]",
    ]
    for input in inputs {
        let criteria = try Criteria.parse(input)
        #expect(criteria.description == input)
        #expect(try Criteria.parse(criteria.description) == criteria)
    }
}

// MARK: - Matching

private let firefox = MatchCandidate(conID: 1, windowID: 101, appName: "Firefox", bundleID: "org.mozilla.firefox",
                                     title: "Inbox — Mail", role: "AXStandardWindow", windowType: .normal,
                                     machine: "mac", pid: 500, marks: ["web"], workspace: "1: www",
                                     floating: .autoOff)
private let dialog = MatchCandidate(conID: 2, windowID: 102, appName: "Firefox", bundleID: "org.mozilla.firefox",
                                    title: "Save As", role: "AXDialog", windowType: .dialog, machine: "mac", pid: 500,
                                    workspace: "1: www", floating: .autoOn)
private let terminal = MatchCandidate(conID: 3, windowID: 103, appName: "Terminal", bundleID: "com.apple.Terminal",
                                      title: "zsh", windowType: .normal, machine: "mac", pid: 600, workspace: "2",
                                      floating: .userOn, urgentSince: 10)
private let split = MatchCandidate(conID: 4, marks: ["box"], workspace: "2")

private func matching(_ criteria: String, focused: MatchCandidate? = firefox,
                      in candidates: [MatchCandidate] = [firefox, dialog, terminal, split]) -> [ConID] {
    (try! Criteria.parse(criteria)).filter(candidates, focused: focused).map(\.conID)
}

@Test func matchesWindowProperties() {
    #expect(matching("[class=\"^Firefox$\"]") == [1, 2])
    #expect(matching("[class=\"^firefox$\"]") == [])
    #expect(matching("[class=\"(?i)^firefox$\"]") == [1, 2])
    #expect(matching("[instance=\"mozilla\"]") == [1, 2])
    #expect(matching("[app_id=\"^com\\.apple\\.\"]") == [3])
    #expect(matching("[title=\"Inbox\"]") == [1])
    #expect(matching("[window_role=\"AXDialog\"]") == [2])
    #expect(matching("[window_type=dialog]") == [2])
    #expect(matching("[window_type=normal]") == [1, 3])
    #expect(matching("[machine=\"^mac$\"]") == [1, 2, 3])
    #expect(matching("[id=103]") == [3])
    #expect(matching("[pid=500]") == [1, 2])
    #expect(matching("[workspace=\"^1\"]") == [1, 2])
    #expect(matching("[class=Firefox title=Save]") == [2])
    #expect(matching("[all]") == [1, 2, 3])
}

@Test func matchesFloatingStates() {
    #expect(matching("[floating]") == [2, 3])
    #expect(matching("[tiling]") == [1])
    #expect(matching("[floating_from=auto]") == [2])
    #expect(matching("[floating_from=user]") == [3])
    #expect(matching("[tiling_from=auto]") == [1])
    #expect(matching("[tiling_from=user]") == [])
}

@Test func matchesFocusedValues() {
    #expect(matching("[class=__focused__]") == [1, 2])
    #expect(matching("[title=__focused__]") == [1])
    #expect(matching("[workspace=__focused__]") == [1, 2])
    #expect(matching("[workspace=__focused__]", focused: terminal) == [3])
    #expect(matching("[con_id=__focused__]") == [1])
    #expect(matching("[window_type=__focused__]", focused: dialog) == [2])
    #expect(matching("[app_id=__focused__]", focused: terminal) == [3])
    #expect(matching("[class=__focused__]", focused: nil) == [])
    // A focused split container has no class to compare.
    #expect(matching("[class=__focused__]", focused: split) == [])
}

@Test func containersWithoutWindowsMatchOnlyByIDOrMark() {
    #expect(matching("[con_mark=\"^box$\"]") == [4])
    #expect(matching("[con_mark=\"web|box\"]") == [1, 4])
    #expect(matching("[con_id=4]") == [4])
    // Window criteria are not looked at for a container without a window, as in i3.
    #expect(matching("[con_mark=box class=Firefox]") == [4])
    // Without con_id or con_mark, a container without a window never matches.
    #expect(matching("[workspace=\"2\"]") == [3])
    let unmarked = MatchCandidate(conID: 9, workspace: "2")
    #expect(matching("[con_mark=box]", in: [unmarked]) == [])
}

@Test func urgentPicksNewestOrOldestOfAll() {
    let first = MatchCandidate(conID: 10, windowID: 1, appName: "A", urgentSince: 5)
    let second = MatchCandidate(conID: 11, windowID: 2, appName: "B", urgentSince: 9)
    let tie = MatchCandidate(conID: 12, windowID: 3, appName: "B", urgentSince: 9)
    let calm = MatchCandidate(conID: 13, windowID: 4, appName: "A")
    let all = [first, second, tie, calm]
    #expect(matching("[urgent=latest]", in: all) == [11, 12])
    #expect(matching("[urgent=oldest]", in: all) == [10])
    // The newest urgent window overall is B's, so A's criteria find nothing.
    #expect(matching("[urgent=latest class=A]", in: all) == [])
    #expect(matching("[urgent=oldest class=A]", in: all) == [10])
    #expect(matching("[urgent=latest]", in: [calm]) == [])
    let criteria = try! Criteria.parse("[urgent=latest]")
    #expect(criteria.matches(first, focused: nil))
    #expect(!criteria.matches(calm, focused: nil))
}

@Test func candidateFromWindowInfo() {
    let info = WindowInfo(id: 7, pid: 70, appName: "Notes", bundleID: "com.apple.Notes", title: "Shopping",
                          role: "AXStandardWindow", type: .normal)
    let candidate = MatchCandidate(conID: 3, window: info, machine: "mac", marks: ["n"], workspace: "4")
    #expect(candidate.windowID == 7 && candidate.pid == 70 && candidate.appName == "Notes")
    #expect(candidate.bundleID == "com.apple.Notes" && candidate.title == "Shopping" && candidate.hasWindow)
    #expect((try! Criteria.parse("[app_id=\"Notes$\" con_mark=n]")).matches(candidate, focused: nil))
}
