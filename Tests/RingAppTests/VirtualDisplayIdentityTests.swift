import RingPrivate
import Testing

@Suite struct VirtualDisplayIdentityTests {
    private static func makeDisplay(
        id: UInt32 = 1,
        uuidByte: UInt8 = 0x11,
        hasUUID: Bool = true,
        isActive: Bool = true,
        isMain: Bool = true,
        modeID: Int32 = 37,
        width: UInt32 = 1720,
        height: UInt32 = 720,
        pixelWidth: UInt32 = 3440,
        pixelHeight: UInt32 = 1440,
        refreshMilliHz: Int64 = 60_000,
        modeIOFlags: UInt32 = 0x2000001,
        originX: Int32 = -931,
        originY: Int32 = -720,
        rotation: Int32 = 0,
        mirrorOfDisplayID: UInt32 = 0,
        mirrorOfUUIDByte: UInt8? = nil
    ) -> RNPhysicalDisplayState {
        var state = RNPhysicalDisplayState()
        state.displayID = id
        state.hasUUID = hasUUID
        if hasUUID {
            state.uuid = (uuidByte, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, uuidByte)
        }
        state.isActive = isActive
        state.isMain = isMain
        state.ioDisplayModeID = modeID
        state.width = width
        state.height = height
        state.pixelWidth = pixelWidth
        state.pixelHeight = pixelHeight
        state.refreshMilliHz = refreshMilliHz
        state.modeIOFlags = modeIOFlags
        state.originX = originX
        state.originY = originY
        state.rotation = rotation
        state.mirrorOfDisplayID = mirrorOfDisplayID
        if let mirrorOfUUIDByte {
            state.hasMirrorOfUUID = true
            state.mirrorOfUUID = (mirrorOfUUIDByte, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, mirrorOfUUIDByte)
        }
        return state
    }

