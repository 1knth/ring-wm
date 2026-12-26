import CoreGraphics
import Foundation
import Testing
@testable import RingAX

@Suite struct EventSequencerTests {
    @Test func readyEventsPassStraightThrough() {
        var sequencer = EventSequencer<Int>()
        #expect(sequencer.append(1) == [1])
        #expect(sequencer.append(2) == [2])
        #expect(sequencer.isEmpty)
    }

    @Test func laterEventsWaitForAnEarlierOneToResolve() {
        var sequencer = EventSequencer<Int>()
        let first = sequencer.reserve()
        #expect(sequencer.append(2) == [])
        let third = sequencer.reserve()
        #expect(sequencer.append(4) == [])
        // Resolving the later reservation first releases nothing: the first is still waiting.
        #expect(sequencer.resolve(third, with: 3) == [])
        #expect(sequencer.resolve(first, with: 1) == [1, 2, 3, 4])
        #expect(sequencer.isEmpty)
    }

    @Test func aReservationGivenUpReleasesWhatWaitedBehindIt() {
        var sequencer = EventSequencer<Int>()
        let ticket = sequencer.reserve()
        #expect(sequencer.append(2) == [])
        #expect(sequencer.resolve(ticket, with: nil) == [2])
        #expect(sequencer.resolve(ticket, with: 9) == [])
    }

    @Test func removeAllDropsHeldEvents() {
        var sequencer = EventSequencer<Int>()
        let ticket = sequencer.reserve()
        _ = sequencer.append(2)
        sequencer.removeAll()
        #expect(sequencer.isEmpty)
        #expect(sequencer.resolve(ticket, with: 1) == [])
        #expect(sequencer.append(3) == [3])
    }
}

@Suite struct PendingWritesTests {
    typealias Writes = PendingWrites<Int>

    func entry(_ x: CGFloat, _ completion: Int) -> Writes.Entry {
        Writes.Entry(target: .frame(CGRect(x: x, y: 0, width: 10, height: 10)), requestedAt: 0, completion: completion)
    }

    @Test func newestRequestWinsAndKeepsItsPlaceInLine() {
        var writes = Writes()
        #expect(writes.put(entry(1, 1), for: 10) == nil)
        #expect(writes.put(entry(2, 2), for: 20) == nil)
        let replaced = writes.put(Writes.Entry(target: .position(CGPoint(x: 5, y: 5)), requestedAt: 0, completion: 3), for: 10)
        #expect(replaced?.completion == 1)
        #expect(writes.windows == [10, 20])
        let taken = writes.take(10)
        #expect(taken?.target == .position(CGPoint(x: 5, y: 5)))
        #expect(taken?.completion == 3)
        #expect(writes.windows == [20])
    }

    @Test func takeAllEmptiesInOrder() {
        var writes = Writes()
        _ = writes.put(entry(1, 1), for: 30)
        _ = writes.put(entry(2, 2), for: 10)
        _ = writes.put(entry(3, 3), for: 20)
        #expect(writes.takeAll().map(\.window) == [30, 10, 20])
        #expect(writes.isEmpty)
        #expect(writes.take(30) == nil)
    }
}

@Suite struct RemoteTokenTests {
    @Test func tokenLayoutIsPidZeroCocoaTagAndElementID() {
        let data = RemoteToken.data(pid: 0x0102_0304, elementID: 0x1122_3344_5566_7788)
        #expect(data.count == 20)
        let bytes = [UInt8](data)
        #expect(bytes[0..<4] == [0x04, 0x03, 0x02, 0x01])
        #expect(bytes[4..<8] == [0, 0, 0, 0])
        #expect(bytes[8..<12] == [0x6f, 0x63, 0x6f, 0x63])
        #expect(bytes[12..<20] == [0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11])
    }
}

@Suite struct SettingNameTests {
    @Test func settingNameMatchesMacOSVersion() {
        #expect(AXRegistry.settingName(grantsPerApp: false, osMajor: 15) == "Accessibility")
        #expect(AXRegistry.settingName(grantsPerApp: false, osMajor: 16) == "Accessibility")
        #expect(AXRegistry.settingName(grantsPerApp: false, osMajor: 26) == "Accessibility")
        #expect(AXRegistry.settingName(grantsPerApp: false, osMajor: 17) == "Device Control and Data Access")
        #expect(AXRegistry.settingName(grantsPerApp: false, osMajor: 27) == "Device Control and Data Access")
        #expect(AXRegistry.settingName(grantsPerApp: true, osMajor: 17) == "System & App Protection Override")
        #expect(AXRegistry.settingName(grantsPerApp: true, osMajor: 27) == "System & App Protection Override")
    }
}
