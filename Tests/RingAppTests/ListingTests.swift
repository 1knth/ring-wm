import Foundation
import Testing
@testable import RingApp

// The tree as GET_TREE reports it: root, outputs, each output's `content` container, workspaces, windows.

private func window(_ id: Int, _ app: String, _ bundle: String, _ title: String, focused: Bool = false,
                    floating: String = "auto_off", fullscreen: Int = 0, marks: [String] = []) -> [String: Any] {
    ["id": 1000 + id, "type": floating.hasSuffix("_on") ? "floating_con" : "con", "name": title, "window": id,
     "focused": focused, "urgent": false, "floating": floating, "fullscreen_mode": fullscreen, "marks": marks,
     "layout": "splith", "app_id": bundle, "pid": 500 + id,
     "window_properties": ["class": app, "instance": bundle, "title": title, "window_role": "AXStandardWindow"],
     "nodes": [[String: Any]](), "floating_nodes": [[String: Any]](), "focus": [Int]()]
}

private func container(_ id: Int, layout: String, _ children: [[String: Any]]) -> [String: Any] {
    ["id": id, "type": "con", "name": NSNull(), "window": NSNull(), "focused": false, "layout": layout,
     "nodes": children, "floating_nodes": [[String: Any]](), "focus": children.compactMap { $0["id"] as? Int }]
}

private func workspace(_ id: Int, _ name: String, num: Int, _ children: [[String: Any]],
                       floating: [[String: Any]] = []) -> [String: Any] {
    ["id": id, "type": "workspace", "name": name, "num": num, "window": NSNull(), "focused": false, "layout": "splith",
     "nodes": children, "floating_nodes": floating, "focus": (children + floating).compactMap { $0["id"] as? Int }]
}

private func output(_ id: Int, _ name: String, shows: Int, _ workspaces: [[String: Any]]) -> [String: Any] {
    let ids = workspaces.compactMap { $0["id"] as? Int }
    let content: [String: Any] = ["id": -id, "type": "con", "name": "content", "window": NSNull(), "focused": false,
                                  "layout": "splith", "nodes": workspaces, "floating_nodes": [[String: Any]](),
                                  "focus": [shows] + ids.filter { $0 != shows }]
    return ["id": id, "type": "output", "name": name, "window": NSNull(), "focused": false, "layout": "output",
            "nodes": [content], "floating_nodes": [[String: Any]](), "focus": [-id]]
}

private let tree: [String: Any] = [
    "id": 1, "type": "root", "name": "root",
    "nodes": [
        output(2, "__i3", shows: 3, [workspace(3, "__i3_scratch", num: -1, [], floating: [
            window(90, "Notes", "com.apple.Notes", "Scratch", floating: "user_on"),
        ])]),
        output(10, "Built-in Retina Display", shows: 12, [
            workspace(11, "1", num: 1, [window(41, "Ghostty", "com.mitchellh.ghostty", "~")]),
            workspace(12, "2", num: 2, [
                window(42, "Safari", "com.apple.Safari", "ring", marks: ["web", "docs"]),
                container(20, layout: "tabbed", [
                    window(43, "Ghostty", "com.mitchellh.ghostty", "vim", focused: true),
                    window(44, "Mail", "com.apple.mail", "Inbox"),
                ]),
            ], floating: [window(45, "Calculator", "com.apple.calculator", "Calculator", floating: "auto_on")]),
        ]),
        output(30, "DELL S3422DWG", shows: 31, [
            workspace(31, "mail", num: -1, [window(46, "Music", "com.apple.Music", "Music", fullscreen: 1)]),
        ]),
    ],
]

private let workspaces: [[String: Any]] = [
    ["id": 11, "num": 1, "name": "1", "visible": false, "focused": false, "urgent": false, "output": "Built-in Retina Display"],
    ["id": 12, "num": 2, "name": "2", "visible": true, "focused": true, "urgent": false, "output": "Built-in Retina Display"],
    ["id": 31, "num": -1, "name": "mail", "visible": true, "focused": false, "urgent": true, "output": "DELL S3422DWG"],
]

@Test func listsWorkspacesInI3Order() throws {
    let all = try Listing.workspaces(arguments: ["--all"], workspaces: workspaces, tree: tree, configured: ["1", "2", "3", "10", "www"])
    // Existing and configured workspaces, numbered ones first by number, then named ones as they come.
    #expect(all == "1\n2\n3\n10\nmail\nwww")
}

@Test func filtersWorkspaces() throws {
    #expect(try Listing.workspaces(arguments: ["--focused"], workspaces: workspaces, tree: tree, configured: ["3"]) == "2")
    #expect(try Listing.workspaces(arguments: ["--visible"], workspaces: workspaces, tree: tree, configured: ["3"]) == "2\nmail")
    #expect(try Listing.workspaces(arguments: ["--output", "dell"], workspaces: workspaces, tree: tree, configured: ["3"]) == "mail")
    #expect(try Listing.workspaces(arguments: ["--empty"], workspaces: workspaces, tree: tree, configured: ["3"]) == "3")
    #expect(try Listing.workspaces(arguments: ["--empty", "no"], workspaces: workspaces, tree: tree, configured: ["3"]) == "1\n2\nmail")
}

