import CoreGraphics
import RingModel
import RingTree
import Foundation
import Testing
@testable import RingApp

private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }

private let plain = "default_border none\ndefault_floating_border none\n"

/// A desktop with three terminal windows a, b, c on workspace 1, c focused.
private func threeWindows(config: String = plain) -> (Harness, a: UInt32, b: UInt32, c: UInt32) {
    let h = Harness(config: config)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    let c = h.desktop.open(app, "c")
    h.start()
    return (h, a, b, c)
}

@Test func focusAndMoveCommandsReachTheScreen() {
    let (h, a, b, c) = threeWindows()
    #expect(h.dump == "A{>1:H[a b c*]}")
    #expect(h.run("focus left"))
    h.wait(0.5)
    #expect(h.dump == "A{>1:H[a b* c]}")
    #expect(h.desktop.keyWindow == b)
    #expect(h.run("move left"))
    #expect(h.dump == "A{>1:H[b* a c]}")
    #expect(h.desktop.frame(of: b) == rect(0, 0, 480, 900))
    #expect(h.desktop.frame(of: a) == rect(480, 0, 480, 900))
    _ = c
    h.expectSound()
}

@Test func splitAndTabbedLayoutsHideAllButTheShownTab() {
    let (h, a, b, c) = threeWindows()
    #expect(h.run("layout tabbed"))
    #expect(h.dump == "A{>1:H[T[a b c*]]}")
    // One window on screen below a row of tabs; the others are on the hidden Space.
    #expect(h.desktop.onScreen() == [c])
    #expect(h.overlays.titleBars.count == 1)
    #expect(h.overlays.titleBars[0].tabs.map(\.title) == ["a", "b", "c"])
    let bar = h.overlays.titleBars[0].rect
    #expect(h.desktop.frame(of: c) == rect(0, bar.height, 1440, 900 - bar.height))
    #expect(h.run("focus left"))
    h.wait(0.5)
    #expect(h.desktop.onScreen() == [b])
    #expect(h.desktop.keyWindow == b)
    #expect(h.run("layout toggle split"))
    #expect(h.desktop.onScreen().sorted() == [a, b, c].sorted())
    #expect(h.run("split v"))
    let app = h.desktop.windows[a]!.pid
    let d = h.desktop.open(app, "d")
    h.settle()
    #expect(h.dump == "A{>1:H[H[a V[b d*] c]]}" || h.dump == "A{>1:H[a V[b d*] c]}")
    #expect(h.desktop.frame(of: d).minY == 450)
    h.expectSound()
}

@Test func workspaceCommandsSwitchAndMoveWindows() {
    let (h, a, b, c) = threeWindows()
    #expect(h.run("move container to workspace number 3"))
    #expect(h.dump == "A{>1:H[a* b] 3:H[c]}")
    #expect(h.desktop.space(of: c) == h.stage("3") && h.stage("3") != h.stage("1"))
    #expect(h.desktop.onScreen().sorted() == [a, b].sorted())
    #expect(h.run("workspace number 3"))
    h.wait(0.5)
    #expect(h.desktop.onScreen() == [c])
    #expect(h.desktop.keyWindow == c)
    #expect(h.run("workspace back_and_forth"))
    h.wait(0.5)
    #expect(h.tree.focusedWorkspace?.name == "1")
    #expect(h.desktop.onScreen().sorted() == [a, b].sorted())
    #expect(h.run("workspace next; workspace prev"))
    #expect(h.tree.focusedWorkspace?.name == "1")
    #expect(h.run("rename workspace to 1: main"))
    #expect(h.tree.focusedWorkspace?.name == "1: main")
    h.expectSound()
}

@Test func floatingFullscreenAndResize() {
    let (h, a, b, c) = threeWindows()
    #expect(h.run("fullscreen toggle"))
    #expect(h.desktop.frame(of: c) == rect(0, 0, 1440, 900))
    // Under a fullscreen window nothing else is on screen.
    #expect(h.desktop.onScreen() == [c])
    #expect(h.run("fullscreen toggle"))
    #expect(h.desktop.onScreen().sorted() == [a, b, c].sorted())
    #expect(h.run("floating toggle"))
    #expect(h.dump == "A{>1:H[a b | c*]}")
    #expect(h.desktop.frame(of: a) == rect(0, 0, 720, 900))
    #expect(h.run("move position 100 200"))
    #expect(h.desktop.frame(of: c).origin == CGPoint(x: 100, y: 200))
    #expect(h.run("floating toggle; focus left; resize grow width 10 px or 10 ppt"))
    // A third of the display and ten percent more.
    let grown = h.tree.focused.window!.id
    #expect(abs(h.desktop.frame(of: grown).width - 624) <= 1)
    _ = b
    h.expectSound()
}

