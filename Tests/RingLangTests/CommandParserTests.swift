import RingModel
import Testing
@testable import RingLang

/// The single command a line parses to, or nil.
private func command(_ text: String) -> Command? {
    guard let list = try? CommandParser.parse(text), list.commands.count == 1 else { return nil }
    return list.commands[0]
}

/// The parse error for a line, or nil when it parses.
private func failure(_ text: String) -> CommandParseError? {
    do {
        _ = try CommandParser.parse(text)
        return nil
    } catch {
        return error
    }
}

/// Every accepted form and what it parses to. The round-trip tests reuse the table.
let acceptedCommands: [(String, Command)] = [
    // exec
    ("exec foo bar", .exec("foo bar", noStartupID: false)),
    ("exec --no-startup-id foo", .exec("foo", noStartupID: true)),
    ("exec \"foo, bar; baz\"", .exec("foo, bar; baz", noStartupID: false)),
    ("exec echo \\\"hi\\\"", .exec("echo \"hi\"", noStartupID: false)),
    ("exec \"open -a \\\"Visual Studio Code\\\"\"", .exec("open -a \"Visual Studio Code\"", noStartupID: false)),
    // split
    ("split v", .split(.vertical)), ("split vertical", .split(.vertical)),
    ("split h", .split(.horizontal)), ("split horizontal", .split(.horizontal)),
    ("split t", .split(.toggle)), ("split toggle", .split(.toggle)),
    // layout
    ("layout default", .layout(.default)), ("layout stacked", .layout(.stacked)),
    ("layout stacking", .layout(.stacked)), ("layout tabbed", .layout(.tabbed)),
    ("layout accordion", .layout(.accordion)),
    ("layout splitv", .layout(.splitv)), ("layout splith", .layout(.splith)),
    ("layout toggle", .layoutToggle(.default)), ("layout toggle default", .layoutToggle(.default)),
    ("layout toggle split", .layoutToggle(.split)), ("layout toggle all", .layoutToggle(.all)),
    ("layout toggle splitv tabbed stacking", .layoutToggle(.cycle([.splitv, .tabbed, .stacked]))),
    ("layout toggle tabbed split", .layoutToggle(.cycle([.tabbed, .split]))),
    ("layout toggle accordion split", .layoutToggle(.cycle([.accordion, .split]))),
    ("layout toggle accordion tabbed", .layoutToggle(.cycle([.accordion, .tabbed]))),
    ("layout toggle splith", .layoutToggle(.cycle([.splith]))),
    // focus
    ("focus left", .focus(.direction(.left))), ("focus right", .focus(.direction(.right))),
    ("focus up", .focus(.direction(.up))), ("focus down", .focus(.direction(.down))),
    ("focus parent", .focus(.parent)), ("focus child", .focus(.child)),
    ("focus floating", .focus(.floating)), ("focus tiling", .focus(.tiling)),
    ("focus mode_toggle", .focus(.modeToggle)),
    ("focus next", .focus(.next)), ("focus prev", .focus(.prev)),
    ("focus next sibling", .focus(.nextSibling)), ("focus prev sibling", .focus(.prevSibling)),
    ("focus output left", .focus(.output([.direction(.left)]))),
    ("focus output HDMI-1 DP-1 primary nonprimary current next prev",
     .focus(.output([.name("HDMI-1"), .name("DP-1"), .primary, .nonprimary, .current, .next, .prev]))),
    ("focus output \"Built-in Retina Display\"", .focus(.output([.name("Built-in Retina Display")]))),
    ("focus", .focus(.matched)),
    // move direction
    ("move left", .moveDirection(.left, nil)),
    ("move right 20", .moveDirection(.right, MoveAmount(20))),
    ("move up 20 px", .moveDirection(.up, MoveAmount(20, .px))),
    ("move down 5 ppt", .moveDirection(.down, MoveAmount(5, .ppt))),
    ("move left -10px", .moveDirection(.left, MoveAmount(-10))),
    // move to workspace
    ("move container to workspace 3", .moveToWorkspace(.name("3"), noAutoBackAndForth: false)),
    ("move window to workspace 3: mail", .moveToWorkspace(.name("3: mail"), noAutoBackAndForth: false)),
    ("move to workspace number 3", .moveToWorkspace(.number("3"), noAutoBackAndForth: false)),
    ("move workspace number 3: mail", .moveToWorkspace(.number("3: mail"), noAutoBackAndForth: false)),
    ("move container to workspace next", .moveToWorkspace(.next, noAutoBackAndForth: false)),
    ("move container to workspace prev", .moveToWorkspace(.prev, noAutoBackAndForth: false)),
    ("move container to workspace next_on_output", .moveToWorkspace(.nextOnOutput, noAutoBackAndForth: false)),
    ("move container to workspace prev_on_output", .moveToWorkspace(.prevOnOutput, noAutoBackAndForth: false)),
    ("move container to workspace current", .moveToWorkspace(.current, noAutoBackAndForth: false)),
    ("move container to workspace back_and_forth", .moveToWorkspace(.backAndForth, noAutoBackAndForth: false)),
    ("move --no-auto-back-and-forth container to workspace 1", .moveToWorkspace(.name("1"), noAutoBackAndForth: true)),
    ("move container --no-auto-back-and-forth to workspace number 1",
     .moveToWorkspace(.number("1"), noAutoBackAndForth: true)),
    ("move container to workspace \"next\"", .moveToWorkspace(.name("next"), noAutoBackAndForth: false)),
    // i3's `'to '` literal needs the space: without one, "to" is a workspace name.
    ("move workspace to", .moveToWorkspace(.name("to"), noAutoBackAndForth: false)),
    // move to output, mark, scratchpad
    ("move container to output left", .moveToOutput([.direction(.left)])),
    ("move window to output HDMI-1 DP-2", .moveToOutput([.name("HDMI-1"), .name("DP-2")])),
    ("move output primary", .moveToOutput([.primary])),
    ("move workspace to output right", .moveWorkspaceToOutput([.direction(.right)])),
    ("move workspace to right", .moveWorkspaceToOutput([.direction(.right)])),
    ("move workspace to output next HDMI-1", .moveWorkspaceToOutput([.next, .name("HDMI-1")])),
    ("move container to mark foo", .moveToMark("foo")),
    ("move window to mark \"my mark\"", .moveToMark("my mark")),
    ("move scratchpad", .moveToScratchpad),
    ("move container to scratchpad", .moveToScratchpad),
    // move position
    ("move position center", .movePosition(.center(absolute: false))),
    ("move absolute position center", .movePosition(.center(absolute: true))),
    ("move position mouse", .movePosition(.mouse)),
    ("move position cursor", .movePosition(.mouse)),
    ("move window to position pointer", .movePosition(.mouse)),
    ("move position 10 px 20 px", .movePosition(.coordinates(x: MoveAmount(10), y: MoveAmount(20), absolute: false))),
    ("move absolute position 10 20", .movePosition(.coordinates(x: MoveAmount(10), y: MoveAmount(20), absolute: true))),
    ("move position 50 ppt 25 ppt",
     .movePosition(.coordinates(x: MoveAmount(50, .ppt), y: MoveAmount(25, .ppt), absolute: false))),
    // scratchpad
    ("scratchpad show", .scratchpadShow),
    // workspace
    ("workspace 1", .workspace(.name("1"), noAutoBackAndForth: false)),
    ("workspace 1: mail", .workspace(.name("1: mail"), noAutoBackAndForth: false)),
    ("workspace \"next\"", .workspace(.name("next"), noAutoBackAndForth: false)),
    ("workspace next", .workspace(.next, noAutoBackAndForth: false)),
    ("workspace prev", .workspace(.prev, noAutoBackAndForth: false)),
    ("workspace next_on_output", .workspace(.nextOnOutput, noAutoBackAndForth: false)),
    ("workspace prev_on_output", .workspace(.prevOnOutput, noAutoBackAndForth: false)),
    ("workspace back_and_forth", .workspace(.backAndForth, noAutoBackAndForth: false)),
    ("workspace number 3", .workspace(.number("3"), noAutoBackAndForth: false)),
    ("workspace number 3: mail", .workspace(.number("3: mail"), noAutoBackAndForth: false)),
    ("workspace --no-auto-back-and-forth 2", .workspace(.name("2"), noAutoBackAndForth: true)),
    ("workspace --no-auto-back-and-forth number 2", .workspace(.number("2"), noAutoBackAndForth: true)),
    ("workspace current", .workspace(.name("current"), noAutoBackAndForth: false)),
    // rename
    ("rename workspace to new", .renameWorkspace(from: nil, to: "new")),
    ("rename workspace to 1: www", .renameWorkspace(from: nil, to: "1: www")),
    ("rename workspace old to new", .renameWorkspace(from: "old", to: "new")),
    ("rename workspace \"1: a\" to \"2: b\"", .renameWorkspace(from: "1: a", to: "2: b")),
    ("rename workspace to to foo", .renameWorkspace(from: "to", to: "foo")),
    ("rename workspace to to", .renameWorkspace(from: nil, to: "to")),
    // resize
    ("resize grow width", .resize(.grow, .width, nil)),
    ("resize shrink height 10 px", .resize(.shrink, .height, ResizeAmount(px: 10))),
    ("resize grow left 10 px or 5 ppt", .resize(.grow, .left, ResizeAmount(px: 10, ppt: 5))),
    ("resize grow up 10 or 5", .resize(.grow, .up, ResizeAmount(px: 10, ppt: 5))),
    ("resize shrink right 20", .resize(.shrink, .right, ResizeAmount(px: 20))),
    ("resize grow down 3 px px", .resize(.grow, .down, ResizeAmount(px: 3))),
    ("resize set 640 480", .resizeSet(width: MoveAmount(640), height: MoveAmount(480))),
    ("resize set width 640 px height 480 px", .resizeSet(width: MoveAmount(640), height: MoveAmount(480))),
    ("resize set 50 ppt 40 ppt", .resizeSet(width: MoveAmount(50, .ppt), height: MoveAmount(40, .ppt))),
    ("resize set height 300", .resizeSet(width: nil, height: MoveAmount(300))),
    ("resize set width 640", .resizeSet(width: MoveAmount(640), height: nil)),
    ("resize set 50 ppt height 30 ppt", .resizeSet(width: MoveAmount(50, .ppt), height: MoveAmount(30, .ppt))),
    // floating, fullscreen, sticky
    ("floating enable", .floating(.enable)), ("floating disable", .floating(.disable)),
    ("floating toggle", .floating(.toggle)),
    ("fullscreen", .fullscreen(.toggle, global: false)),
    ("fullscreen enable", .fullscreen(.enable, global: false)),
    ("fullscreen disable", .fullscreen(.disable, global: false)),
    ("fullscreen toggle", .fullscreen(.toggle, global: false)),
    ("fullscreen global", .fullscreen(.toggle, global: true)),
    ("fullscreen enable global", .fullscreen(.enable, global: true)),
    ("fullscreen toggle global", .fullscreen(.toggle, global: true)),
    ("sticky enable", .sticky(.enable)), ("sticky disable", .sticky(.disable)), ("sticky toggle", .sticky(.toggle)),
    // border
    ("border normal", .border(.normal, width: nil)), ("border normal 3", .border(.normal, width: 3)),
    ("border pixel", .border(.pixel, width: nil)), ("border pixel 1", .border(.pixel, width: 1)),
    ("border none", .border(.none, width: nil)), ("border toggle", .border(.toggle, width: nil)),
    ("border toggle 2", .border(.toggle, width: 2)), ("border 1pixel", .border(.pixel, width: 1)),
    // kill
    ("kill", .kill(.window)), ("kill window", .kill(.window)), ("kill client", .kill(.client)),
    // marks
    ("mark foo", .mark("foo", mode: .replace, toggle: false)),
    ("mark --add foo", .mark("foo", mode: .add, toggle: false)),
    ("mark --replace foo", .mark("foo", mode: .replace, toggle: false)),
    ("mark --toggle foo", .mark("foo", mode: .replace, toggle: true)),
    ("mark --add --toggle a b", .mark("a b", mode: .add, toggle: true)),
    ("unmark", .unmark(nil)), ("unmark foo", .unmark("foo")),
    // modes and the rest
    ("mode resize", .mode("resize")), ("mode \"resize mode\"", .mode("resize mode")),
    ("mode default", .mode("default")),
    ("reload", .reload), ("restart", .restart), ("exit", .exit), ("open", .open),
    ("swap container with id 123", .swap(.windowID(123))),
    ("swap container with id 0x1a", .swap(.windowID(26))),
    ("swap container with con_id 5", .swap(.conID(5))),
    ("swap container with mark foo", .swap(.mark("foo"))),
    ("swap with mark foo", .swap(.mark("foo"))),
    ("swap mark foo", .swap(.mark("foo"))),
    ("gaps inner current set 10", .gaps(.inner, .current, .set, 10)),
    ("gaps outer all plus 5", .gaps(.outer, .all, .plus, 5)),
    ("gaps horizontal current minus 2", .gaps(.horizontal, .current, .minus, 2)),
    ("gaps vertical all set 0", .gaps(.vertical, .all, .set, 0)),
    ("gaps top all toggle 4px", .gaps(.top, .all, .toggle, 4)),
    ("gaps right current set 1", .gaps(.right, .current, .set, 1)),
    ("gaps bottom current set 1", .gaps(.bottom, .current, .set, 1)),
    ("gaps left current set 1", .gaps(.left, .current, .set, 1)),
    ("reserve top 0 bottom 30", .reserve(Gaps(bottom: 30))),
    ("reserve left 1 right 2", .reserve(Gaps(right: 2, left: 1))),
    ("reserve", .reserve(.zero)),
    ("title_format %title", .titleFormat("%title")),
    ("title_format \"<b>%class</b>: %title\"", .titleFormat("<b>%class</b>: %title")),
    ("title_window_icon on", .titleWindowIcon(.on)), ("title_window_icon yes", .titleWindowIcon(.on)),
    ("title_window_icon off", .titleWindowIcon(.off)), ("title_window_icon no", .titleWindowIcon(.off)),
    ("title_window_icon toggle", .titleWindowIcon(.toggle)),
    ("title_window_icon padding 3 px", .titleWindowIcon(.padding(3))),
    ("title_window_icon padding 3", .titleWindowIcon(.padding(3))),
    ("bar mode dock", .barMode(.dock, barID: nil)),
    ("bar mode hide bar-0", .barMode(.hide, barID: "bar-0")),
    ("bar mode invisible", .barMode(.invisible, barID: nil)),
    ("bar mode toggle", .barMode(.toggle, barID: nil)),
    ("bar hidden_state hide", .barHiddenState(.hide, barID: nil)),
    ("bar hidden_state show", .barHiddenState(.show, barID: nil)),
    ("bar hidden_state toggle bar-1", .barHiddenState(.toggle, barID: "bar-1")),
    ("nop", .nop(nil)), ("nop some comment", .nop("some comment")),
    ("append_layout ~/layout.json", .appendLayout("~/layout.json")),
    ("shmlog 26214400", .shmlog(.size(26_214_400))), ("shmlog 0x1000", .shmlog(.size(4096))),
    ("shmlog toggle", .shmlog(.toggle)), ("shmlog on", .shmlog(.on)), ("shmlog off", .shmlog(.off)),
    ("debuglog toggle", .debuglog(.toggle)), ("debuglog on", .debuglog(.on)), ("debuglog off", .debuglog(.off)),
    // case and blanks
    ("WORKSPACE 1", .workspace(.name("1"), noAutoBackAndForth: false)),
    ("Focus Left", .focus(.direction(.left))),
    // agent
    ("agent launch Calculator", .agent(.launch("Calculator", arguments: []))),
    ("agent launch /Applications/Visual Studio Code.app",
     .agent(.launch("/Applications/Visual Studio Code.app", arguments: []))),
    ("agent launch Brave Browser -- --user-data-dir=/tmp/p https://example.com",
     .agent(.launch("Brave Browser", arguments: ["--user-data-dir=/tmp/p", "https://example.com"]))),
    ("agent launch \"Storm -- --disable-features=A,B\"", .agent(.launch("Storm", arguments: ["--disable-features=A,B"]))),
    ("agent shot /tmp/shot.png", .agent(.look(.shot("/tmp/shot.png", native: false)))),
    ("agent shot native /tmp/a shot.png", .agent(.look(.shot("/tmp/a shot.png", native: true)))),
    ("agent shot \"native\"", .agent(.look(.shot("native", native: false)))),
    ("agent move 90 102", .agent(.act(.move(x: 90, y: 102)))),
    ("agent drag 90 102 300 110", .agent(.act(.drag(x1: 90, y1: 102, x2: 300, y2: 110)))),
    ("agent record /tmp/a.mov", .agent(.look(.record("/tmp/a.mov", raw: false)))),
    ("agent record /tmp/a movie.mov", .agent(.look(.record("/tmp/a movie.mov", raw: false)))),
    ("agent record raw /tmp/a.mov", .agent(.look(.record("/tmp/a.mov", raw: true)))),
    ("agent record raw /tmp/a movie.mov", .agent(.look(.record("/tmp/a movie.mov", raw: true)))),
    ("agent record stop", .agent(.look(.stopRecording))),
    ("agent record \"stop\"", .agent(.look(.record("stop", raw: false)))),
    ("agent record \"raw\"", .agent(.look(.record("raw", raw: false)))),
    ("agent record raw \"stop\"", .agent(.look(.record("stop", raw: true)))),
    ("agent click 90 102", .agent(.act(.click(x: 90, y: 102, right: false, double: false)))),
    ("agent click 90 102 right", .agent(.act(.click(x: 90, y: 102, right: true, double: false)))),
    ("agent click 90 102 double", .agent(.act(.click(x: 90, y: 102, right: false, double: true)))),
    ("agent click 90 102 double right", .agent(.act(.click(x: 90, y: 102, right: true, double: true)))),
    ("agent type hello world", .agent(.act(.type("hello world")))),
    ("agent type \"a, b; c\"", .agent(.act(.type("a, b; c")))),
    ("agent key Return", .agent(.act(.key("Return")))),
    ("agent key cmd+shift+a", .agent(.act(.key("cmd+shift+a")))),
    ("agent scroll 300 400 down 5", .agent(.act(.scroll(x: 300, y: 400, up: false, lines: 5)))),
    ("agent scroll 300 400 up 2", .agent(.act(.scroll(x: 300, y: 400, up: true, lines: 2)))),
    ("agent @demo launch Calculator", .agent(.launch("Calculator", arguments: [], slot: "demo"))),
    ("agent @demo launch Brave Browser -- --user-data-dir=/tmp/p https://example.com",
     .agent(.launch("Brave Browser", arguments: ["--user-data-dir=/tmp/p", "https://example.com"], slot: "demo"))),
    ("agent @Thread_1-a launch \"Storm -- --disable-features=A,B\"",
     .agent(.launch("Storm", arguments: ["--disable-features=A,B"], slot: "Thread_1-a"))),
    ("agent @\(String(repeating: "a", count: 48)) windows",
     .agent(.windows(.slot(String(repeating: "a", count: 48))))),
    ("agent windows", .agent(.windows(.all))),
    ("agent windows 4321", .agent(.windows(.pid(4321)))),
    ("agent @1 windows", .agent(.windows(.slot("1")))),
    ("agent borrow", .agent(.borrow(slot: nil))),
    ("agent @demo borrow", .agent(.borrow(slot: "demo"))),
    ("agent release", .agent(.release(.defaultSlot))),
    ("agent @demo release", .agent(.release(.slot("demo")))),
    ("agent release all", .agent(.release(.all))),
    ("agent all release", .agent(.release(.all))),
    ("agent done", .agent(.done(.defaultSlot))),
    ("agent @demo done", .agent(.done(.slot("demo")))),
    ("agent all done", .agent(.done(.all))),
    ("agent done all", .agent(.done(.all))),
    ("agent sessions", .agent(.sessions)),
    ("  \tkill  ", .kill(.window)),
    ("workspace \"unterminated", .workspace(.name("unterminated"), noAutoBackAndForth: false)),
    ("mark \"a\\\\b\"", .mark("a\\b", mode: .replace, toggle: false)),
]