@Test func formatsWorkspaceRows() throws {
    let text = try Listing.workspaces(arguments: ["--format", "%{workspace}%{right-padding} %{workspace-number}|%{workspace-is-urgent}|%{output}"],
                                      workspaces: workspaces, tree: tree, configured: [])
    #expect(text == """
        1    1|false|Built-in Retina Display
        2    2|false|Built-in Retina Display
        mail |true|DELL S3422DWG
        """)
}

@Test func listsWindowsWithTheirWorkspace() throws {
    let format = "%{workspace}%{tab}%{app-bundle-id}%{tab}%{app-name}"
    let all = try Listing.windows(arguments: ["--all", "--format", format], tree: tree)
    #expect(all == """
        1\tcom.mitchellh.ghostty\tGhostty
        2\tcom.apple.Safari\tSafari
        2\tcom.mitchellh.ghostty\tGhostty
        2\tcom.apple.mail\tMail
        2\tcom.apple.calculator\tCalculator
        mail\tcom.apple.Music\tMusic
        """)
    #expect(try Listing.windows(arguments: ["--focused", "--format", format], tree: tree) == "2\tcom.mitchellh.ghostty\tGhostty")
}

@Test func filtersWindows() throws {
    let names = ["--format", "%{app-name}"]
    #expect(try Listing.windows(arguments: ["--workspace", "1"] + names, tree: tree) == "Ghostty")
    #expect(try Listing.windows(arguments: ["--workspace", "mail"] + names, tree: tree) == "Music")
    #expect(try Listing.windows(arguments: ["--workspace", "focused"] + names, tree: tree) == "Safari\nGhostty\nMail\nCalculator")
    #expect(try Listing.windows(arguments: ["--workspace", "visible"] + names, tree: tree) == "Safari\nGhostty\nMail\nCalculator\nMusic")
    #expect(try Listing.windows(arguments: ["--workspace", "1", "--workspace", "mail"] + names, tree: tree) == "Ghostty\nMusic")
    #expect(try Listing.windows(arguments: ["--output", "DELL"] + names, tree: tree) == "Music")
    #expect(try Listing.windows(arguments: ["--app-id", "com.mitchellh.ghostty", "--format", "%{window-id}"], tree: tree) == "41\n43")
    #expect(try Listing.windows(arguments: ["--scratchpad"] + names, tree: tree) == "Notes")
}

@Test func windowRowsCarryStateAndLayout() throws {
    let format = "%{window-id} %{window-layout} %{window-is-floating} %{window-is-fullscreen} %{window-is-focused} %{window-marks} %{app-pid} %{con-id}"
    let text = try Listing.windows(arguments: ["--format", format], tree: tree)
    #expect(text == """
        41 splith false false false  541 1041
        42 splith false false false web,docs 542 1042
        43 tabbed false false true  543 1043
        44 tabbed false false false  544 1044
        45 splith true false false  545 1045
        46 splith false true false  546 1046
        """)
}

@Test func defaultWindowTableIsAligned() throws {
    let text = try Listing.windows(arguments: ["--workspace", "2"], tree: tree)
    #expect(text == """
        42 | Safari     | ring
        43 | Ghostty    | vim
        44 | Mail       | Inbox
        45 | Calculator | Calculator
        """)
}

@Test func listsOutputs() throws {
    let outputs: [[String: Any]] = [
        ["name": "__i3", "active": false, "primary": false, "current_workspace": NSNull(), "rect": ["x": 0, "y": 0, "width": 0, "height": 0]],
        ["name": "Built-in Retina Display", "active": true, "primary": true, "current_workspace": "2",
         "rect": ["x": 0, "y": 0, "width": 1512, "height": 982]],
        ["name": "DELL S3422DWG", "active": true, "primary": false, "current_workspace": "mail",
         "rect": ["x": -964, "y": -1440, "width": 3440, "height": 1440]],
    ]
    #expect(try Listing.outputs(arguments: [], outputs: outputs, workspaces: workspaces) == """
        Built-in Retina Display | 2
        DELL S3422DWG           | mail
        """)
    #expect(try Listing.outputs(arguments: ["--focused", "--format", "%{output}"], outputs: outputs, workspaces: workspaces)
        == "Built-in Retina Display")
    #expect(try Listing.outputs(arguments: ["--format", "%{x},%{y} %{width}x%{height} %{output-is-primary}"], outputs: outputs, workspaces: workspaces)
        == "0,0 1512x982 true\n-964,-1440 3440x1440 false")
}

@Test func rejectsBadFormatsAndFlags() {
    #expect(throws: ListingError.self) { try Listing.windows(arguments: ["--format", "%{nope}"], tree: tree) }
    #expect(throws: ListingError.self) { try Listing.windows(arguments: ["--format", "%{window-id"], tree: tree) }
    #expect(throws: ListingError.self) { try Listing.windows(arguments: ["--bogus"], tree: tree) }
    #expect(throws: ListingError.self) { try Listing.windows(arguments: ["--workspace"], tree: tree) }
    #expect(throws: ListingError.self) {
        try Listing.workspaces(arguments: ["--empty", "maybe"], workspaces: workspaces, tree: tree, configured: [])
    }
}

@Test func worksOnParsedJSON() throws {
    // The same data after a trip through JSON, as the command-line client receives it.
    let data = try JSONSerialization.data(withJSONObject: tree)
    let parsed = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(try Listing.windows(arguments: ["--focused", "--format", "%{window-id}|%{workspace}|%{window-title}"], tree: parsed)
        == "43|2|vim")
    let list = try #require(try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: workspaces)) as? [[String: Any]])
    #expect(try Listing.workspaces(arguments: ["--focused"], workspaces: list, tree: parsed, configured: []) == "2")
}
