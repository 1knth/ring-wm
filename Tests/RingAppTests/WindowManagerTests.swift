import CoreGraphics
import RingModel
import RingPolicy
import RingRender
import RingTree
import Foundation
import Testing
@testable import RingApp

private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }

private let plain = "default_border none\ndefault_floating_border none\n"
private let staged = plain + "hide_method stage\n"

@Test func startupImportsEachSpaceAsAWorkspace() {
    let h = Harness(config: plain)
    let second = h.desktop.addSpace()
    let terminal = h.desktop.launch("Ghostty")
    let browser = h.desktop.launch("Safari")
    let t1 = h.desktop.open(terminal, "t1", frame: rect(700, 50, 600, 400))
    let b1 = h.desktop.open(browser, "b1", frame: rect(20, 50, 600, 400))
    h.desktop.show(space: second)
    let t2 = h.desktop.open(terminal, "t2")
    h.desktop.show(space: 1)
    h.desktop.click(b1)
    h.start()

    // Space 1's windows are workspace 1, left to right as they were; Space 2's are workspace 2.
    #expect(h.dump == "A{>1:H[b1* t1] 2:H[t2]}")
    #expect(h.desktop.onScreen().sorted() == [t1, b1].sorted())
    #expect(h.desktop.frame(of: b1) == rect(0, 0, 720, 900))
    #expect(h.desktop.frame(of: t1) == rect(720, 0, 720, 900))
    let hidden = h.backstage()
    #expect(hidden != nil && hidden != 1 && hidden != second && hidden != h.home())
    #expect(h.stage("1") == nil && h.stage("2") == nil)
    #expect(h.desktop.space(of: t2) == hidden)
    #expect(h.desktop.space(of: t1) == h.home() && h.desktop.space(of: b1) == h.home())
    // Laid out although hidden.
    #expect(h.desktop.frame(of: t2) == rect(0, 0, 1440, 900))
    #expect(h.desktop.keyWindow == b1)
    h.expectSound()
}

@Test func aNewWindowIsTiledAndFocused() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    #expect(h.dump == "A{>1:H[a*]}")
    let b = h.desktop.open(app, "b", frame: rect(300, 300, 500, 300))
    h.settle()
    #expect(h.dump == "A{>1:H[a b*]}")
    #expect(h.desktop.frame(of: a) == rect(0, 0, 720, 900))
    #expect(h.desktop.frame(of: b) == rect(720, 0, 720, 900))
    #expect(h.desktop.keyWindow == b)
    h.expectSound()
}

@Test func aBackgroundAppsWindowDoesNotTakeFocus() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let other = h.desktop.launch("Mail")
    let a = h.desktop.open(app, "a")
    h.start()
    h.desktop.open(other, "m", inBackground: true)
    h.settle()
    #expect(h.dump == "A{>1:H[a* m]}")
    #expect(h.desktop.keyWindow == a)
    h.expectSound()
}

@Test func closingTheFocusedWindowFocusesTheTreesSuccessor() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let other = h.desktop.launch("Safari")
    let a = h.desktop.open(other, "a")
    let b = h.desktop.open(app, "b")
    let c = h.desktop.open(app, "c")
    h.start()
    h.desktop.click(a)
    h.settle()
    h.desktop.click(c)
    h.settle()
    #expect(h.dump == "A{>1:H[a b c*]}")
    // The app would make its other window, b, key. The tree's focus order says a.
    h.desktop.close(c)
    h.wait(0.5)
    #expect(h.dump == "A{>1:H[a* b]}")
    #expect(h.desktop.keyWindow == a)
    _ = b
    h.expectSound()
}

@Test func switchingWorkspacesSlidesTwoSpacesAndMovesNoWindow() {
    let h = Harness(config: staged)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    let home = h.home()!, first = h.stage("1")!
    #expect(h.desktop.space(of: a) == first)
    #expect(h.desktop.displays[0].shown == home && first != home)
    h.desktop.clearLog()
    h.show("2")
    #expect(h.dump == "A{1:H[a] >2:H[]*}")
    #expect(h.desktop.space(of: a) == first)
    #expect(h.desktop.onScreen().isEmpty)
    #expect(h.desktop.frontPID == FakeDesktop.finderPID)
    let second = h.stage("2")!
    #expect(h.desktop.displays[0].shown == home)
    let b = h.desktop.open(app, "b")
    h.settle()
    #expect(h.dump == "A{1:H[a] >2:H[b*]}")
    #expect(h.desktop.space(of: b) == second)
    h.desktop.clearLog()
    h.show("1")
    #expect(h.desktop.onScreen() == [a])
    #expect(!h.desktop.log.contains { $0.hasPrefix("move") })
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a)
    #expect(h.desktop.displays[0].shown == home)
    #expect(h.desktop.space(of: a) == first)
    #expect(h.desktop.onScreen() == [a])
    #expect(!h.desktop.log.contains { $0.hasPrefix("move") })
    h.expectSound()
}

@Test func focusingMovesNoWindowBetweenSpaces() {
    let h = Harness(config: staged)
    let first = h.desktop.launch("Ghostty")
    let second = h.desktop.launch("Safari")
    let a = h.desktop.open(first, "a")
    let b = h.desktop.open(second, "b")
    h.start()
    h.wait(0.5)
    let stage = h.stage("1")!
    #expect(h.desktop.space(of: a) == stage && h.desktop.space(of: b) == stage)

    h.desktop.clearLog()
    h.desktop.click(a)
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a)
    #expect(h.desktop.space(of: a) == stage && h.desktop.space(of: b) == stage)
    #expect(!h.desktop.log.contains { $0.hasPrefix("move") })

    let c = h.desktop.open(second, "c")
    h.wait(0.5)
    #expect(h.desktop.space(of: c) == stage)

    h.desktop.minimize(b)
    h.wait(0.5)
    h.desktop.minimize(b, false)
    h.wait(0.5)
    #expect(h.desktop.space(of: b) == stage)
    h.expectSound()
}

@Test func aWindowCanGoIntoMacOSFullScreenAndBackToItsStage() {
    let h = Harness(config: staged)
    let app = h.desktop.launch("Safari")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    h.start()
    h.wait(0.5)
    let stage = h.stage("1")!
    #expect(h.desktop.space(of: b) == stage && h.desktop.space(of: a) == stage)
    h.desktop.enterNativeFullscreen(b)
    h.wait(0.6)
    #expect(h.desktop.facts(b)?.isOnFullscreenSpace == true)
    #expect(h.dump == "A{>1:H[a*]}")
    h.desktop.exitNativeFullscreen(b, restoredFrame: rect(100, 100, 600, 400))
    h.wait(1)
    #expect(h.dump == "A{>1:H[a b*]}")
    #expect(h.desktop.onScreen().sorted() == [a, b].sorted())
    #expect(h.desktop.space(of: b) == stage && h.desktop.space(of: a) == stage)

    h.desktop.clearLog()
    h.run("focus left")
    h.wait(0.5)
    #expect(h.desktop.space(of: a) == stage && h.desktop.space(of: b) == stage)
    #expect(!h.desktop.log.contains { $0.hasPrefix("move") })

    h.desktop.clearLog()
    h.run("workspace 2")
    #expect(h.desktop.log.filter { $0.hasPrefix("move") || $0.hasPrefix("stage") }
        == ["stage \(h.stage("2")!) on", "stage \(stage) away"])
    #expect(h.desktop.onScreen().isEmpty)
    h.expectSound()
}

private struct FullscreenVideo {
    let h: Harness
    let window: UInt32
    let stage: UInt64
    let frame: CGRect
    let layout: String

    init(border: String = "pixel 6", displays: [FakeDesktop.Display]? = nil, display: Int = 0) {
        h = Harness(config: "default_border \(border)\nhide_method stage\n", displays: displays)
        h.desktop.open(h.desktop.launch("Ghostty"), "other", display: display)
        window = h.desktop.open(h.desktop.launch("Zen"), "video", frame: rect(100, 100, 600, 400), display: display)
        h.start()
        h.run("layout tabbed")
        h.wait(0.5)
        stage = h.desktop.space(of: window)
        frame = h.desktop.frame(of: window)
        layout = h.dump
        #expect(h.wm.stages.workspace(onStage: stage) != nil)
        #expect(h.tree.focused.window?.id == window)
        h.desktop.clearLog()
    }

    var isFullscreen: Bool {
        h.desktop.displays.contains { $0.shown == h.desktop.space(of: window) } && h.desktop.facts(window)?.isOnFullscreenSpace == true
    }
    var hasBorder: Bool { h.overlays.borders.contains { $0.window == window && $0.isOnScreen } }

    func expectNoChangeOfFocus(sourceLocation: Testing.SourceLocation = #_sourceLocation) {
        #expect(h.desktop.keyWindow == window, sourceLocation: sourceLocation)
        #expect(!h.desktop.log.contains { $0.hasPrefix("focus") }, "\(h.desktop.log)", sourceLocation: sourceLocation)
        h.expectSound(sourceLocation: sourceLocation)
    }
}

@Test(arguments: ["none", "pixel 6"])
func aTabGoesIntoMacOSFullScreenAndBackToItsPlace(border: String) {
    let video = FullscreenVideo(border: border), h = video.h
    h.desktop.enterNativeFullscreen(video.window)
    h.wait(0.2)
    #expect(h.dump == video.layout)
    #expect(!video.hasBorder)
    h.wait(0.5)
    #expect(video.isFullscreen)
    #expect(h.desktop.frame(of: video.window) == h.desktop.displays[0].frame)
    video.expectNoChangeOfFocus()

    h.desktop.exitNativeFullscreen(video.window, restoredFrame: rect(100, 100, 600, 400))
    h.wait(0.2)
    #expect(h.dump == video.layout)
    #expect(!video.hasBorder)
    h.wait(0.5)
    #expect(h.dump == video.layout)
    #expect(h.desktop.onScreen() == [video.window])
    #expect(h.desktop.space(of: video.window) == video.stage)
    #expect(h.desktop.frame(of: video.window) == video.frame)
    #expect(video.hasBorder == (border != "none"))
    video.expectNoChangeOfFocus()
}

@Test func aWindowMacOSDoesNotTakeIntoFullScreenStaysWhereItWas() {
    let video = FullscreenVideo(), h = video.h
    h.desktop.refusesFullscreen = true
    h.desktop.enterNativeFullscreen(video.window)
    h.wait(0.5)
    #expect(h.dump == video.layout)
    #expect(h.desktop.space(of: video.window) == video.stage)
    #expect(h.desktop.frame(of: video.window) == video.frame)
    #expect(video.hasBorder)
    video.expectNoChangeOfFocus()
}

@Test func macOSFullScreenWorksOnADisplayOfItsOwn() {
    let video = FullscreenVideo(displays: [
        FakeDesktop.Display(key: "A", frame: rect(0, 0, 1440, 900), spaces: [SpaceEntry(id: 1)], shown: 1),
        FakeDesktop.Display(key: "B", frame: rect(1440, 0, 1440, 900), spaces: [SpaceEntry(id: 2)], shown: 2),
    ], display: 1)
    let displayAShown = video.h.desktop.displays[0].shown
    video.h.desktop.enterNativeFullscreen(video.window)
    video.h.wait(0.5)
    #expect(video.isFullscreen)
    #expect(video.h.desktop.displays.map(\.shown) == [displayAShown, video.h.desktop.space(of: video.window)])
    video.expectNoChangeOfFocus()
}

@Test func aWindowOutOfSightDoesNotTakeTheDisplayIntoMacOSFullScreen() {
    let video = FullscreenVideo(), h = video.h
    h.run("workspace 2")
    h.wait(0.5)
    h.desktop.enterNativeFullscreen(video.window)
    h.wait(0.5)
    #expect(h.desktop.log.contains("fullscreen refused \(video.window)"))
    #expect(h.desktop.space(of: video.window) == video.stage)
    #expect(h.desktop.onScreen().isEmpty)
    h.expectSound()
}