@Test func everyCommandFormParses() {
    for (input, expected) in acceptedCommands {
        #expect(command(input) == expected, "\(input)")
    }
}

@Test func commandsPrintBackAndRoundTrip() {
    for (input, expected) in acceptedCommands {
        let printed = expected.description
        guard let reparsed = command(printed) else {
            Issue.record("\(input) printed as \(printed), which does not parse")
            continue
        }
        #expect(reparsed == expected, "\(input) → \(printed)")
        #expect(reparsed.description == printed)
    }
}

@Test func trickyStringsRoundTrip() {
    let commands: [Command] = [
        .workspace(.name("next"), noAutoBackAndForth: false),
        .workspace(.name("numbers"), noAutoBackAndForth: false),
        .workspace(.name(" padded "), noAutoBackAndForth: false),
        .workspace(.name("a, b; c"), noAutoBackAndForth: true),
        .workspace(.name("quote \" and \\ backslash"), noAutoBackAndForth: false),
        .moveToWorkspace(.name("current"), noAutoBackAndForth: false),
        .moveToWorkspace(.name("to the moon"), noAutoBackAndForth: false),
        .renameWorkspace(from: "tofu", to: "to do"),
        .renameWorkspace(from: nil, to: "to do"),
        .renameWorkspace(from: "a b", to: "c"),
        .exec("--no-startup-id-ish thing", noStartupID: false),
        .exec("echo \\n, done", noStartupID: true),
        .mark("--add", mode: .add, toggle: true),
        .unmark("x;y"),
        .mode("System (l) lock, (e) logout"),
        .focus(.output([.name("Built-in Retina Display"), .name("DELL U2720Q (2)")])),
        .barMode(.dock, barID: "my bar"),
        .titleFormat("<span foreground='red'>%title</span>, ok"),
        .nop("a, b"),
        .swap(.mark("m n")),
        .moveToMark("]"),
    ]
    for original in commands {
        let printed = original.description
        #expect(command(printed) == original, "\(printed)")
    }
}

