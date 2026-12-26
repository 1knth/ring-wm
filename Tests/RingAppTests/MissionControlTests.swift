import Testing
@testable import RingApp

@Test func missionControlClosingUnannouncedIsNoticedWithinHalfASecond() {
    let h = Harness(config: "default_border none\n")
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a")
    h.start()
    let alone = h.desktop.frame(of: a)
    h.desktop.setMissionControl(true)
    h.wait(2)
    #expect(h.wm.isMissionControlActive)

    h.desktop.isMissionControlShowing = false
    h.desktop.open(app, "b")
    h.wait(0.5)
    #expect(!h.wm.isMissionControlActive && !h.overlays.isHidden)
    #expect(h.desktop.frame(of: a).width < alone.width)
}