@Test func aWindowFloatedAfterMacOSFullScreenHasTheSizeItOpenedWith() {
    let video = FullscreenVideo(border: "none"), h = video.h
    h.desktop.enterNativeFullscreen(video.window)
    h.wait(0.5)
    h.desktop.exitNativeFullscreen(video.window, restoredFrame: video.frame)
    h.wait(0.5)
    h.run("border none; floating enable")
    h.wait(0.5)
    #expect(h.desktop.frame(of: video.window).size == CGSize(width: 600, height: 400))
    video.expectNoChangeOfFocus()
}

@Test func aSwitchIsTwoSlidesWhateverIsOnTheWorkspaces() {
    let h = Harness(config: staged)
    let app = h.desktop.launch("Ghostty")
    for index in 0..<6 { h.desktop.open(app, "a\(index)") }
    h.start()
    h.run("workspace 2")
    for index in 0..<6 { h.desktop.open(app, "b\(index)") }
    h.wait(2)
    let first = h.stage("1")!, second = h.stage("2")!
    h.desktop.clearLog()
    h.run("workspace 1")
    #expect(h.desktop.log.filter { $0.hasPrefix("stage") || $0.hasPrefix("move") || $0.hasPrefix("frame") || $0.hasPrefix("show") }
        == ["stage \(first) on", "stage \(second) away"])
    h.desktop.clearLog()
    h.run("workspace 2")
    #expect(h.desktop.log.filter { $0.hasPrefix("stage") || $0.hasPrefix("move") || $0.hasPrefix("frame") || $0.hasPrefix("show") }
        == ["stage \(second) on", "stage \(first) away"])
    h.run("workspace 1")
    let focus = h.desktop.log.firstIndex { $0.hasPrefix("focus") }
    #expect(focus != nil)
    #expect(!h.desktop.log.contains { $0.hasPrefix("current ") })
    #expect(h.desktop.displays[0].shown == h.home())
    #expect(h.desktop.onScreen().count == 6)
    h.expectSound()
}

@Test func aSwitchGivesTheKeyboardToTheWindowThatHadItThere() {
    let h = Harness(config: plain)
    let apps = ["A", "B", "C", "D"].map { h.desktop.launch($0) }
    let a = h.desktop.open(apps[0], "a"), b = h.desktop.open(apps[1], "b")
    h.start()
    h.run("workspace 2")
    let c = h.desktop.open(apps[2], "c")
    h.wait(0.5)
    let d = h.desktop.open(apps[3], "d")
    h.wait(0.5)
    // On workspace 2 the keyboard is c's although d is the window in front; on workspace 1 it is a's.
    h.run("[title=\"^c$\"] focus")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == c)
    h.run("workspace 1")
    h.run("[title=\"^a$\"] focus")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a)
    // WindowServer brings an app of its own choosing forward when a Space becomes current: it has to be
    // told which one.
    h.run("workspace 2")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == c)
    #expect(h.dump == "A{1:H[a b] >2:H[c* d]}")
    h.run("workspace 1")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a)
    _ = (b, d)
    h.expectSound()
}

@Test func aWorkspaceThatIsLeftEmptyHandsItsSpaceToTheNextOne() {
    let h = Harness(config: staged)
    let app = h.desktop.launch("Ghostty")
    h.desktop.open(app, "a")
    h.start()
    h.wait(2)
    let spaces = h.desktop.displays[0].spaces.count
    for name in ["2", "3", "4", "5", "1", "6", "2", "1"] { h.run("workspace \(name)") }
    h.wait(3)
    // Workspace 1, the backstage, and one stage kept ready: flipping through empty workspaces made nothing.
    #expect(h.desktop.displays[0].spaces.count == spaces)
    h.expectSound()
}

@Test func windowsOnEverySpaceStayOnScreenWhileStagesComeAndGo() {
    let h = Harness(config: staged)
    let app = h.desktop.launch("Ghostty")
    h.desktop.open(app, "a")
    h.start()
    h.wait(2)
    // A launcher's panel or the desktop's icons are drawn with the Space drawn last, which must not be one
    // that is slid away: not the stage kept ready, nor a workspace's.
    #expect(h.desktop.allSpacesWindowsShown())
    h.run("workspace 2")
    h.desktop.open(app, "b")
    h.wait(2)
    #expect(h.desktop.allSpacesWindowsShown())
    h.run("workspace 3")
    h.desktop.open(app, "c")
    h.wait(2)
    h.run("workspace 1")
    h.wait(2)
    #expect(h.desktop.allSpacesWindowsShown())
    // After something that may have undone what WindowServer was told, as much as before.
    h.wm.forgetStageState()
    h.run("workspace 2")
    h.wait(2)
    #expect(h.desktop.allSpacesWindowsShown())
    // A switch between workspaces that have their Spaces is still two slides and nothing more.
    h.desktop.clearLog()
    h.run("workspace 1")
    #expect(h.desktop.log.filter { $0.hasPrefix("stage") || $0.hasPrefix("show") || $0.hasPrefix("hide") }
        == ["stage \(h.stage("1")!) on", "stage \(h.stage("2")!) away"])
    h.expectSound()
}

@Test func hiddenTabsAreKeptBackstageSoThatASwitchStaysTwoSlides() {
    let h = Harness(config: staged)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    h.start()
    h.run("layout tabbed")
    h.wait(0.5)
    // One tab shows; the other is in the workspace but not to be seen in it.
    #expect(h.desktop.onScreen() == [b])
    #expect(h.desktop.space(of: b) == h.stage("1"))
    #expect(h.desktop.space(of: a) == h.backstage())
    h.run("workspace 2")
    h.wait(0.5)
    h.desktop.clearLog()
    h.run("workspace 1")
    #expect(h.desktop.onScreen() == [b])
    #expect(!h.desktop.log.contains { $0.hasPrefix("move") })
    h.run("focus left")
    h.wait(0.5)
    #expect(h.desktop.onScreen() == [a])
    #expect(h.desktop.space(of: b) == h.backstage())
    h.expectSound()
}

@Test func whenNoMoreSpacesCanBeMadeWorkspacesShareTheHiddenOne() {
    let h = Harness(config: staged)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    h.wait(2)
    // macOS has a limit on Spaces. From here on none can be made.
    h.desktop.spaceLimit = h.desktop.displays[0].spaces.count
    h.run("workspace 2")
    let b = h.desktop.open(app, "b")
    h.wait(0.5)
    h.run("workspace 3")
    let c = h.desktop.open(app, "c")
    h.wait(0.5)
    // Workspace 2 took the Space that was ready. Workspace 3 has none: while it is on screen its window is on
    // the Dock's Space, as before stages.
    #expect(h.stage("2") != nil && h.stage("3") == nil)
    #expect(h.desktop.onScreen() == [c])
    #expect(h.desktop.space(of: c) == h.home())
    h.run("workspace 1")
    h.wait(0.5)
    #expect(h.desktop.onScreen() == [a])
    #expect(h.desktop.space(of: c) == h.backstage())
    h.run("workspace 3")
    h.wait(0.5)
    #expect(h.desktop.onScreen() == [c])
    h.run("workspace 2")
    h.wait(0.5)
    #expect(h.desktop.onScreen() == [b])
    h.expectSound()
}

@Test func withoutStagesSwitchingMovesWindowsBetweenTwoSpaces() {
    let h = Harness(config: plain + "hide_method space\n")
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    let home = h.home()!, hidden = h.backstage()!
    #expect(h.desktop.space(of: a) == home)
    h.show("2")
    #expect(h.dump == "A{1:H[a] >2:H[]*}")
    #expect(h.desktop.space(of: a) == hidden)
    #expect(h.desktop.onScreen().isEmpty)
    #expect(h.desktop.frontPID == FakeDesktop.finderPID)
    let b = h.desktop.open(app, "b")
    h.settle()
    #expect(h.dump == "A{1:H[a] >2:H[b*]}")
    h.show("1")
    #expect(h.desktop.space(of: a) == home)
    #expect(h.desktop.space(of: b) == hidden)
    #expect(h.desktop.onScreen() == [a])
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a)
    // The display never changed Space, and nothing was slid.
    #expect(h.desktop.displays[0].shown == home)
    #expect(!h.desktop.log.contains { $0.hasPrefix("stage") || $0.hasPrefix("current") || $0.hasPrefix("show") })
    h.expectSound()
}

@Test func theSameWithAMacThatCannotSlideSpaces() {
    let h = Harness(config: staged)
    h.desktop.capabilities.stages = false
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    h.show("2")
    #expect(h.desktop.space(of: a) == h.backstage())
    #expect(h.desktop.onScreen().isEmpty)
    h.show("1")
    #expect(h.desktop.space(of: a) == h.home())
    #expect(h.desktop.onScreen() == [a])
    h.expectSound()
}

@Test func hideMethodAutoDefaultsToSpaceAndStageRequiresOptIn() {
    let auto = Harness(config: plain)
    let app = auto.desktop.launch("Ghostty")
    let a = auto.desktop.open(app, "a")
    auto.start()
    #expect(auto.wm.usesSpaces && !auto.wm.usesStages)
    #expect(auto.wm.activeHideMethod == "space")
    #expect(auto.stage("1") == nil)
    #expect(auto.desktop.space(of: a) == auto.home())
    auto.show("2")
    #expect(auto.desktop.space(of: a) == auto.backstage())
    #expect(auto.desktop.made == [auto.backstage()!])
    #expect(!auto.desktop.log.contains { $0.hasPrefix("stage") || $0.hasPrefix("current") || $0.hasPrefix("show") })
    auto.expectSound()

    let explicitStage = Harness(config: staged)
    let stageApp = explicitStage.desktop.launch("Ghostty")
    let b = explicitStage.desktop.open(stageApp, "b")
    explicitStage.start()
    #expect(explicitStage.wm.usesSpaces && explicitStage.wm.usesStages)
    #expect(explicitStage.wm.activeHideMethod == "stage")
    #expect(explicitStage.stage("1") != nil && explicitStage.desktop.space(of: b) == explicitStage.stage("1"))
    explicitStage.expectSound()

    for config in [plain, staged, plain + "hide_method space\n", plain + "hide_method corner\n"] {
        let unavailable = Harness(config: config)
        unavailable.desktop.capabilities = ServerCapabilities(moveToSpace: false, createSpace: false, destroySpace: false, stages: false)
        #expect(!unavailable.wm.usesSpaces && !unavailable.wm.usesStages)
        #expect(unavailable.wm.activeHideMethod == "corner")
    }

    let autoNoCreate = Harness(config: plain)
    autoNoCreate.desktop.capabilities = ServerCapabilities(moveToSpace: true, createSpace: false, destroySpace: true, stages: false)
    #expect(!autoNoCreate.wm.usesSpaces && !autoNoCreate.wm.usesStages)
    #expect(autoNoCreate.wm.activeHideMethod == "corner")

    let spaceNoCreate = Harness(config: plain + "hide_method space\n")
    spaceNoCreate.desktop.capabilities = ServerCapabilities(moveToSpace: true, createSpace: false, destroySpace: true, stages: false)
    #expect(spaceNoCreate.wm.usesSpaces && !spaceNoCreate.wm.usesStages)
    #expect(spaceNoCreate.wm.activeHideMethod == "space")
}

@Test func aMinimizedWindowLeavesTheLayoutAndComesBackToItsPlace() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    let c = h.desktop.open(app, "c")
    h.start()
    #expect(h.dump == "A{>1:H[a b c*]}")
    h.desktop.minimize(b)
    h.settle()
    #expect(h.dump == "A{>1:H[a c*]}")
    #expect(h.desktop.frame(of: a).width == 720)
    h.desktop.minimize(b, false)
    h.wait(0.5)
    #expect(h.tree.focusedWorkspace?.nodes.compactMap { $0.window?.title } == ["a", "b", "c"])
    #expect(h.desktop.frame(of: b) == rect(480, 0, 480, 900))
    _ = (a, c)
    h.expectSound()
}

@Test func hidingAnAppSuspendsItsWindows() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let other = h.desktop.launch("Safari")
    h.desktop.open(other, "s")
    h.desktop.open(app, "a")
    h.desktop.open(app, "b")
    h.start()
    h.desktop.hide(app)
    h.wait(0.5)
    #expect(h.dump == "A{>1:H[s*]}")
    h.desktop.unhide(app)
    h.wait(0.5)
    #expect(h.tree.focusedWorkspace?.nodes.compactMap { $0.window?.title } == ["s", "a", "b"])
    h.expectSound()
}