@Test func commandListsGroupByCriteria() throws {
    let list = try CommandParser.parse("[class=\"Firefox\"] focus, move left; kill")
    #expect(list.groups.count == 2)
    #expect(list.groups[0].criteria == Criteria([.class(.value(try CriteriaRegex("Firefox")))]))
    #expect(list.groups[0].commands == [.focus(.matched), .moveDirection(.left, nil)])
    #expect(list.groups[1].criteria == nil)
    #expect(list.groups[1].commands == [.kill(.window)])
    #expect(list.description == "[class=\"Firefox\"] focus, move left; kill")

    let switched = try CommandParser.parse("kill, [title=a] kill, floating enable")
    #expect(switched.groups.count == 2)
    #expect(switched.groups[0].commands == [.kill(.window)])
    #expect(switched.groups[1].criteria?.description == "[title=\"a\"]")
    #expect(switched.groups[1].commands == [.kill(.window), .floating(.enable)])
    #expect(try CommandParser.parse(switched.description) == switched)

    #expect(try CommandParser.parse("").groups.isEmpty)
    #expect(try CommandParser.parse("  ;; ,").groups.isEmpty)
    let bare = try CommandParser.parse("[class=a]")
    #expect(bare.groups.count == 1 && bare.groups[0].commands.isEmpty)
    #expect(try CommandParser.parse("[] kill").groups[0].criteria?.isEmpty == true)
}