@Test func criteriaPickTheWindows() {
    let h = Harness(config: plain)
    let terminal = h.desktop.launch("Ghostty")
    let browser = h.desktop.launch("Safari", bundle: "com.apple.Safari")
    let t = h.desktop.open(terminal, "t")
    h.start()
    h.run("workspace 2")
    let s = h.desktop.open(browser, "docs")
    h.wait(0.5)
    h.run("workspace 1")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == t)
    #expect(h.run("[class=\"Safari\"] focus"))
    h.wait(0.5)
    #expect(h.tree.focusedWorkspace?.name == "2")
    #expect(h.desktop.keyWindow == s)
    #expect(h.run("[app_id=\"com.apple.Safari\" title=\"^docs$\"] move container to workspace 1, mark web"))
    #expect(h.tree.con(mark: "web")?.window?.id == s)
    #expect(h.con(s).workspace?.name == "1")
    // Criteria that match nothing are not an error, as in i3.
    #expect(h.run("[class=\"Nothing\"] kill"))
    #expect(h.run("[con_mark=\"web\"] focus"))
    h.wait(0.5)
    #expect(h.desktop.keyWindow == s)
    h.expectSound()
}

@Test func killClosesTheWindowAndTheTreeFollows() {
    let (h, a, b, c) = threeWindows()
    #expect(h.run("kill"))
    h.wait(0.5)
    #expect(h.desktop.windows[c] == nil)
    // Focus goes to the window that had it before: at an import that is the first one, nothing else is known.
    #expect(h.dump == "A{>1:H[a* b]}")
    #expect(h.desktop.keyWindow == a)
    _ = b
    h.expectSound()
}

@Test func theScratchpadHidesAndShows() {
    let (h, a, b, c) = threeWindows()
    #expect(h.run("move scratchpad"))
    #expect(h.dump == "A{>1:H[a* b]} scratch{c}")
    #expect(h.desktop.space(of: c) == h.backstage())
    #expect(h.run("scratchpad show"))
    h.wait(0.5)
    #expect(h.desktop.onScreen().contains(c))
    #expect(h.desktop.keyWindow == c)
    // Half the width and three quarters of the height of the workspace, centred.
    #expect(h.desktop.frame(of: c) == rect(360, 112, 720, 675) || h.desktop.frame(of: c).size == CGSize(width: 720, height: 675))
    #expect(h.run("scratchpad show"))
    #expect(!h.desktop.onScreen().contains(c))
    _ = (a, b)
    h.expectSound()
}

@Test func errorsAreReportedAsI3Does() {
    let (h, _, _, _) = threeWindows()
    let parse = h.reply(to: "focus sideways")
    #expect(parse.count == 1)
    #expect(parse[0]["success"] as? Bool == false)
    #expect(parse[0]["parse_error"] as? Bool == true)
    #expect((parse[0]["error"] as? String)?.contains("Expected one of these tokens") == true)
    #expect(parse[0]["input"] as? String == "focus sideways")
    #expect(parse[0]["errorposition"] != nil)

    let failed = h.reply(to: "move position center; nop; mode nowhere")
    #expect(failed.map { $0["success"] as? Bool } == [false, true, false])
    #expect(failed[0]["error"] as? String == "Cannot change position of a window/container because it is not floating.")
    #expect(!h.run("workspace __hidden"))
    #expect(!h.run("append_layout /tmp/x.json"))
    h.expectSound()
}