@Test func aNativeTabSwitchKeepsTheContainer() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let other = h.desktop.launch("Safari")
    let s = h.desktop.open(other, "s")
    let a = h.desktop.open(app, "a")
    h.start()
    #expect(h.dump == "A{>1:H[s a*]}")
    let container = h.con(a).id
    let frame = h.desktop.frame(of: a)
    let tab = h.desktop.newTab(in: a, "tab")
    h.wait(0.5)
    // One container, now holding the new tab; nothing moved.
    #expect(h.dump == "A{>1:H[s tab*]}")
    #expect(h.con(tab).id == container)
    #expect(h.desktop.frame(of: tab) == frame)
    #expect(h.desktop.frame(of: s) == rect(0, 0, 720, 900))
    h.desktop.selectTab(a)
    h.wait(0.5)
    #expect(h.dump == "A{>1:H[s a*]}")
    #expect(h.con(a).id == container)
    h.expectSound()
}

@Test func aNewWindowAtAnothersFrameIsNotHeldWhenItHasNoTabBar() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    // The app opens its next window exactly where the first one is, as some terminals do.
    let b = h.desktop.open(app, "b", frame: h.desktop.frame(of: a))
    h.settle()
    #expect(h.dump == "A{>1:H[a b*]}")
    _ = b
    h.expectSound()
}

@Test func commandTabToAHiddenWorkspaceFollowsButSelfActivationOnlyMarksUrgent() {
    let h = Harness(config: plain)
    let terminal = h.desktop.launch("Ghostty")
    let mail = h.desktop.launch("Mail")
    let m = h.desktop.open(mail, "m")
    h.start()
    h.show("2")
    let t = h.desktop.open(terminal, "t")
    h.wait(0.5)
    #expect(h.dump == "A{1:H[m] >2:H[t*]}")

    // Mail activates itself in the background: stay here, mark it urgent.
    h.input.userActedRecently = false
    h.desktop.activatesItself(mail)
    h.wait(0.5)
    #expect(h.dump == "A{1:H[m^] >2:H[t*]}")
    #expect(h.desktop.keyWindow == t)

    // The user switches to Mail: go there.
    h.input.userActedRecently = true
    h.desktop.switchTo(mail)
    h.wait(0.5)
    #expect(h.dump == "A{>1:H[m*] 2:H[t]}")
    #expect(h.desktop.keyWindow == m)
    #expect(h.desktop.onScreen() == [m])
    h.expectSound()
}

@Test func clickingAnotherWindowIsAdopted() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    h.start()
    #expect(h.dump == "A{>1:H[a b*]}")
    h.desktop.clearLog()
    h.desktop.click(a)
    h.wait(0.5)
    #expect(h.dump == "A{>1:H[a* b]}")
    // macOS already had it focused: ring did not ask again.
    #expect(!h.desktop.log.contains { $0.hasPrefix("focus") })
    _ = b
    h.expectSound()
}

@Test func aFloatingWindowDraggedByTheUserKeepsItsNewPlace() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    h.desktop.open(app, "a")
    let d = h.desktop.open(app, "dialog", frame: rect(200, 200, 300, 200)) { $0.subrole = "AXDialog" }
    h.start()
    #expect(h.dump == "A{>1:H[a | dialog*]}")
    h.desktop.clearLog()
    h.pressMouse(at: CGPoint(x: 350, y: 210))
    h.desktop.setFrame(d, rect(400, 300, 300, 200))
    h.settle()
    h.desktop.setFrame(d, rect(500, 350, 300, 200))
    h.settle()
    h.releaseMouse()
    #expect(h.con(d).floatingWrapper?.rect == rect(500, 350, 300, 200))
    #expect(h.desktop.frame(of: d) == rect(500, 350, 300, 200))
    // Nothing was written to it.
    #expect(!h.desktop.log.contains { $0.hasPrefix("frame \(d)") })
    h.expectSound()
}

@Test func aFloatingWindowMovedTwiceBeforeCommitDoesNotCompoundItsOffset() {
    let h = Harness(config: "default_border normal 2\ndefault_floating_border normal 2\n")
    let app = h.desktop.launch("Ghostty")
    h.desktop.open(app, "a")
    let d = h.desktop.open(app, "dialog", frame: rect(200, 200, 300, 200)) { $0.subrole = "AXDialog" }
    h.start()
    let startFrame = h.desktop.frame(of: d)
    h.pressMouse(at: CGPoint(x: startFrame.midX, y: startFrame.minY + 10))
    h.desktop.setFrame(d, rect(460, 300, startFrame.width, startFrame.height))
    h.settle()
    h.desktop.isLeftMouseDown = false
    h.input.onAction?(.leftMouseUp(at: h.desktop.cursor))
    h.desktop.setFrame(d, rect(500, 350, startFrame.width, startFrame.height))
    h.wm.frameChanged(d)
    h.settle()
    #expect(h.desktop.frame(of: d) == rect(500, 350, startFrame.width, startFrame.height))
    h.expectSound()
}

@Test func aModifierDragOfAFloatingWindowIsNotResetByACommitMidDrag() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    h.desktop.open(app, "a")
    let d = h.desktop.open(app, "dialog", frame: rect(200, 200, 300, 200)) { $0.subrole = "AXDialog" }
    h.start()
    h.input.onAction?(.dragBegan(.move, at: CGPoint(x: 350, y: 250)))
    h.input.onAction?(.dragMoved(.move, to: CGPoint(x: 550, y: 350)))
    h.settle()
    #expect(h.desktop.frame(of: d) == rect(400, 300, 300, 200))
    h.input.onAction?(.dragEnded(.move, at: CGPoint(x: 550, y: 350)))
    h.settle()
    #expect(h.con(d).floatingWrapper?.rect == rect(400, 300, 300, 200))
    #expect(h.desktop.frame(of: d) == rect(400, 300, 300, 200))
    h.expectSound()
}

@Test func aFloatingModifierDragIgnoresInFlightFrameEventsAfterRelease() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    h.desktop.open(app, "a")
    let d = h.desktop.open(app, "dialog", frame: rect(200, 200, 300, 200)) { $0.subrole = "AXDialog" }
    h.start()
    h.desktop.accessibility.answerDelay = 0.05
    h.input.onAction?(.dragBegan(.move, at: CGPoint(x: 350, y: 250)))
    h.input.onAction?(.dragMoved(.move, to: CGPoint(x: 550, y: 350)))
    h.input.onAction?(.dragEnded(.move, at: CGPoint(x: 650, y: 400)))
    h.desktop.setFrame(d, rect(400, 300, 300, 200))
    h.wm.frameChanged(d)
    h.wait(0.1)
    #expect(h.con(d).floatingWrapper?.rect == rect(500, 350, 300, 200))
    #expect(h.desktop.frame(of: d) == rect(500, 350, 300, 200))
    h.expectSound()
}

@Test func aTiledWindowThatAnAppMovesIsPutBackButNotForever() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    let tile = h.desktop.frame(of: a)
    h.desktop.setFrame(a, rect(50, 50, 500, 400))
    h.settle()
    #expect(h.desktop.frame(of: a) == tile)
    // An app that keeps moving it gets its way after a few rounds instead of a fight without end.
    for _ in 0..<8 {
        h.desktop.setFrame(a, rect(50, 50, 500, 400))
        h.settle()
    }
    #expect(h.desktop.frame(of: a) == rect(50, 50, 500, 400))
    h.expectSound()
}

@Test func aTiledWindowSnapsBackAfterABurstOfSelfResizes() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Terminal")
    let a = h.desktop.open(app, "a")
    h.desktop.open(app, "b")
    h.start()
    let tile = h.desktop.frame(of: a)
    for step in 1...5 {
        h.desktop.setFrame(a, rect(0, 0, tile.width + CGFloat(step * 60), tile.height + CGFloat(step * 40)))
        h.wait(0.08)
    }
    #expect(h.desktop.frame(of: a) != tile)
    h.wait(0.3)
    #expect(h.desktop.frame(of: a) == tile)
    h.expectSound()
}

@Test func anUncooperativeAppStopsBeingFoughtAfterOneTrailingAttempt() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    let badFrame = rect(50, 50, 500, 400)
    h.desktop.clearLog()
    for _ in 0..<8 {
        h.desktop.setFrame(a, badFrame)
        h.wait(0.3)
    }
    let writes = h.desktop.log.filter { $0.hasPrefix("frame \(a) ") }.count
    #expect(writes == FrameLedger.reassertLimit + 1)
    #expect(h.desktop.frame(of: a) == badFrame)
    h.expectSound()
}

@Test func aForeignResizeDuringAnInFlightWriteIsSnappedBack() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Terminal")
    let a = h.desktop.open(app, "a")
    h.desktop.open(app, "b")
    h.start()
    let tile = h.desktop.frame(of: a)
    h.desktop.accessibility.frameCallbackDelay = 0.05
    h.desktop.setFrame(a, rect(0, 0, tile.width + 120, tile.height + 80))
    h.settle()
    #expect(h.desktop.frame(of: a) == tile)
    h.wait(0.02)
    let drifted = rect(0, 0, tile.width + 240, tile.height + 160)
    h.desktop.setFrame(a, drifted)
    h.settle()
    #expect(h.desktop.frame(of: a) == drifted)
    h.wait(0.1)
    #expect(h.desktop.frame(of: a) == tile)
    h.expectSound()
}

@Test func anAppWithAMinimumSizeIsNotAskedAgainAndAgain() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Safari")
    let a = h.desktop.open(app, "a") { $0.minSize = CGSize(width: 900, height: 300) }
    let b = h.desktop.open(app, "b")
    h.start()
    #expect(h.desktop.frame(of: a).width == 900)
    h.desktop.clearLog()
    h.wm.scheduleCommit()
    h.settle()
    h.wm.scheduleCommit()
    h.settle()
    #expect(!h.desktop.log.contains { $0.hasPrefix("frame") })
    _ = b
    h.expectSound()
}

@Test func withoutSpacesHiddenWindowsAreHiddenOrParkedAtACorner() {
    let h = Harness(config: plain)
    h.desktop.capabilities.moveToSpace = false
    h.desktop.capabilities.createSpace = false
    let soloApp = h.desktop.launch("Spotify")
    let solo = h.desktop.open(soloApp, "solo")
    let splitApp = h.desktop.launch("Ghostty")
    let a = h.desktop.open(splitApp, "a")
    h.start()
    h.show("2")
    _ = h.desktop.open(splitApp, "b")
    h.wait(0.5)
    #expect(h.desktop.apps[soloApp]?.hidden == true)
    #expect(h.desktop.frame(of: a).origin == CGPoint(x: 1439, y: 899))
    #expect(h.desktop.space(of: a) == 1)
    h.show("1")
    h.wait(0.5)
    #expect(h.desktop.apps[soloApp]?.hidden == false)
    #expect(h.desktop.frame(of: a) == rect(720, 0, 720, 900))
    #expect(h.desktop.frame(of: solo) == rect(0, 0, 720, 900))
    h.expectSound()
}

@Test func aHungAppDoesNotHoldUpTheOthers() {
    let h = Harness(config: plain)
    let good = h.desktop.launch("Ghostty")
    let bad = h.desktop.launch("Slack")
    let a = h.desktop.open(good, "a")
    let s = h.desktop.open(bad, "s")
    h.start()
    h.desktop.setHung(bad, true)
    h.show("2")
    h.show("1")
    // Both are back on screen at once: Spaces need no app. The good app's frames are right.
    #expect(h.desktop.onScreen().sorted() == [a, s].sorted())
    #expect(h.desktop.frame(of: a) == rect(0, 0, 720, 900))
    h.expectSound()
}

@Test func theVisibleWorkspaceStaysWhenTheDockGoesToAnotherSpace() {
    let h = Harness(config: staged)
    let other = h.desktop.addSpace()
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    let stage = h.stage("1")!
    // Mission Control, or a swipe: the Dock takes the display to another of its Spaces.
    h.desktop.show(space: other)
    h.wait(0.1)
    #expect(h.desktop.space(of: a) == stage)
    #expect(h.desktop.onScreen() == [a])
    h.wait(1.5)
    #expect(h.home() == other)
    #expect(h.desktop.space(of: a) == stage)
    #expect(h.desktop.onScreen() == [a])
    #expect(h.desktop.displays[0].shown == other)
    h.expectSound()
}