@Test func execStopsAtUnquotedSeparatorsLikeI3() throws {
    let list = try CommandParser.parse("exec foo, kill")
    #expect(list.commands == [.exec("foo", noStartupID: false), .kill(.window)])
    // Quotes only count at the start of the token: this comma ends the exec.
    let error = failure("exec notify-send \"a, b\"")
    #expect(error?.position == 21)
    #expect(try CommandParser.parse("workspace 1 , kill").commands.first == .workspace(.name("1"), noAutoBackAndForth: false))
}

@Test func unknownCommandListsEveryToken() throws {
    let error = try #require(failure("foo"))
    #expect(error.message.hasPrefix("Expected one of these tokens: <end>, '[', 'move', 'exec', 'exit'"))
    #expect(error.message.hasSuffix("'title_window_icon', 'mode', 'bar', 'gaps', 'agent', 'join'"))
    #expect(error.position == 0)
    #expect(error.length == 3)
    #expect(error.pointer == "^^^")
    #expect(error.description.contains("Your command: foo"))
}

@Test func rejectedCommandsReportTokensAndPositions() {
    let cases: [(String, Int, String)] = [
        ("focus up down", 9, "Expected one of these tokens: <end>, '['"),
        ("workspace next foo", 15, "Expected one of these tokens: <end>, '['"),
        ("workspace nextfoo", 14, "Expected one of these tokens: <end>, '['"),
        ("kill foo", 5, "Expected one of these tokens: 'window', 'client', <end>"),
        ("agent", 5, "Expected one of these tokens: 'launch', 'shot', 'record', 'click', 'move', 'drag', 'type', 'key', 'scroll', 'windows', 'borrow', 'release', 'done', 'all', 'sessions'"),
        ("agent @demo", 11, "Expected one of these tokens: 'launch', 'windows', 'borrow', 'release', 'done'"),
        ("agent @demo shot /tmp/x.png", 12, "Expected one of these tokens: 'launch', 'windows', 'borrow', 'release', 'done'"),
        ("agent @demo sessions", 12, "Expected one of these tokens: 'launch', 'windows', 'borrow', 'release', 'done'"),
        ("agent @demo windows 4321", 20, "Expected one of these tokens: <end>, '['"),
        ("agent borrow foo", 13, "Expected one of these tokens: <end>, '['"),
        ("agent @demo borrow foo", 19, "Expected one of these tokens: <end>, '['"),
        ("agent @demo release all", 20, "Expected one of these tokens: <end>, '['"),
        ("agent @demo done all", 17, "Expected one of these tokens: <end>, '['"),
        ("agent release foo", 14, "Expected one of these tokens: 'all', <end>"),
        ("agent done foo", 11, "Expected one of these tokens: 'all', <end>"),
        ("agent all", 9, "Expected one of these tokens: 'release', 'done'"),
        ("agent all foo", 10, "Expected one of these tokens: 'release', 'done'"),
        ("agent all done foo", 15, "Expected one of these tokens: <end>, '['"),
        ("agent all release foo", 18, "Expected one of these tokens: <end>, '['"),
        ("agent record", 12, "Expected one of these tokens: 'stop', 'raw', <string>"),
        ("agent record raw", 16, "Expected one of these tokens: <string>"),
        ("agent record stop now", 18, "Expected one of these tokens: <end>, '['"),
        ("agent click 90", 14, "Expected one of these tokens: <number>"),
        ("agent shot", 10, "Expected one of these tokens: 'native', <string>"),
        ("agent shot native", 17, "Expected one of these tokens: <string>"),
        ("agent move 90", 13, "Expected one of these tokens: <number>"),
        ("agent drag 1 2 3", 16, "Expected one of these tokens: <number>"),
        ("agent drag 1 2 3 4 5", 19, "Expected one of these tokens: <end>, '['"),
        ("agent click 90 102 twice", 19, "Expected one of these tokens: 'right', 'double', <end>"),
        ("agent scroll 1 2 sideways 3", 17, "Expected one of these tokens: 'up', 'down'"),
        ("agent type", 10, "Expected one of these tokens: <string>"),
        ("kill window foo", 12, "Expected one of these tokens: <end>, '['"),
        ("move left 10 em", 13, "Expected one of these tokens: 'px', 'ppt', <end>"),
        ("move", 4, "Expected one of these tokens: 'window', 'container', 'to', '--no-auto-back-and-forth'"),
        ("move foo", 5, "Expected one of these tokens: 'window'"),
        ("focus foo", 6, "Expected one of these tokens: 'left', 'right', 'up', 'down', 'prev', 'next', 'output'"),
        ("focus output", 12, "Expected one of these tokens: <word>"),
        ("move container to output", 24, "Expected one of these tokens: <word>"),
        ("move workspace to output", 24, "Expected one of these tokens: 'output', <word>"),
        ("fullscreen foo", 11, "Expected one of these tokens: 'global', <end>"),
        ("split x", 6, "Expected one of these tokens: 'horizontal', 'vertical', 'toggle', 'v', 'h', 't'"),
        ("layout foo", 7, "Expected one of these tokens: 'default', 'stacked', 'stacking', 'tabbed', 'accordion', 'splitv'"),
        ("border foo", 7, "Expected one of these tokens: 'normal', 'pixel', 'toggle', 'none', '1pixel'"),
        ("resize grow", 11, "Expected one of these tokens: 'up', 'down', 'left', 'right', 'width', 'height'"),
        ("resize grow width 10 or", 23, "Expected one of these tokens: <number>"),
        ("resize set", 10, "Expected one of these tokens: 'height', 'width', <number>"),
        ("resize set 10 px foo", 17, "Expected one of these tokens: 'px', 'ppt', <end>, 'height', <number>"),
        ("rename workspace", 16, "Expected one of these tokens: 'to', <word>"),
        ("rename workspace old", 20, "Expected one of these tokens: 'to'"),
        ("rename foo", 7, "Expected one of these tokens: 'workspace'"),
        ("workspace", 9, "Expected one of these tokens: '--no-auto-back-and-forth', 'next_on_output'"),
        ("exec", 4, "Expected one of these tokens: '--no-startup-id', <string>"),
        ("mark", 4, "Expected one of these tokens: '--add', '--replace', '--toggle', <string>"),
        ("scratchpad hide", 11, "Expected one of these tokens: 'show'"),
        ("swap container with", 19, "Expected one of these tokens: 'container', 'with', 'id', 'con_id', 'mark'"),
        ("gaps foo", 5, "Expected one of these tokens: 'inner', 'outer', 'horizontal', 'vertical'"),
        ("gaps inner foo", 11, "Expected one of these tokens: 'current', 'all'"),
        ("gaps inner all foo", 15, "Expected one of these tokens: 'plus', 'minus', 'set', 'toggle'"),
        ("reserve 30", 8, "Expected one of these tokens: 'top', 'right', 'bottom', 'left', <end>"),
        ("reserve top", 11, "Expected one of these tokens: <number>"),
        ("bar mode foo", 9, "Expected one of these tokens: 'dock', 'hide', 'invisible', 'toggle'"),
        ("bar foo", 4, "Expected one of these tokens: 'hidden_state', 'mode'"),
        ("debuglog foo", 9, "Expected one of these tokens: 'toggle', 'on', 'off'"),
        ("sticky foo", 7, "Expected one of these tokens: 'enable', 'disable', 'toggle'"),
        ("floating foo", 9, "Expected one of these tokens: 'enable', 'disable', 'toggle'"),
        ("title_window_icon padding x", 26, "Expected one of these tokens: <number>"),
        ("[class=x", 8, "Expected one of these tokens: 'class', 'instance'"),
        ("[foo=x] kill", 1, "Expected one of these tokens: 'class', 'instance', 'window_role'"),
        ("[class x] kill", 7, "Expected one of these tokens: '='"),
        ("[class=] kill", 7, "Expected one of these tokens: <word>"),
        ("move position 10", 16, "Expected one of these tokens: 'px', 'ppt', <number>"),
        ("move absolute center", 14, "Expected one of these tokens: 'position'"),
    ]
    for (input, position, prefix) in cases {
        guard let error = failure(input) else {
            Issue.record("\(input) parsed")
            continue
        }
        #expect(error.position == position, "\(input): \(error.message)")
        #expect(error.message.hasPrefix(prefix), "\(input): \(error.message)")
    }
}

