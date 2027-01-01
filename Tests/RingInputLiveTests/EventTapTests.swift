import CoreGraphics
import RingInput
import Testing

/// Real session taps, so these need Accessibility or Input Monitoring for the terminal and a login session:
/// `just test-live`. Only listen-only taps are ever created: nothing is swallowed, nothing is posted.
@Suite(.serialized) struct LiveEventTapTests {
    @MainActor @Test func listenOnlyInputTapIsCreatedAndTornDown() {
        let tap = InputTap(mode: .listenOnly)
        #expect(tap.mode == .listenOnly)
        #expect(!tap.isRunning)
        #expect(tap.start(), "creating a listen-only session tap needs Accessibility or Input Monitoring")
        #expect(tap.isRunning)
        #expect(tap.start())
        tap.stop()
        #expect(!tap.isRunning)
        tap.stop()
    }

    @MainActor @Test func listenOnlyEventTapIsCreatedEnabledAndTornDown() {
        let tap = EventTap(mode: .listenOnly, events: InputTap.tappedEvents) { _, _ in true }
        #expect(tap.start())
        #expect(tap.isRunning)
        #expect(tap.isEnabled)
        tap.stop()
        #expect(!tap.isRunning)
        #expect(!tap.isEnabled)
    }

    @MainActor @Test func dedicatedGestureTapFollowsConfigurationAndSuspension() {
        let tap = InputTap(mode: .listenOnly)
        #expect(tap.trackpadSwipeFingers == 0)
        #expect(tap.start())
        #expect(tap.isRunning)
        #expect(!tap.isGestureTapRunning)

        tap.trackpadSwipeFingers = 3
        #expect(tap.isGestureTapRunning)

        tap.isSuspended = true
        #expect(tap.isRunning)
        #expect(!tap.isGestureTapRunning)

        tap.isSuspended = false
        #expect(tap.isGestureTapRunning)

        tap.trackpadSwipeFingers = 0
        #expect(tap.isRunning)
        #expect(!tap.isGestureTapRunning)

        tap.trackpadSwipeFingers = 4
        #expect(tap.isGestureTapRunning)

        tap.stop()
        #expect(!tap.isRunning)
        #expect(!tap.isGestureTapRunning)
    }
}