@Test func withoutStagesTheVisibleWorkspaceFollowsTheUserToAnotherSpace() {
    let h = Harness(config: plain + "hide_method space\n")
    let other = h.desktop.addSpace()
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    #expect(h.desktop.space(of: a) == 1)
    h.desktop.show(space: other)
    h.wait(0.2)
    #expect(h.home() == other)
    #expect(h.desktop.space(of: a) == other)
    #expect(h.desktop.onScreen() == [a])
    h.expectSound()
}

@Test func aDisplayTakenToAWorkspacesSpaceShowsThatWorkspace() {
    // On a macOS where the Dock lists the Spaces ring made, the user can walk into one.
    let h = Harness(config: staged)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    h.run("workspace 2")
    _ = h.desktop.open(app, "b")
    h.wait(1)
    #expect(h.dump == "A{1:H[a] >2:H[b*]}")
    h.desktop.show(space: h.stage("1")!)
    h.wait(1)
    #expect(h.dump == "A{>1:H[a*] 2:H[b]}")
    #expect(h.desktop.onScreen() == [a])
    #expect(h.desktop.keyWindow == a)
    h.expectSound()
}

@Test func switchingQuicklyBackAndForthEndsWhereTheLastCommandSaid() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    h.run("workspace 2")
    _ = h.desktop.open(app, "b")
    h.wait(1)
    for _ in 0..<5 {
        h.run("workspace 1")
        h.run("workspace 2")
    }
    h.run("workspace 1")
    h.wait(2)
    #expect(h.dump == "A{>1:H[a*] 2:H[b]}")
    #expect(h.desktop.onScreen() == [a])
    #expect(h.desktop.displays[0].shown == h.home())
    h.expectSound()
}

@Test func turningStagesOffInTheConfigBringsTheWindowsToTwoSpaces() {
    let h = Harness(config: staged)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    h.run("workspace 2")
    let b = h.desktop.open(app, "b")
    h.wait(2)
    #expect(h.stage("1") != nil && h.stage("2") != nil)
    h.wm.apply(ConfigLoader.parse(plain + "hide_method space\n", path: "/config", fileSystem: .inMemory([:])))
    h.wait(3)
    #expect(h.stage("1") == nil && h.stage("2") == nil)
    #expect(h.desktop.onScreen() == [b])
    #expect(h.desktop.space(of: b) == h.home() && h.desktop.space(of: a) == h.backstage())
    #expect(h.desktop.displays[0].shown == h.home())
    // What the stages were made for is gone with them.
    #expect(h.desktop.made == [h.backstage()!])
    h.run("workspace 1")
    #expect(h.desktop.onScreen() == [a])
    // And back on.
    h.wm.apply(ConfigLoader.parse(staged, path: "/config", fileSystem: .inMemory([:])))
    h.wait(3)
    #expect(h.stage("1") != nil && h.desktop.space(of: a) == h.stage("1"))
    #expect(h.desktop.onScreen() == [a])
    h.expectSound()
}

@Test func bordersStayWithTheirWorkspaceAndASwitchPutsNoneBackInOrder() {
    let h = Harness(config: "default_border pixel 2\nhide_method stage\n")
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    h.start()
    h.run("workspace 2")
    let c = h.desktop.open(app, "c")
    h.wait(1)
    #expect(h.overlays.pinsToSpaces)
    // The hidden workspace's borders are kept, marked as not on screen; the shown one's are on screen.
    #expect(Set(h.overlays.borders.filter(\.isOnScreen).map(\.window)) == [c])
    #expect(Set(h.overlays.borders.filter { !$0.isOnScreen }.map(\.window)) == [a, b])
    let restacks = h.overlays.restacks
    h.run("workspace 1")
    h.desktop.clearLog()
    h.run("workspace 2")
    h.run("workspace 1")
    #expect(Set(h.overlays.borders.filter(\.isOnScreen).map(\.window)) == [a, b])
    #expect(h.overlays.restacks == restacks)
    // Not a window of any kind changed Space, ring's own included.
    #expect(!h.desktop.log.contains { $0.hasPrefix("move") })
    // A change of focus is a change of order, and that is put right.
    h.run("focus left")
    #expect(h.overlays.restacks == restacks + 1)
    h.expectSound()
}

@Test func aFullscreenAppsSpaceHasNoWorkspaceOverIt() {
    let h = Harness(config: staged)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    h.start()
    h.wait(0.5)
    let stage = h.stage("1")!
    h.desktop.enterNativeFullscreen(b)
    h.wait(0.6)
    // The display is on the full-screen Space. The workspace is slid away and nothing is made current.
    #expect(h.desktop.away.contains(stage))
    #expect(h.desktop.displays[0].shown == h.desktop.space(of: b))
    h.desktop.exitNativeFullscreen(b, restoredFrame: rect(100, 100, 600, 400))
    h.wait(1)
    #expect(!h.desktop.away.contains(stage))
    #expect(h.desktop.onScreen().sorted() == [a, b].sorted())
    #expect(h.desktop.space(of: b) == stage && h.desktop.space(of: a) == stage)
    #expect(h.desktop.displays[0].shown == h.home())
    h.expectSound()
}

@Test func stoppingBringsEveryWindowBackAndRemovesTheSpacesItMade() {
    let h = Harness(config: staged)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    h.show("2")
    let b = h.desktop.open(app, "b")
    h.wait(2)
    #expect(h.desktop.made.count >= 3)
    var left = false
    h.wm.release { left = true }
    // Asked for is not done: it is over when WindowServer shows it.
    #expect(!left)
    h.wait(0.5)
    #expect(left)
    #expect(h.desktop.onScreen().sorted() == [a, b].sorted())
    #expect(h.desktop.displays[0].spaces.map(\.id) == [1])
    #expect(h.desktop.displays[0].shown == 1)
    #expect(h.desktop.made.isEmpty)
    #expect(h.desktop.violations.isEmpty)
}

@Test func startingUpLeavesFocusWhereItIs() {
    let h = Harness(config: plain)
    // Apps take a while to say what their windows are; the first layout pass comes before they have.
    h.desktop.accessibility.answerDelay = 0.08
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    h.wm.start()
    h.wait(1)
    #expect(h.dump == "A{>1:H[a b*]}")
    #expect(h.desktop.keyWindow == b)
    // Nothing was focused by ring: not the desktop while the tree was still empty, not a window after.
    #expect(!h.desktop.log.contains { $0.hasPrefix("focus") })
    _ = a
    h.expectSound()
}

@Test func startingOnADesktopWithNothingToManageDoesNotTakeTheKeyboard() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Spotlight")
    // A panel: not a window ring manages.
    h.desktop.open(app, "panel") { $0.level = 25 }
    h.wm.start()
    h.wait(4)
    #expect(h.dump == "A{>1:H[]*}")
    #expect(h.desktop.frontPID == app)
    #expect(!h.desktop.log.contains { $0.hasPrefix("focus") })
    h.expectSound()
}

@Test func anAppThatAnswersLateIsStillTakenIn() {
    let h = Harness(config: plain)
    let quick = h.desktop.launch("Ghostty")
    let slow = h.desktop.launch("Slack")
    let a = h.desktop.open(slow, "s")
    let b = h.desktop.open(quick, "t")
    h.desktop.setHung(slow, true)
    h.wm.start()
    h.wait(5)
    // Startup did not wait for it.
    #expect(h.dump == "A{>1:H[t*]}")
    h.desktop.setHung(slow, false)
    h.wait(40)
    #expect(h.tree.con(window: a) != nil)
    _ = b
    h.expectSound()
}

@Test func aRestartKeepsTheTreeAndMovesNothing() throws {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let other = h.desktop.launch("Safari")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    let s = h.desktop.open(other, "s")
    h.start()
    h.run("split v")
    h.run("workspace 2")
    let c = h.desktop.open(app, "c")
    h.wait(0.5)
    h.run("[title=\"^b$\"] move container to workspace 3, mark keep")
    h.run("[title=\"^a$\"] mark --add mini, border pixel 3")
    let kept = h.con(a).id
    h.desktop.minimize(a)
    h.wait(2)
    let before = h.dump
    let spaces = [a, b, c, s].map { h.desktop.space(of: $0) }
    let frames = [b, c, s].map { h.desktop.frame(of: $0) }

    // What ring writes to disk on `restart`, through the same codec.
    let stages = h.wm.stages
    let saved = try h.saved()
    h.wm.stop()
    h.settle()
    h.desktop.clearLog()

    // A new window manager on the same desktop, started from what was saved.
    let next = Harness(continuing: h, config: plain)
    next.wm.start(restored: try next.restored(saved))
    next.wait(1)
    #expect(next.dump == before)
    #expect(next.wm.stages == stages)
    #expect([a, b, c, s].map { next.desktop.space(of: $0) } == spaces)
    #expect([b, c, s].map { next.desktop.frame(of: $0) } == frames)
    #expect(next.tree.con(mark: "keep")?.window?.id == b)
    // Nothing was moved, resized or made on the way.
    #expect(!next.desktop.log.contains { $0.hasPrefix("move") || $0.hasPrefix("frame") || $0.hasPrefix("create") })
    // The minimized window is still known and comes back to its place, in the container it had.
    next.desktop.minimize(a, false)
    next.wait(0.5)
    #expect(next.tree.con(window: a)?.workspace?.name == "1")
    #expect(next.con(a).id == kept && next.con(a).marks == ["mini"])
    #expect(next.con(a).borderStyle == .pixel && next.con(a).borderWidth == 3)
    next.expectSound()

    // A window that closed while ring was not running is not in the new tree.
    let saved2 = try next.saved()
    next.wm.stop()
    next.desktop.close(c)
    let third = Harness(continuing: next, config: plain)
    third.wm.start(restored: try third.restored(saved2))
    third.wait(1)
    #expect(third.tree.con(window: c) == nil)
    #expect(third.tree.con(window: b) != nil)
    third.expectSound()
}

@Test func spacesLeftFromBeforeALoginAreRemovedAndTheirWindowsKept() {
    let earlier = Harness(config: staged)
    let earlierApp = earlier.desktop.launch("Ghostty")
    earlier.desktop.open(earlierApp, "a")
    earlier.start()
    earlier.show("2")
    earlier.desktop.open(earlierApp, "b")
    earlier.wait(2)
    let leftovers = earlier.desktop.displays[0].spaces.filter { !$0.uuid.isEmpty }
    #expect(leftovers.count > 3)

    let renumbered = leftovers.enumerated().map { SpaceEntry(id: UInt64($0.offset) + 10, uuid: $0.element.uuid) }
    let users = SpaceEntry(id: 2, uuid: "user's")
    let h = Harness(config: plain, displays: [
        FakeDesktop.Display(key: "A", frame: rect(0, 0, 1440, 900), spaces: [SpaceEntry(id: 1), users] + renumbered, shown: 1),
    ])
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b") { $0.space = renumbered[0].id }
    h.wm.stages = Stages(createdUUIDs: earlier.wm.stages.createdUUIDs)
    h.start()
    h.wait(5)

    let remaining = h.desktop.displays[0].spaces.map(\.id)
    #expect(remaining.contains(1) && remaining.contains(2))
    #expect(renumbered.allSatisfy { !remaining.contains($0.id) })
    #expect(h.tree.con(window: a)?.workspace?.name == "1")
    #expect(h.tree.con(window: b)?.workspace?.name == "3")
    h.expectSound()
}

// MARK: Dragging

@Test func aTiledWindowResizedByItsEdgeChangesItsShareOfTheSplit() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    h.start()
    #expect(h.desktop.frame(of: b) == rect(720, 0, 720, 900))
    // The edge is taken hold of from just outside the window.
    h.pressMouse(at: CGPoint(x: 717, y: 400))
    h.desktop.setFrame(b, rect(600, 0, 840, 900))
    h.settle()
    // Nothing is written to it while the button is down.
    #expect(h.desktop.frame(of: b) == rect(600, 0, 840, 900))
    h.desktop.cursor = CGPoint(x: 600, y: 400)
    h.releaseMouse()
    #expect(h.desktop.frame(of: a) == rect(0, 0, 600, 900))
    #expect(h.desktop.frame(of: b) == rect(600, 0, 840, 900))
    h.expectSound()
}