    @Test func serialAvoidsLegacyAndZero() {
        let empty = rn_virtual_display_serial_for_displays(nil, 0)
        #expect(empty >= 2)

        let builtin = Self.makeDisplay(id: 1, uuidByte: 0x01, isMain: true, modeID: 6, width: 1470, height: 956,
                                       pixelWidth: 2940, pixelHeight: 1912, originX: 0, originY: 0)
        let dell = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false)
        let serial = [builtin, dell].withUnsafeBufferPointer {
            rn_virtual_display_serial_for_displays($0.baseAddress, $0.count)
        }
        #expect(serial >= 2)
        #expect(serial != empty)
    }

    @Test func serialIsStableAcrossOrderAndDisplayIDReassignment() {
        let builtin = Self.makeDisplay(id: 1, uuidByte: 0x01, isMain: true, modeID: 6, width: 1470, height: 956,
                                       pixelWidth: 2940, pixelHeight: 1912, originX: 0, originY: 0)
        let dell = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false)
        let dellReassigned = Self.makeDisplay(id: 9, uuidByte: 0x02, isMain: false)

        let first = [builtin, dell].withUnsafeBufferPointer {
            rn_virtual_display_serial_for_displays($0.baseAddress, $0.count)
        }
        let reversedAndReassigned = [dellReassigned, builtin].withUnsafeBufferPointer {
            rn_virtual_display_serial_for_displays($0.baseAddress, $0.count)
        }
        #expect(first == reversedAndReassigned)
    }

    @Test func serialChangesWhenPhysicalDisplaySettingsChange() {
        let builtin = Self.makeDisplay(id: 1, uuidByte: 0x01, isMain: true, modeID: 6, width: 1470, height: 956,
                                       pixelWidth: 2940, pixelHeight: 1912, originX: 0, originY: 0)
        let baseDell = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false)
        let baseSerial = [builtin, baseDell].withUnsafeBufferPointer {
            rn_virtual_display_serial_for_displays($0.baseAddress, $0.count)
        }

        let variants: [RNPhysicalDisplayState] = [
            Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false, modeID: 49, width: 3440, height: 1440,
                             pixelWidth: 3440, pixelHeight: 1440),
            Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false, pixelWidth: 1720, pixelHeight: 720),
            Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false, refreshMilliHz: 120_000),
            Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false, originX: -3440, originY: -720),
            Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false, rotation: 90),
            Self.makeDisplay(id: 2, uuidByte: 0x02, isActive: false, isMain: false, mirrorOfDisplayID: 1,
                             mirrorOfUUIDByte: 0x01),
        ]

        for variant in variants {
            let changed = [builtin, variant].withUnsafeBufferPointer {
                rn_virtual_display_serial_for_displays($0.baseAddress, $0.count)
            }
            #expect(changed != baseSerial)
            #expect(changed >= 2)
        }
    }

    @Test func driftDetectionCatchesModeOriginAndMirrorChanges() {
        let builtin = Self.makeDisplay(id: 1, uuidByte: 0x01, isMain: true, modeID: 6, width: 1470, height: 956,
                                       pixelWidth: 2940, pixelHeight: 1912, originX: 0, originY: 0)
        let dell1720 = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false)
        let dell3440 = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false, modeID: 49, width: 3440, height: 1440,
                                        pixelWidth: 3440, pixelHeight: 1440, originX: -3440, originY: -720)
        let dellShifted = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false, originX: -3440, originY: -720)
        let dellMirroredToVirtual = Self.makeDisplay(id: 2, uuidByte: 0x02, isActive: false, isMain: false,
                                                     mirrorOfDisplayID: 99, mirrorOfUUIDByte: 0x99)

        let expected = [builtin, dell1720]
        #expect(!Self.drifted(expected: expected, current: [dell1720, builtin]))
        #expect(Self.drifted(expected: expected, current: [builtin, dell3440]))
        #expect(Self.drifted(expected: expected, current: [builtin, dellShifted]))
        #expect(Self.drifted(expected: expected, current: [builtin, dellMirroredToVirtual]))
    }

    @Test func driftDetectionHandlesUnpluggedInactiveAndMirroredDisplays() {
        let builtin = Self.makeDisplay(id: 1, uuidByte: 0x01, isMain: true, modeID: 6, width: 1470, height: 956,
                                       pixelWidth: 2940, pixelHeight: 1912, originX: 0, originY: 0)
        let dell = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false)
        let inactiveClamshell = Self.makeDisplay(id: 1, uuidByte: 0x01, isActive: false, isMain: false,
                                                 modeID: 6, width: 1470, height: 956, originX: 0, originY: 0)
        let inactiveDifferentMode = Self.makeDisplay(id: 1, uuidByte: 0x01, isActive: false, isMain: false,
                                                     modeID: 8, width: 1710, height: 1112, originX: 0, originY: 0)

        #expect(!Self.drifted(expected: [builtin, dell], current: [builtin]))
        #expect(!Self.drifted(expected: [inactiveClamshell, dell], current: [inactiveDifferentMode, dell]))

        let mirrorSlave = Self.makeDisplay(id: 2, uuidByte: 0x02, isActive: false, isMain: false,
                                           mirrorOfDisplayID: 1, mirrorOfUUIDByte: 0x01)
        let unmirroredSlave = Self.makeDisplay(id: 2, uuidByte: 0x02, isActive: true, isMain: false)
        #expect(!Self.drifted(expected: [builtin, mirrorSlave], current: [builtin, mirrorSlave]))
        #expect(Self.drifted(expected: [builtin, mirrorSlave], current: [builtin, unmirroredSlave]))
        #expect(!Self.drifted(expected: [builtin, mirrorSlave], current: [unmirroredSlave]))
    }

    private static func drifted(expected: [RNPhysicalDisplayState], current: [RNPhysicalDisplayState]) -> Bool {
        expected.withUnsafeBufferPointer { exp in
            current.withUnsafeBufferPointer { cur in
                rn_physical_displays_drifted(exp.baseAddress, exp.count, cur.baseAddress, cur.count)
            }
        }
    }
}