@Test func bindingsModesAndExec() {
    let config = plain + """
        set $mod Mod1
        bindsym $mod+h focus left
        bindsym $mod+Return exec open -a Ghostty
        bindsym $mod+r mode "resize"
        bindsym $mod+Shift+c reload
        mode "resize" {
            bindsym l resize grow width 10 px or 10 ppt
            bindsym Escape mode "default"
        }
        """
    let (h, _, b, _) = threeWindows(config: config)
    h.press("Mod1+h")
    #expect(h.dump == "A{>1:H[a b* c]}")
    h.press("Mod1+Return")
    #expect(h.executed == ["open -a Ghostty"])
    h.press("Mod1+r")
    #expect(h.input.mode == "resize")
    // The default mode's keys are not bound in this mode.
    #expect(!h.input.press("Mod1+h"))
    h.press("l")
    #expect(h.desktop.frame(of: b).width > 480)
    h.press("Escape")
    #expect(h.input.mode == "default")
    h.press("Mod1+Shift+c")
    #expect(h.reloads == 1)
    h.expectSound()
}

@Test func rulesApplyToNewWindows() {
    let config = plain + """
        for_window [class="Calculator"] floating enable
        for_window [title="^notes$"] move scratchpad
        assign [class="Slack"] workspace 4
        no_focus [class="Mail"]
        """
    let h = Harness(config: config)
    let terminal = h.desktop.launch("Ghostty")
    let t = h.desktop.open(terminal, "t")
    h.start()
    let calculator = h.desktop.launch("Calculator")
    let calc = h.desktop.open(calculator, "Calculator", frame: rect(300, 200, 250, 350))
    h.wait(0.5)
    #expect(h.con(calc).isFloating)
    #expect(h.desktop.frame(of: calc) == rect(300, 200, 250, 350))

    let slack = h.desktop.launch("Slack")
    let s = h.desktop.open(slack, "general")
    h.wait(0.5)
    #expect(h.con(s).workspace?.name == "4")
    #expect(h.desktop.space(of: s) == h.stage("4"))
    #expect(!h.desktop.onScreen().contains(s))
    #expect(h.tree.focusedWorkspace?.name == "1")

    let n = h.desktop.open(terminal, "notes")
    h.wait(0.5)
    #expect(h.con(n).workspace?.isInternal == true)

    h.desktop.click(t)
    h.wait(0.5)
    let mail = h.desktop.launch("Mail")
    h.desktop.open(mail, "Inbox")
    h.wait(1)
    // macOS made the new app's window key; the rule says it does not take focus, so focus is put back.
    #expect(h.tree.focused === h.con(t))
    #expect(h.desktop.keyWindow == t)
    h.expectSound()
}

@Test func twoDisplaysEachShowAWorkspace() {
    let displays = [
        FakeDesktop.Display(key: "L", frame: rect(0, 0, 1000, 800), spaces: [.init(id: 1)], shown: 1),
        FakeDesktop.Display(key: "R", frame: rect(1000, 0, 1200, 800), spaces: [.init(id: 2)], shown: 2),
    ]
    let h = Harness(config: plain, displays: displays)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a", display: 0)
    let b = h.desktop.open(app, "b", frame: rect(1200, 100, 400, 300), display: 1)
    h.desktop.click(a)
    h.start()
    #expect(h.dump == "L{>1:H[a*]} R{>2:H[b]}")
    #expect(h.desktop.frame(of: b) == rect(1000, 0, 1200, 800))
    #expect(h.run("focus right"))
    h.wait(0.5)
    #expect(h.desktop.keyWindow == b)
    #expect(h.run("move left"))
    #expect(h.dump == "L{>1:H[a b*]} R{>2:H[]}")
    // The focused window is on the Dock's Space of its display, the other on its workspace's.
    #expect(h.desktop.space(of: b) == h.home("L") && h.desktop.space(of: a) == h.stage("1"))
    #expect(h.desktop.frame(of: b) == rect(500, 0, 500, 800))
    // Each display has Spaces of its own.
    #expect(h.backstage("L") != nil && h.backstage("R") != nil && h.backstage("L") != h.backstage("R"))
    #expect(h.stage("1").flatMap { h.desktop.displayIndex(ofSpace: $0) } == 0)
    #expect(h.stage("2").flatMap { h.desktop.displayIndex(ofSpace: $0) } == 1)
    #expect(h.run("move workspace to output right"))
    #expect(h.tree.output(named: "R")?.nodes.map(\.name).contains("1") == true)
    // The workspace is on the other display now, and so is its Space.
    #expect(h.stage("1").flatMap { h.desktop.displayIndex(ofSpace: $0) } == 1)
    #expect(h.desktop.space(of: a) == h.stage("1") && h.desktop.space(of: b) == h.home("R"))
    h.expectSound()
}