@Test func aWindowThatResizesItselfWhileTheButtonIsHeldElsewhereIsNotDragged() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let other = h.desktop.launch("Safari")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(other, "b")
    h.start()
    h.show("2")
    let c = h.desktop.open(other, "c")
    h.wait(0.5)
    h.show("1")
    let before = h.dump
    let tile = h.desktop.frame(of: b), hidden = h.desktop.frame(of: c)
    // The user holds the button inside the first window, selecting text.
    h.pressMouse(at: CGPoint(x: 300, y: 400))
    // Meanwhile the app of the second resizes it, and a window of a hidden workspace too.
    h.desktop.setFrame(b, rect(800, 100, 500, 400))
    h.desktop.setFrame(c, rect(100, 100, 500, 400))
    h.settle()
    // Each is put back at once, as with no button down, and neither counts as dragged.
    #expect(h.desktop.frame(of: b) == tile)
    #expect(h.desktop.frame(of: c) == hidden)
    #expect(h.wm.dragged.isEmpty)
    h.desktop.cursor = CGPoint(x: 100, y: 400)
    h.releaseMouse()
    // Letting go drops nothing where the pointer is and changes no split.
    #expect(h.dump == before)
    #expect(h.desktop.frame(of: a) == rect(0, 0, 720, 900) && h.desktop.frame(of: b) == tile)
    h.expectSound()
}

@Test func aPressThatWasNotSeenIsTakenToBeWhereThePointerIs() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    h.start()
    // The event tap was off as the button went down on the second window's title bar: only the button's
    // state is known, and the pointer, which has moved along with the window.
    h.desktop.isLeftMouseDown = true
    h.desktop.cursor = CGPoint(x: 940, y: 50)
    h.desktop.setFrame(b, rect(760, 40, 720, 900))
    h.desktop.setFrame(a, rect(10, 10, 500, 400))
    h.settle()
    // The window under the pointer is the user's to move; the other one moved by itself and is put back.
    #expect(h.wm.dragged == [b])
    #expect(h.desktop.frame(of: a) == rect(0, 0, 720, 900))
    h.releaseMouse()
    #expect(h.wm.dragged.isEmpty && h.wm.held == nil)
    h.expectSound()
}

@Test func aReleaseThatWasNotSeenFinishesTheDragAtCursor() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.desktop.open(app, "b")
    h.start()
    h.pressMouse(at: CGPoint(x: 400, y: 10))
    h.desktop.setFrame(a, rect(800, 60, 720, 900))
    h.desktop.cursor = CGPoint(x: 1200, y: 70)
    h.settle()
    #expect(h.wm.dragged == [a])
    h.desktop.isLeftMouseDown = false
    h.wait(WindowManager.heartbeatInterval + 1)
    #expect(h.wm.dragged.isEmpty && h.wm.held == nil)
    #expect(h.dump == "A{>1:V[a* b]}")
    #expect(h.desktop.frame(of: a) == rect(0, 0, 1440, 450))
    h.expectSound()
}

private func dualMonitorDisplays() -> [FakeDesktop.Display] {
    [
        FakeDesktop.Display(key: "A", frame: rect(0, 0, 1512, 982), spaces: [SpaceEntry(id: 1)], shown: 1),
        FakeDesktop.Display(key: "B", frame: rect(1512, 0, 1920, 1080), spaces: [SpaceEntry(id: 2)], shown: 2),
    ]
}

@Test(arguments: ["", "hide_method corner\n"])
func draggingATiledWindowAcrossMonitorsDropsItEvenWhenResized(extraConfig: String) {
    let h = Harness(config: plain + extraConfig, displays: dualMonitorDisplays())
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a", display: 0)
    h.start()
    #expect(h.con(a).workspace?.outputCon?.name == "A")

    h.pressMouse(at: CGPoint(x: 400, y: 10))
    h.desktop.setFrame(a, rect(1700, 100, 1200, 800))
    h.desktop.cursor = CGPoint(x: 2000, y: 120)
    h.settle()
    #expect(h.wm.dragged == [a])

    h.releaseMouse()
    #expect(h.con(a).workspace?.outputCon?.name == "B")
    #expect(h.desktop.frame(of: a) == rect(1512, 0, 1920, 1080))
    h.expectSound()
}

@Test func droppingATiledWindowOntoAFloatingWindowOnAnotherMonitorMovesItToThatWorkspace() {
    let h = Harness(config: plain + "hide_method corner\n", displays: dualMonitorDisplays())
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a", display: 0)
    let b = h.desktop.open(app, "b", display: 0)
    let dialog = h.desktop.open(app, "dialog", frame: rect(1700, 200, 500, 400), display: 1) { $0.subrole = "AXDialog" }
    h.desktop.click(a)
    h.start()
    #expect(h.con(a).workspace?.outputCon?.name == "A")
    #expect(h.con(b).workspace?.outputCon?.name == "A")
    #expect(h.con(dialog).isInsideFloating)
    #expect(h.con(dialog).workspace?.outputCon?.name == "B")

    h.pressMouse(at: CGPoint(x: 200, y: 10))
    h.desktop.setFrame(a, rect(1750, 250, 756, 982))
    h.desktop.cursor = CGPoint(x: 1900, y: 350)
    h.settle()
    h.releaseMouse()

    #expect(h.con(a).workspace?.outputCon?.name == "B")
    #expect(h.con(a).workspace === h.con(dialog).workspace)
    #expect(h.desktop.frame(of: a) == rect(1512, 0, 1920, 1080))
    _ = b
    h.expectSound()
}

@Test func tearingOffABrowserTabAndDraggingItToAnotherMonitorPlacesItThere() {
    let h = Harness(config: plain + "hide_method corner\n", displays: dualMonitorDisplays())
    let browser = h.desktop.launch("Chrome")
    let main = h.desktop.open(browser, "main", display: 0)
    h.start()
    #expect(h.con(main).workspace?.outputCon?.name == "A")

    h.pressMouse(at: CGPoint(x: 400, y: 20))
    h.desktop.cursor = CGPoint(x: 450, y: 50)
    let detached = h.desktop.open(browser, "tab", frame: rect(300, 40, 800, 600), display: 0)
    h.settle()
    #expect(h.wm.records[detached]?.isDragged == true)
    #expect(h.wm.dragged.contains(detached))
    #expect(h.desktop.frame(of: detached) == rect(300, 40, 800, 600))

    h.desktop.cursor = CGPoint(x: 1900, y: 120)
    h.desktop.setFrame(detached, rect(1700, 100, 1100, 700))
    h.settle()
    #expect(h.desktop.frame(of: detached) == rect(1700, 100, 1100, 700))

    h.releaseMouse()
    #expect(h.con(main).workspace?.outputCon?.name == "A")
    #expect(h.con(detached).workspace?.outputCon?.name == "B")
    #expect(h.desktop.frame(of: detached) == rect(1512, 0, 1920, 1080))
    h.expectSound()
}

@Test func aNewWindowOpeningOnAnUnfocusedMonitorWithTheCursorThereStaysOnThatMonitor() {
    let h = Harness(config: plain + "hide_method corner\n", displays: dualMonitorDisplays())
    let browser = h.desktop.launch("Chrome")
    let main = h.desktop.open(browser, "main", display: 0)
    h.start()
    #expect(h.tree.focusedOutput?.name == "A")

    h.desktop.cursor = CGPoint(x: 2000, y: 300)
    let detached = h.desktop.open(browser, "detached", frame: rect(1700, 150, 800, 600), display: 1)
    h.settle()

    #expect(h.con(main).workspace?.outputCon?.name == "A")
    #expect(h.con(detached).workspace?.outputCon?.name == "B")
    #expect(h.desktop.frame(of: detached) == rect(1512, 0, 1920, 1080))
    h.expectSound()
}

@Test func leftMouseDownBeforeButtonStateUpdatesStartsAndTracksDrag() {
    let h = Harness(config: plain, displays: dualMonitorDisplays())
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a", display: 0)
    h.start()

    h.desktop.isLeftMouseDown = false
    h.desktop.cursor = CGPoint(x: 400, y: 10)
    h.input.onAction?(.leftMouseDown(at: CGPoint(x: 400, y: 10)))
    #expect(h.wm.held == [a])

    h.desktop.isLeftMouseDown = true
    h.desktop.cursor = CGPoint(x: 2000, y: 120)
    h.desktop.setFrame(a, rect(1700, 100, 1200, 800))
    h.settle()
    #expect(h.wm.dragged == [a])

    h.releaseMouse()
    #expect(h.con(a).workspace?.outputCon?.name == "B")
    #expect(h.desktop.frame(of: a) == rect(1512, 0, 1920, 1080))
    h.expectSound()
}

@Test func leftMouseUpBeforeButtonStateClearsDropsWindowAcrossMonitors() {
    let h = Harness(config: plain, displays: dualMonitorDisplays())
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a", display: 0)
    h.start()

    h.pressMouse(at: CGPoint(x: 400, y: 10))
    h.desktop.setFrame(a, rect(1700, 100, 1200, 800))
    h.desktop.cursor = CGPoint(x: 2000, y: 120)
    h.settle()
    #expect(h.wm.dragged == [a])

    h.input.onAction?(.leftMouseUp(at: CGPoint(x: 2000, y: 120)))
    #expect(h.wm.held == nil && h.wm.dragged.isEmpty)
    h.desktop.isLeftMouseDown = false
    h.settle()
    #expect(h.wm.held == nil && h.wm.dragged.isEmpty)
    #expect(h.con(a).workspace?.outputCon?.name == "B")
    #expect(h.desktop.frame(of: a) == rect(1512, 0, 1920, 1080))
    h.expectSound()
}

@Test func fastDragReleasedBeforeFrameChangedDropsWindowOnTargetMonitor() {
    let h = Harness(config: plain, displays: dualMonitorDisplays())
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a", display: 0)
    h.start()

    h.pressMouse(at: CGPoint(x: 400, y: 10))
    h.desktop.setFrame(a, rect(1700, 100, 1200, 800))
    h.desktop.cursor = CGPoint(x: 2000, y: 120)
    #expect(h.wm.dragged.isEmpty)

    h.releaseMouse()
    #expect(h.wm.held == nil && h.wm.dragged.isEmpty)
    #expect(h.con(a).workspace?.outputCon?.name == "B")
    #expect(h.desktop.frame(of: a) == rect(1512, 0, 1920, 1080))
    h.expectSound()
}

@Test func frameChangedAndSyncAfterMouseReleaseBeforeLeftMouseUpStillDropAcrossMonitors() {
    let h = Harness(config: plain, displays: dualMonitorDisplays())
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a", display: 0)
    h.start()

    h.pressMouse(at: CGPoint(x: 400, y: 10))
    h.desktop.setFrame(a, rect(1700, 100, 1200, 800))
    h.desktop.cursor = CGPoint(x: 2000, y: 120)
    h.settle()
    #expect(h.wm.dragged == [a])

    h.desktop.isLeftMouseDown = false
    h.desktop.setFrame(a, rect(1702, 100, 1200, 800))
    h.settle()
    #expect(h.wm.held == nil && h.wm.dragged.isEmpty)
    #expect(h.con(a).workspace?.outputCon?.name == "B")
    #expect(h.desktop.frame(of: a) == rect(1512, 0, 1920, 1080))

    h.input.onAction?(.leftMouseUp(at: CGPoint(x: 2000, y: 120)))
    h.settle()
    #expect(h.con(a).workspace?.outputCon?.name == "B")

    h.pressMouse(at: CGPoint(x: 2000, y: 10))
    h.desktop.setFrame(a, rect(100, 100, 1000, 700))
    h.desktop.cursor = CGPoint(x: 400, y: 120)
    h.settle()
    #expect(h.wm.dragged == [a])

    h.desktop.isLeftMouseDown = false
    h.wm.sync()
    h.settle()
    #expect(h.con(a).workspace?.outputCon?.name == "A")
    #expect(h.desktop.frame(of: a) == rect(0, 0, 1512, 982))
    h.expectSound()
}

