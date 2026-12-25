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
    #expect(h.dump == "A{>1:H[b T[a c*]]}")
    h.press("Mod1+slash")
    #expect(h.dump == "A{>1:H[b S[a c*]]}")
    h.press("Mod1+e")
    h.press("Mod1+f")
    #expect(h.desktop.onScreen() == [c])
    h.press("Mod1+f")
    h.press("Mod1+Shift+2")
    #expect(h.con(c).workspace?.name == "2")
    h.press("Mod1+2")
    h.wait(0.5)
    #expect(h.desktop.onScreen() == [c])
    h.press("Mod1+Shift+space")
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
