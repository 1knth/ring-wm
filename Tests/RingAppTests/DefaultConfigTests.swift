import CoreGraphics
import RingLang
import RingTree
import Foundation
import Testing
@testable import RingApp

// The config ring writes on a first run, driven through its own key bindings.

@Test func theDefaultConfigsBindingsDriveTheWindowManager() {
    let h = Harness(config: defaultConfig)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(app, "b")
    h.start()
    #expect(h.wm.config.defaultBorder == BorderSetting(style: .none, width: 0))
    #expect(h.wm.config.defaultFloatingBorder == BorderSetting(style: .none, width: 0))
    #expect(h.dump == "A{>1:H[a b*]}")
    h.press("Mod1+h")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a)
    h.press("Mod1+Shift+l")
    #expect(h.dump == "A{>1:H[b a*]}")
    h.press("Mod1+v")
    let c = h.desktop.open(app, "c")
    h.settle()
    #expect(h.dump == "A{>1:H[b V[a c*]]}")
    h.press("Mod1+comma")
    #expect(h.dump == "A{>1:H[b A[a c*]]}")
    h.press("Mod1+comma")
    #expect(h.dump == "A{>1:H[b T[a c*]]}")
    h.press("Mod1+comma")
    #expect(h.dump == "A{>1:H[b A[a c*]]}")
    h.press("Mod1+slash")
    #expect(h.dump == "A{>1:H[b V[a c*]]}")
    h.press("Mod1+slash")
    #expect(h.dump == "A{>1:H[b H[a c*]]}")
    #expect(!h.input.press("Mod1+period"))
    #expect(!h.input.press("Mod1+e"))
    for key in ["Mod1+Left", "Mod1+Down", "Mod1+Up", "Mod1+Right",
                "Mod1+Shift+Left", "Mod1+Shift+Down", "Mod1+Shift+Up", "Mod1+Shift+Right"] {
        #expect(!h.input.press(key))
    }
    h.press("Mod1+f")
    #expect(h.desktop.onScreen() == [c])
    h.press("Mod1+f")
    h.press("Mod1+Shift+2")
    #expect(h.con(c).workspace?.name == "2")
    h.press("Mod1+2")
    h.wait(0.5)
    #expect(h.desktop.onScreen() == [c])
    #expect(!h.input.press("Mod1+Shift+space"))
    h.press("Mod1+Shift+f")
    #expect(h.con(c).isFloating)
    h.press("Mod1+Shift+f")
    #expect(!h.con(c).isFloating)
    h.press("Mod1+Shift+f")
    #expect(h.con(c).isFloating)
    h.press("Mod1+Shift+minus")
    h.press("Mod1+minus")
    h.wait(0.5)
    #expect(h.desktop.onScreen() == [c])
    h.press("Mod1+r")
    #expect(h.input.mode == "resize")
    h.press("Escape")
    #expect(h.input.mode == "default")
    h.press("Mod1+Return")
    #expect(h.executed.count == 1)
    _ = b
    h.expectSound()
}

@Test func defaultConfigMonitorLeaderModeAndOutputScopedWorkspaces() {
    let displays = [
        FakeDesktop.Display(key: "Built-in", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), spaces: [.init(id: 1)], shown: 1),
        FakeDesktop.Display(key: "DELL", frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), spaces: [.init(id: 2)], shown: 2),
    ]
    let h = Harness(config: defaultConfig, displays: displays)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a", display: 0)
    let b = h.desktop.open(app, "b", frame: CGRect(x: 1500, y: 100, width: 400, height: 300), display: 1)
    h.desktop.click(a)
    h.start()

    #expect(h.dump == "Built-in{>1:H[a*]} DELL{>2:1:H[b]}")
    h.press("Mod1+grave")
    #expect(h.input.mode == "monitor")
    h.press("2")
    #expect(h.input.mode == "default")
    #expect(h.tree.focusedOutput?.name == "DELL")
    #expect(h.tree.focusedWorkspace?.name == "2:1")

    h.press("Mod1+3")
    #expect(h.tree.focusedWorkspace?.name == "2:3")
    #expect(h.tree.focusedOutput?.name == "DELL")

    h.press("Mod1+Tab")
    #expect(h.tree.focusedWorkspace?.name == "2:1")

    h.press("Mod1+grave")
    h.press("Shift+1")
    #expect(h.input.mode == "default")
    #expect(h.con(b).outputCon?.name == "Built-in")
    #expect(h.tree.focusedOutput?.name == "DELL")
    h.expectSound()
}