// MARK: WindowServer not answering

@Test func aLookAtTheWindowsThatGetsNoAnswerLosesNothing() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    h.start()
    h.run("split v")
    h.show("2")
    let c = h.desktop.open(app, "c")
    h.wait(1)
    let before = h.dump
    let spaces = [a, b, c].map { h.desktop.space(of: $0) }
    h.desktop.clearLog()

    h.desktop.windowsUnreadable = true
    h.wm.scheduleSync()
    h.wait(12)
    #expect(h.dump == before)
    #expect(Set(h.wm.records.keys) == [a, b, c])
    #expect(!h.desktop.log.contains { $0.hasPrefix("move") || $0.hasPrefix("frame") })

    // With an answer again, a window that closed meanwhile leaves, and nothing else changes.
    h.desktop.close(c)
    h.desktop.windowsUnreadable = false
    h.wait(6)
    #expect(h.tree.con(window: c) == nil)
    #expect(h.tree.con(window: a)?.workspace?.name == "1" && h.tree.con(window: b)?.workspace?.name == "1")
    #expect([a, b].map { h.desktop.space(of: $0) } == Array(spaces.prefix(2)))
    h.expectSound()
}

@Test func aRestoredTreeSurvivesAStartWithoutAnAnswer() throws {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    h.show("2")
    let b = h.desktop.open(app, "b")
    h.wait(1)
    let before = h.dump
    let saved = try h.saved()
    h.wm.stop()
    h.settle()

    let next = Harness(continuing: h, config: plain)
    next.desktop.windowsUnreadable = true
    next.wm.start(restored: try next.restored(saved))
    // Well past the time the apps are given to describe their windows.
    next.wait(8)
    #expect(next.dump == before)
    #expect(next.wm.isStartingUp)
    next.desktop.windowsUnreadable = false
    next.wait(6)
    #expect(next.dump == before)
    #expect(!next.wm.isStartingUp)
    #expect(next.tree.con(window: a) != nil && next.tree.con(window: b) != nil)
    next.expectSound()
}

@Test func aLookAtTheDisplaysThatGetsNoAnswerKeepsEverySpace() {
    for emptyList in [false, true] {
        let h = Harness(config: staged)
        let app = h.desktop.launch("Ghostty")
        let a = h.desktop.open(app, "a")
        h.start()
        h.show("2")
        let b = h.desktop.open(app, "b")
        h.wait(2)
        let stages = h.wm.stages
        let made = h.desktop.made
        #expect(h.home() == 1 && h.stage("1") != nil && h.stage("2") != nil)
        h.desktop.clearLog()

        // No answer, or an answer with no display in it: the lid shut with nothing plugged in.
        if emptyList { h.desktop.unlistedDisplays = ["A"] } else { h.desktop.spacesUnreadable = true }
        h.wm.displaysChanged()
        h.wait(12)
        #expect(h.wm.stages == stages)
        h.desktop.unlistedDisplays = []
        h.desktop.spacesUnreadable = false
        h.wm.displaysChanged()
        h.wait(12)
        // Nothing was forgotten, so nothing was made anew and home is still the Dock's Space.
        #expect(h.wm.stages == stages)
        #expect(h.desktop.made == made)
        #expect(!h.desktop.log.contains { $0.hasPrefix("create") || $0.hasPrefix("destroy") || $0.hasPrefix("move") })
        #expect(h.desktop.onScreen() == [b])

        // And on the way out every window goes to the Dock's Space, not to one of ring's.
        h.wm.release {}
        h.wait(0.5)
        #expect([a, b].map { h.desktop.space(of: $0) } == [1, 1])
        #expect(h.desktop.displays[0].shown == 1 && h.desktop.made.isEmpty)
        #expect(h.desktop.violations.isEmpty)
    }
}

@Test func aDisplayMissingFromTheListForAMomentKeepsItsSpaces() {
    let displays = [FakeDesktop.Display(key: "A", frame: rect(0, 0, 1440, 900), spaces: [SpaceEntry(id: 1)], shown: 1),
                    FakeDesktop.Display(key: "B", frame: rect(1440, 0, 1440, 900), spaces: [SpaceEntry(id: 2)], shown: 2)]
    let h = Harness(config: staged, displays: displays)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b", display: 1)
    h.start()
    h.wait(2)
    let stages = h.wm.stages
    #expect(stages.stage.count == 2 && stages.home == ["A": 1, "B": 2])
    let spaces = [a, b].map { h.desktop.space(of: $0) }
    h.desktop.clearLog()

    h.desktop.unlistedDisplays = ["B"]
    h.wm.refreshSpaces()
    h.wm.scheduleCommit()
    h.wait(3)
    #expect(h.wm.stages == stages)
    h.desktop.unlistedDisplays = []
    h.wm.refreshSpaces()
    h.wm.scheduleCommit()
    h.wait(3)
    #expect(h.wm.stages == stages)
    #expect([a, b].map { h.desktop.space(of: $0) } == spaces)
    #expect(!h.desktop.log.contains { $0.hasPrefix("create") || $0.hasPrefix("destroy") || $0.hasPrefix("move") })
    h.expectSound()
}

@Test(arguments: ["space", "stage"])
func everyWindowIsReachableByNumberAfterAnExternalDisplayIsUnplugged(hideMethod: String) {
    let laptop = FakeDesktop.Display(key: "Built-in", frame: rect(0, 0, 1470, 956), spaces: [SpaceEntry(id: 1)], shown: 1)
    let external = FakeDesktop.Display(key: "DELL", frame: rect(1470, 0, 2560, 1440), spaces: [SpaceEntry(id: 2)], shown: 2)
    let h = Harness(config: plain + """
        hide_method \(hideMethod)
        workspace_scope output
        bindsym Mod1+1 workspace number 1
        bindsym Mod1+2 workspace number 2
        bindsym Mod1+Shift+2 move container to workspace number 2
        """, displays: [laptop, external])
    let rex = h.desktop.open(h.desktop.launch("Rex"), "rex")
    let t3 = h.desktop.open(h.desktop.launch("T3 Code"), "t3", display: 1)
    let zen = h.desktop.open(h.desktop.launch("Zen"), "zen", display: 1)
    let notesApp = h.desktop.launch("Notes")
    let notes = h.desktop.open(notesApp, "notes", display: 1)
    h.start()
    h.run("[title=\"zen\"] move container to workspace number 2")
    h.run("[title=\"notes\"] move container to workspace number 2")
    h.desktop.hide(notesApp)
    h.wait(1)
    #expect(h.dump.contains("DELL{") && h.dump.contains("2:2:"))

    var laptopAlone = laptop
    laptopAlone.spaces = laptop.spaces + external.spaces
    h.desktop.setDisplays([laptopAlone])
    h.wm.displaysChanged()
    h.wait(3)
    h.desktop.unhide(notesApp)
    h.wait(3)

    #expect(h.tree.workspaces.map(\.name) == ["1", "2"])
    h.press("Mod1+1")
    h.wait(1)
    #expect(Set(h.desktop.onScreen()) == [rex, t3])
    h.press("Mod1+2")
    h.wait(1)
    #expect(Set(h.desktop.onScreen()) == [zen, notes])
    h.expectSound()
}

// MARK: Mission Control

@Test func nothingIsArrangedWhileMissionControlIsUp() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    let alone = h.desktop.frame(of: a)

    h.desktop.setMissionControl(true)
    h.wait(0.3)
    #expect(h.wm.isMissionControlActive && h.overlays.isHidden)
    let b = h.desktop.open(app, "b")
    h.wait(1)
    #expect(h.desktop.frame(of: a) == alone)

    h.desktop.setMissionControl(false)
    h.wait(0.3)
    #expect(!h.wm.isMissionControlActive && !h.overlays.isHidden)
    #expect(h.tree.con(window: b) != nil)
    #expect(h.desktop.frame(of: a).width < alone.width)
    h.expectSound()
}

/// Mission Control's window comes about 150 ms after the Space whose arrival is the only word of it.
@Test func missionControlThatShowsAMomentAfterTheHintIsSeen() {
    let h = Harness(config: plain)
    h.start()
    h.desktop.setMissionControl(false)
    h.wait(0.15)
    h.desktop.isMissionControlShowing = true
    h.wait(0.4)
    #expect(h.wm.isMissionControlActive && h.overlays.isHidden)
}

@Test func oneReadingOfMissionControlDoesNotCount() {
    let h = Harness(config: plain)
    h.start()
    h.desktop.setMissionControl(true)
    h.settle()
    h.desktop.isMissionControlShowing = false
    h.wait(1)
    #expect(!h.wm.isMissionControlActive && !h.overlays.isHidden)
}

/// Nothing is arranged while Mission Control is believed to be up, so a closing nobody announced has to be
/// found by looking.
@Test func missionControlClosingUnannouncedIsNoticed() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    let alone = h.desktop.frame(of: a)
    h.desktop.setMissionControl(true)
    h.wait(0.3)
    #expect(h.wm.isMissionControlActive)

    h.desktop.isMissionControlShowing = false
    h.desktop.open(app, "b")
    h.wait(6)
    #expect(!h.wm.isMissionControlActive && !h.overlays.isHidden)
    #expect(h.desktop.frame(of: a).width < alone.width)

    // And an opening nobody announced.
    h.desktop.isMissionControlShowing = true
    h.wait(6)
    #expect(h.wm.isMissionControlActive && h.overlays.isHidden)
    h.expectSound()
}

// MARK: Borders and Spaces

private func border(_ window: UInt32) -> UInt32 { window + FakeOverlays.borderOffset }
private let bordered = "default_border pixel 2\nhide_method stage\n"

/// AppKit puts a window on the current Space a moment after it comes on screen, whatever was asked meanwhile.
@Test func aBorderThatComesUpEndsOnItsWindowsSpace() {
    let h = Harness(config: bordered)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    h.wait(0.5)
    #expect(h.desktop.panels[border(a)] == h.wm.wantedSpaces[a])
    #expect(h.strayBorders.isEmpty)
    h.expectSound()
}

/// What was reported: a border around nothing on a workspace that has no window. The border of a window
/// that was left a moment after it came on screen stayed on the Dock's Space, under every workspace.
@Test func noBorderIsLeftBehindOnAnEmptyWorkspace() {
    let h = Harness(config: bordered)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    h.show("2")
    let b = h.desktop.open(app, "b")
    h.settle()
    // On to an empty workspace before b's border has been anywhere for long.
    h.show("3")
    h.wait(0.5)
    #expect(h.desktop.onScreen().isEmpty)
    let inSight: Set<UInt64> = [h.home(), h.stage("3")].reduce(into: []) { if let space = $1 { $0.insert(space) } }
    #expect(h.desktop.panels.filter { inSight.contains($0.value) }.isEmpty)
    #expect(h.desktop.panels[border(a)] == h.stage("1") && h.desktop.panels[border(b)] == h.stage("2"))
    #expect(h.strayBorders.isEmpty)
    h.expectSound()
}

@Test func aBorderWhoseMoveWasDroppedIsMovedAgain() {
    let h = Harness(config: bordered)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    h.wait(12)
    #expect(h.desktop.panels[border(a)] == h.wm.wantedSpaces[a])
    h.desktop.droppedPanelMoves = 1
    h.desktop.clearLog()
    h.run("move container to workspace 2")
    h.wait(0.2)
    #expect(h.desktop.droppedPanelMoves == 0)
    #expect(h.desktop.panels[border(a)] == h.stage("2"))
    #expect(h.desktop.log.filter { $0.hasPrefix("move \(border(a)) ") }.count == 2)
    #expect(h.strayBorders.isEmpty)
}