@Test func invalidValuesAreParseErrors() {
    let cases: [(String, Int, Int, String)] = [
        ("workspace number foo", 17, 3, "Could not parse initial part of \"foo\" as a number."),
        ("move container to workspace number x1", 35, 2, "Could not parse initial part of \"x1\" as a number."),
        ("swap container with id abc", 23, 3, "Failed to parse abc into a window id."),
        ("swap container with con_id -1", 27, 2, "Failed to parse -1 into a container id."),
        ("shmlog lots", 7, 4, "Failed to parse lots into a shmlog size."),
        ("gaps inner all set wide", 19, 4, "Expected a number of pixels, got \"wide\""),
        ("layout toggle splitv bogus", 14, 12, "Unknown layout \"bogus\" in layout toggle"),
        ("[class=\"(\"] kill", 7, 3, "Invalid regular expression \"(\""),
        ("[window_type=window] kill", 13, 6, "unknown window_type value \"window\""),
        ("[con_id=abc] kill", 8, 3, "invalid con_id value \"abc\""),
        ("[urgent=sometimes] focus", 8, 9, "unknown urgent value \"sometimes\""),
        ("agent @ launch Calculator", 6, 1, "Invalid agent slot \"@\""),
        ("agent @", 6, 1, "Invalid agent slot \"@\""),
        ("agent @bad:slot launch Calculator", 6, 9, "Invalid agent slot \"@bad:slot\""),
        ("agent @bad:slot borrow", 6, 9, "Invalid agent slot \"@bad:slot\""),
        ("agent @bad/slot windows", 6, 9, "Invalid agent slot \"@bad/slot\""),
        ("agent @bad.slot release", 6, 9, "Invalid agent slot \"@bad.slot\""),
        ("agent @bad.slot done", 6, 9, "Invalid agent slot \"@bad.slot\""),
        ("agent @\(String(repeating: "a", count: 49)) windows", 6, 50, "Invalid agent slot"),
    ]
    for (input, position, length, prefix) in cases {
        guard let error = failure(input) else {
            Issue.record("\(input) parsed")
            continue
        }
        #expect(error.position == position, "\(input): \(error.message)")
        #expect(error.length == length, "\(input): \(error.message)")
        #expect(error.message.hasPrefix(prefix), "\(input): \(error.message)")
    }
}

@Test func errorPointerUnderlinesTheRest() throws {
    let error = try #require(failure("focus up down"))
    #expect(error.pointer == "         ^^^^")
    let atEnd = try #require(failure("exec"))
    #expect(atEnd.pointer == "    ^")
    let unicode = try #require(failure("workspace number ünï"))
    #expect(unicode.position == 17)
    #expect(unicode.length == 3)
}


@Test func commandParserParsesJoinDirections() throws {
    #expect(try CommandParser.parse("join left").description == "join left")
    #expect(try CommandParser.parse("join right").description == "join right")
    #expect(try CommandParser.parse("join up").description == "join up")
    #expect(try CommandParser.parse("join down").description == "join down")
    #expect(failure("join") != nil)
    #expect(failure("join diagonal") != nil)
}