/// Whatever put it there: the heartbeat finds a border that is not with its window.
@Test func aBorderFoundOnAnotherSpaceIsPutBack() {
    let h = Harness(config: bordered)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    h.show("2")
    // Long enough for everything a workspace switch sets going to be over.
    h.wait(12)
    #expect(h.desktop.panels[border(a)] == h.stage("1"))
    h.desktop.clearLog()
    h.desktop.strand(panel: border(a), on: h.home()!)
    h.wait(6)
    #expect(h.desktop.log.filter { $0.hasPrefix("move") } == ["move \(border(a)) > \(h.stage("1")!)"])
    #expect(h.desktop.panels[border(a)] == h.stage("1"))
    #expect(h.strayBorders.isEmpty)
}

@Test func aBorderThatCannotBeMovedIsNotAskedAboutWithoutEnd() {
    let h = Harness(config: bordered)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    h.wait(0.5)
    h.desktop.droppedPanelMoves = 10_000
    h.desktop.clearLog()
    h.run("move container to workspace 2")
    h.wait(4)
    let asked = h.desktop.log.filter { $0.hasPrefix("move \(border(a)) ") }.count
    // A few times at once, then with the heartbeat; never twenty times a second.
    #expect(asked >= 2 && asked <= 12, "asked \(asked) times")
    // And once it can be moved again, the next look moves it.
    h.desktop.droppedPanelMoves = 0
    h.wait(6)
    #expect(h.desktop.panels[border(a)] == h.stage("2"))
}

// MARK: Leaving

@Test func leavingIsOverWhenParkedWindowsAreBackAtTheirFrames() {
    let h = Harness(config: plain + "hide_method corner\n")
    let app = h.desktop.launch("Ghostty")
    let other = h.desktop.launch("Safari")
    let a = h.desktop.open(app, "a")
    h.start()
    h.show("2")
    let b = h.desktop.open(other, "b")
    h.wait(1)
    h.show("3")
    _ = h.desktop.open(app, "a2")
    _ = h.desktop.open(other, "b2")
    h.wait(1)
    #expect(h.desktop.frame(of: a).origin == CGPoint(x: 1439, y: 899))
    #expect(h.desktop.frame(of: b).origin == CGPoint(x: 1439, y: 899))
    // One of the apps is slow to take its frame.
    h.desktop.accessibility.answerDelay = 0.2

    var left = false
    h.wm.release { left = true }
    h.wait(0.1)
    // Whoever ends the process, or stops Accessibility, has to wait for this.
    #expect(!left)
    h.wait(0.3)
    #expect(left)
    #expect(h.desktop.frame(of: a) == rect(0, 0, 1440, 900))
    #expect(h.desktop.frame(of: b) == rect(0, 0, 1440, 900))
    #expect(h.desktop.violations.isEmpty)
}

@Test func leavingWaitsForWindowsThatAreSlowToChangeSpace() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    h.show("2")
    let b = h.desktop.open(app, "b")
    h.wait(2)
    h.desktop.minimize(b)
    h.wait(1)
    // WindowServer takes a while over a move.
    h.desktop.moveLatency = 0.3
    var left = false
    h.wm.release { left = true }
    h.wait(0.2)
    #expect(!left)
    h.wait(0.6)
    #expect(left)
    // Every window is on the Dock's Space, the minimized one too, and nothing of ring's is left.
    #expect([a, b].map { h.desktop.space(of: $0) } == [1, 1])
    #expect(h.desktop.displays[0].spaces.map(\.id) == [1] && h.desktop.displays[0].shown == 1)
    #expect(h.desktop.made.isEmpty && h.desktop.violations.isEmpty)
}

@Test func leavingDoesNotWaitForeverForAnAppThatHangs() {
    let h = Harness(config: plain + "hide_method corner\n")
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    h.show("2")
    _ = h.desktop.open(app, "b")
    h.wait(0.5)
    h.desktop.accessibility.answerDelay = 60
    var left = false
    h.wm.release(limit: 1.5) { left = true }
    h.wait(1.4)
    #expect(!left)
    h.wait(0.2)
    #expect(left)
    _ = a
}

@Test func withNothingToPutBackLeavingIsDoneAtOnce() {
    let h = Harness(config: plain + "hide_method corner\n")
    let app = h.desktop.launch("Ghostty")
    h.desktop.open(app, "a")
    h.start()
    var left = false
    h.wm.release { left = true }
    #expect(left)
}

@Test func leavingRestartsTheDockWhenItStartedOnOneOfRingsSpaces() throws {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Zen")
    let video = h.desktop.open(app, "video")
    h.start()
    h.wait(1)
    h.desktop.restartDock()
    h.wait(1)
    let saved = try h.saved()
    h.wm.stop()

    let next = Harness(continuing: h, config: plain)
    next.wm.start(restored: try next.restored(saved))
    next.wait(1)
    next.desktop.clearLog()
    next.wm.release {}
    next.wait(2)

    #expect(next.desktop.log.filter { $0 == "restart dock" }.count == 1)
    #expect(next.desktop.log.last == "restart dock")
    next.desktop.enterNativeFullscreen(video)
    next.wait(0.6)
    #expect(next.desktop.facts(video)?.isOnFullscreenSpace == true)
}

@Test func leavingKeepsTheDockThatWasThereBeforeRing() throws {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Zen")
    let video = h.desktop.open(app, "video")
    h.start()
    h.wait(1)
    let saved = try h.saved()
    h.wm.stop()

    let next = Harness(continuing: h, config: plain)
    next.wm.start(restored: try next.restored(saved))
    next.wait(1)
    next.wm.release {}
    next.wait(2)

    #expect(!next.desktop.log.contains("restart dock"))
    next.desktop.enterNativeFullscreen(video)
    next.wait(0.6)
    #expect(next.desktop.facts(video)?.isOnFullscreenSpace == true)
}

@Test func leavingKeepsTheDockWhenRingMadeNoSpaces() {
    let h = Harness(config: plain + "hide_method corner\n")
    h.start()
    h.desktop.restartDock()
    h.desktop.clearLog()
    h.wm.release {}

    #expect(!h.desktop.log.contains("restart dock"))
}

@Test func handingOverKeepsTheDockEvenWhenItIsStale() {
    let h = Harness(config: plain)
    h.start()
    h.desktop.restartDock()
    h.desktop.clearLog()
    h.wm.stop()
    h.wait(2)

    #expect(!h.desktop.log.contains("restart dock"))
}

// MARK: The scratchpad

@Test func aHiddenScratchpadWindowWhoseAppIsHiddenAndShownStaysInTheScratchpad() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let other = h.desktop.launch("Safari")
    h.desktop.open(other, "s")
    let a = h.desktop.open(app, "a")
    h.start()
    h.run("move scratchpad")
    #expect(h.con(a).workspace === h.tree.scratchpadWorkspace)
    h.desktop.hide(app)
    h.wait(0.5)
    #expect(h.tree.con(window: a) == nil)
    h.desktop.unhide(app)
    h.wait(0.5)
    #expect(h.tree.con(window: a)?.workspace === h.tree.scratchpadWorkspace)
    #expect(h.tree.workspaces.map(\.name) == ["1"])
    #expect(!h.desktop.onScreen().contains(a))
    // It is shown and hidden as before.
    #expect(h.run("scratchpad show"))
    #expect(h.desktop.onScreen().contains(a))
    #expect(h.run("scratchpad show"))
    #expect(h.con(a).workspace === h.tree.scratchpadWorkspace)
    h.expectSound()
}

@Test func aShownScratchpadWindowThatIsMinimizedAndRestoredIsStillOne() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let other = h.desktop.launch("Safari")
    h.desktop.open(other, "s")
    let a = h.desktop.open(app, "a")
    h.start()
    h.run("move scratchpad")
    h.run("scratchpad show")
    #expect(h.desktop.onScreen().contains(a))
    h.desktop.minimize(a)
    h.wait(0.5)
    h.desktop.minimize(a, false)
    h.wait(0.5)
    #expect(h.con(a).scratchpadState != .none)
    // `scratchpad show` hides it again.
    #expect(h.run("scratchpad show"))
    #expect(h.con(a).workspace === h.tree.scratchpadWorkspace)
    h.expectSound()
}

// MARK: Windows that are out for a while

@Test func aMinimizedWindowComesBackAsTheContainerItWas() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    h.start()
    h.run("[title=\"^a$\"] mark note, border pixel 4, title_format \"<b>%title</b>\"")
    let id = h.con(a).id
    h.desktop.minimize(a)
    h.wait(0.5)
    // Out of the tree: nothing matches it and nothing is laid out for it.
    #expect(h.tree.con(window: a) == nil && h.tree.con(mark: "note") == nil)
    #expect(h.desktop.frame(of: b) == rect(0, 0, 1440, 900))
    h.desktop.minimize(a, false)
    h.wait(0.5)
    let back = h.con(a)
    #expect(back.id == id)
    #expect(back.marks == ["note"] && back.borderStyle == .pixel && back.borderWidth == 4)
    #expect(back.titleFormat == "<b>%title</b>")
    #expect(h.tree.focusedWorkspace?.nodes.compactMap { $0.window?.title } == ["a", "b"])
    h.expectSound()
}

@Test func aMarkGivenAwayWhileItsWindowWasOutStaysWhereItWent() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    h.start()
    h.run("[title=\"^a$\"] mark one")
    h.desktop.minimize(a)
    h.wait(0.5)
    h.run("[title=\"^b$\"] mark one")
    h.desktop.minimize(a, false)
    h.wait(0.5)
    #expect(h.con(b).marks == ["one"] && h.con(a).marks.isEmpty)
    h.expectSound()
}

@Test func aDialogTheUserTiledIsStillTiledAfterItsAppWasHidden() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let other = h.desktop.launch("Safari")
    h.desktop.open(other, "s")
    let d = h.desktop.open(app, "dialog", frame: rect(200, 200, 300, 200)) { $0.subrole = "AXDialog" }
    h.start()
    #expect(h.con(d).isInsideFloating)
    h.run("[title=dialog] floating disable")
    #expect(!h.con(d).isInsideFloating)
    h.desktop.hide(app)
    h.wait(0.5)
    h.desktop.unhide(app)
    h.wait(0.5)
    #expect(!h.con(d).isInsideFloating)
    #expect(h.con(d).floating == .userOff)
    h.expectSound()
}

@Test func aWindowTheUserFloatedComesBackFloatingWhereItWas() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    h.start()
    h.run("[title=\"^a$\"] floating enable, resize set 500 300, move position 100 120")
    let rect = h.con(a).floatingWrapper?.rect
    #expect(h.con(a).floating == .userOn)
    h.desktop.minimize(a)
    h.wait(0.5)
    #expect(h.dump == "A{>1:H[b*]}")
    h.desktop.clearLog()
    h.desktop.minimize(a, false)
    h.wait(0.5)
    #expect(h.con(a).floating == .userOn && h.con(a).floatingWrapper?.rect == rect)
    #expect(!h.desktop.log.contains { $0 == "raise \(a)" || $0 == "focus+raise \(a)" || $0.hasPrefix("frame \(a) ") })
    _ = b
    h.expectSound()
}

@Test func unminimizingAFocusedFloatingWindowDoesNotRaiseOrRewriteItsFrame() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let other = h.desktop.launch("Safari")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(other, "b")
    h.start()
    h.run("[title=\"^b$\"] floating enable, resize set 600 400, move position 120 140")
    h.wait(0.5)
    let expected = h.desktop.frame(of: b)
    h.desktop.minimize(b)
    h.wait(0.5)
    h.desktop.clearLog()
    h.desktop.minimize(b, false)
    h.wait(0.5)
    #expect(h.con(b).floating == .userOn)
    #expect(h.desktop.frame(of: b) == expected)
    #expect(!h.desktop.log.contains { $0 == "raise \(b)" || $0 == "focus+raise \(b)" || $0.hasPrefix("frame \(b) ") })
    _ = a
    h.expectSound()
}

@Test func aMinimizedFloatingWindowStaysParkedAcrossATransientHiddenFrame() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    h.start()
    h.run("[title=\"^b$\"] floating enable, resize set 500 320, move position 150 160")
    h.wait(0.5)
    let expected = h.desktop.frame(of: b)
    h.desktop.minimize(b)
    h.wait(0.5)
    h.desktop.orderOut(b)
    h.desktop.minimize(b, false)
    h.wait(0.05)
    h.desktop.orderIn(b)
    h.wait(0.5)
    #expect(h.con(b).floating == .userOn)
    #expect(h.desktop.frame(of: b) == expected)
    _ = a
    h.expectSound()
}

@Test func unminimizingATabBeforeAppActivationKeepsItVisibleAndFocused() {
    let h = Harness(config: plain)
    let first = h.desktop.launch("T3")
    let second = h.desktop.launch("Rex")
    let a = h.desktop.open(first, "a")
    let b = h.desktop.open(second, "b")
    h.start()
    h.run("layout tabbed")
    h.wait(0.5)
    let home = h.home()!
    let backstage = h.backstage()!
    #expect(h.desktop.onScreen() == [b])
    #expect(h.desktop.space(of: b) == home && h.desktop.space(of: a) == backstage)

    h.desktop.minimize(b)
    h.wait(0.5)
    #expect(h.desktop.onScreen() == [a])
    #expect(h.desktop.keyWindow == a)

    h.desktop.clearLog()
    h.desktop.minimize(b, false, activates: false)
    h.wait(0.5)
    #expect(h.desktop.onScreen() == [b])
    #expect(h.desktop.space(of: b) == home)
    #expect(h.desktop.space(of: a) == backstage)
    #expect(h.desktop.keyWindow == b)
    #expect(h.tree.focused.window?.id == b)
    #expect(!h.desktop.log.contains { $0 == "move \(b) to \(backstage)" })
    #expect(!h.desktop.log.contains { $0 == "raise \(b)" || $0 == "focus+raise \(b)" })
    h.expectSound()
}

@Test func minimizingATabWhenAnotherWorkspaceActivatesFirstStaysOnTheWorkspace() {
    let h = Harness(config: plain)
    let zen = h.desktop.launch("Zen")
    let rex = h.desktop.launch("Rex")
    let storm = h.desktop.launch("Storm")
    let a = h.desktop.open(zen, "a")
    let b = h.desktop.open(rex, "b")
    h.start()
    h.run("layout tabbed")
    h.run("workspace 2")
    let c = h.desktop.open(storm, "c")
    h.run("workspace 1")
    h.wait(0.5)
    #expect(h.desktop.onScreen() == [b])
    #expect(h.desktop.keyWindow == b)

    h.input.userActedRecently = true
    h.desktop.minimizeActivating(b, fallback: c)
    h.wait(0.5)
    #expect(h.tree.focusedWorkspace?.name == "1")
    #expect(h.desktop.onScreen() == [a])
    #expect(h.desktop.keyWindow == a)
    h.expectSound()
}

@Test func unminimizingATabWhoseAppHasNoKeyWindowYetReassertsFocus() {
    let h = Harness(config: plain)
    let first = h.desktop.launch("T3")
    let second = h.desktop.launch("Rex")
    let a = h.desktop.open(first, "a")
    let b = h.desktop.open(second, "b")
    h.start()
    h.run("layout tabbed")
    h.wait(0.5)
    let home = h.home()!
    let backstage = h.backstage()!

    h.desktop.minimize(b)
    h.wait(0.5)
    #expect(h.desktop.onScreen() == [a])

    h.desktop.minimize(b, false, activates: true, key: false)
    h.wait(0.5)
    #expect(h.desktop.onScreen() == [b])
    #expect(h.desktop.space(of: b) == home && h.desktop.space(of: a) == backstage)
    #expect(h.desktop.keyWindow == b)
    #expect(h.tree.focused.window?.id == b)
    h.expectSound()
}

@Test func aWindowThatClosesWhileMinimizedLeavesNothingBehind() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.desktop.open(app, "b")
    h.start()
    h.desktop.minimize(a)
    h.wait(0.5)
    #expect(h.wm.parked.keys.contains(a))
    h.desktop.close(a)
    h.wait(0.5)
    #expect(h.wm.parked.isEmpty && h.wm.records[a] == nil)
    h.expectSound()
}

@Test func aStateFileFromBeforeContainersWereKeptStillLoads() throws {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    h.start()
    let place = h.tree.placementHint(for: h.con(a))
    h.desktop.minimize(a)
    h.wait(0.5)
    // As an older ring wrote it: the place of the minimized window, and no container.
    var old = try JSONSerialization.jsonObject(with: try h.saved()) as! [String: Any]
    old["parked"] = nil
    old["hints"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode([a: place]))
    let saved = try JSONSerialization.data(withJSONObject: old)
    h.wm.stop()
    h.settle()

    let next = Harness(continuing: h, config: plain)
    next.wm.start(restored: try next.restored(saved))
    next.wait(1)
    #expect(next.dump == "A{>1:H[b*]}")
    next.desktop.minimize(a, false)
    next.wait(0.5)
    #expect(next.tree.focusedWorkspace?.nodes.compactMap { $0.window?.title } == ["a", "b"])
    _ = b
    next.expectSound()
}

@Test func aRestoredTreeTakesItsWindowsTitlesFromTheWindows() throws {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    let saved = try h.saved()
    h.wm.stop()
    h.settle()
    // Renamed while no ring was looking.
    h.desktop.setTitle(a, "renamed")
    let next = Harness(continuing: h, config: plain)
    next.wm.start(restored: try next.restored(saved))
    next.wait(1)
    #expect(next.con(a).window?.title == "renamed")
    next.desktop.setTitle(a, "again")
    next.settle()
    #expect(next.con(a).window?.title == "again")
    next.expectSound()
}

@Test func aWindowAnAppReopensOnTheBackstageIsBroughtOnScreenAndManaged() {
    let h = Harness(config: plain)
    let app = h.desktop.launch("Rex")
    h.desktop.open(app, "a")
    h.desktop.open(app, "b")
    h.start()
    h.run("layout tabbed")
    h.wait(0.5)
    let hidden = h.backstage()!
    let reopened = h.desktop.open(app, "c") { window in
        window.space = hidden
        window.askedAboutByAccessibility = false
    }
    h.wait(2)
    #expect(h.tree.con(window: reopened) != nil)
    #expect(h.desktop.onScreen().contains(reopened))
    h.expectSound()
}

@Test func focusingATiledWindowRaisesOnlyWhenTiledSiblingsOverlap() {
    let normal = Harness(config: plain)
    let firstApp = normal.desktop.launch("Discord")
    let secondApp = normal.desktop.launch("Chrome")
    let left = normal.desktop.open(firstApp, "left")
    let right = normal.desktop.open(secondApp, "right")
    normal.start()
    normal.run("focus left")
    normal.wait(0.5)
    #expect(normal.desktop.keyWindow == left)
    normal.desktop.clearLog()
    normal.run("focus right")
    normal.wait(0.5)
    #expect(normal.desktop.keyWindow == right)
    #expect(normal.desktop.log.contains("focus \(right)"))
    #expect(!normal.desktop.log.contains("focus+raise \(right)"))
    #expect(!normal.desktop.log.contains("raise \(right)"))
    normal.expectSound()

    let overlapping = Harness(config: plain)
    let wideApp = overlapping.desktop.launch("Discord")
    let narrowApp = overlapping.desktop.launch("Chrome")
    let wide = overlapping.desktop.open(wideApp, "wide") { $0.minSize = CGSize(width: 900, height: 300) }
    let covered = overlapping.desktop.open(narrowApp, "covered")
    overlapping.start()
    #expect(overlapping.desktop.frame(of: wide).width == 900)
    overlapping.run("focus left")
    overlapping.wait(0.5)
    #expect(overlapping.desktop.keyWindow == wide)
    overlapping.desktop.clearLog()
    overlapping.run("focus right")
    overlapping.wait(0.5)
    #expect(overlapping.desktop.keyWindow == covered)
    #expect(overlapping.desktop.log.contains("focus+raise \(covered)"))
    #expect(overlapping.desktop.log.contains("raise \(covered)"))
    overlapping.expectSound()
}

@Test func borderRecoversAfterStaleAXReadbackWhenWindowSettlesAtRequestedFrame() {
    let displays = [
        FakeDesktop.Display(
            key: "A",
            frame: rect(0, 0, 1512, 906),
            spaces: [SpaceEntry(id: 1)],
            shown: 1
        ),
    ]
    let h = Harness(config: "default_border pixel 4\ngaps outer 12\n", displays: displays)
    let app = h.desktop.launch("Roblox")
    let stale = rect(0, 32, 1488, 850)
    let window = h.desktop.open(app, "Roblox", frame: stale)
    h.start()

    let wanted = h.wm.ledger.requested(window)!
    let other = h.desktop.open(app, "other")
    h.settle()

    h.desktop.accessibility.setFrameOverride = { id, frame in
        if id == window, frame == wanted {
            h.desktop.setFrame(id, stale)
            return stale
        }
        return frame
    }
    h.desktop.close(other)
    h.settle()

    #expect(h.wm.ledger.requested(window) == wanted)
    #expect(h.wm.ledger.settled(window) == stale)
    #expect(h.overlays.borders.first { $0.window == window }?.frame == stale)

    h.desktop.accessibility.setFrameOverride = nil
    h.desktop.setFrame(window, wanted)
    h.settle()

    #expect(h.wm.ledger.settled(window) == wanted)
    #expect(h.overlays.borders.first { $0.window == window }?.frame == wanted)
    h.expectSound()
}

@Test func staleAXReadbackIsNotStoredWhenWindowServerAlreadyHasRequestedFrame() {
    let h = Harness(config: "default_border pixel 4\ngaps outer 12\n")
    let app = h.desktop.launch("Roblox")
    let stale = rect(0, 32, 1416, 876)
    let window = h.desktop.open(app, "Roblox", frame: stale)
    let other = h.desktop.open(app, "other")
    h.start()

    let full = rect(16, 16, 1408, 868)
    h.desktop.accessibility.setFrameOverride = { id, frame in
        if id == window {
            h.desktop.setFrame(id, frame)
            return stale
        }
        return frame
    }
    h.desktop.close(other)
    h.settle()

    #expect(h.wm.ledger.requested(window) == full)
    #expect(h.wm.ledger.settled(window) == full)
    #expect(h.overlays.borders.first { $0.window == window }?.frame == full)
    h.expectSound()
}

@Test func borderSnapsImmediatelyWhenStubbornWindowHitsReassertLimit() {
    let h = Harness(config: "default_border pixel 4\n")
    let app = h.desktop.launch("Roblox")
    let window = h.desktop.open(app, "Roblox")
    h.start()

    let clamped = rect(50, 50, 500, 400)
    for _ in 0..<FrameLedger.reassertLimit {
        h.desktop.setFrame(window, clamped)
        h.settle()
    }
    h.desktop.setFrame(window, clamped)
    h.settle()

    #expect(h.wm.ledger.settled(window) == clamped)
    #expect(h.overlays.borders.first { $0.window == window }?.frame == clamped)
    h.expectSound()
}

@Test func transientMinSizeReadbackRecoversWhenWindowLaterShrinks() {
    let displays = [
        FakeDesktop.Display(key: "A", frame: rect(0, 0, 1512, 982), spaces: [SpaceEntry(id: 1)], shown: 1),
    ]
    let h = Harness(config: "default_border pixel 4\ngaps inner 8\n", displays: displays)
    let chrome = h.desktop.launch("Chrome")
    let roblox = h.desktop.launch("Roblox")
    let chromeWin = h.desktop.open(chrome, "Chrome")
    let robloxWin = h.desktop.open(roblox, "Roblox") { $0.minSize = CGSize(width: 800, height: 400) }
    h.start()

    #expect(h.wm.windowMinSizes[robloxWin]?.width == 800)
    #expect(h.desktop.frame(of: robloxWin).width == 800)
    #expect(h.desktop.frame(of: robloxWin).minX == 712)
    #expect(h.desktop.frame(of: chromeWin).width == 736)

    h.desktop.accessibility.setFrameOverride = { id, frame in
        h.desktop.setFrame(id, frame)
        return frame
    }
    h.desktop.setFrame(robloxWin, rect(764, 12, 600, 958))
    h.settle()

    #expect(h.wm.windowMinSizes[robloxWin] == nil)
    #expect(h.desktop.frame(of: chromeWin).width == 736)
    #expect(h.desktop.frame(of: robloxWin).width == 736)
    #expect(h.desktop.frame(of: robloxWin).minX == 764)
    h.expectSound()
}
