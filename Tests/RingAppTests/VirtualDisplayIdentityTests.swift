import RingPrivate
import Testing

@Suite struct VirtualDisplayIdentityTests {
    private static func makeDisplay(
        id: UInt32 = 1,
        uuidByte: UInt8 = 0x11,
        hasUUID: Bool = true,
        isActive: Bool = true,
        isMain: Bool = true,
        hasMode: Bool = true,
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
        state.hasMode = hasMode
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

    private static func serial(_ displays: [RNPhysicalDisplayState]) -> UInt32 {
        displays.withUnsafeBufferPointer {
            rn_virtual_display_serial_for_displays($0.baseAddress, $0.count)
        }
    }

    private static func drifted(expected: [RNPhysicalDisplayState], current: [RNPhysicalDisplayState]) -> Bool {
        expected.withUnsafeBufferPointer { exp in
            current.withUnsafeBufferPointer { cur in
                rn_physical_displays_drifted(exp.baseAddress, exp.count, cur.baseAddress, cur.count)
            }
        }
    }

    @Test func serialAvoidsLegacyAndZero() {
        let empty = rn_virtual_display_serial_for_displays(nil, 0)
        #expect(empty >= 2)

        let builtin = Self.makeDisplay(id: 1, uuidByte: 0x01, isMain: true, modeID: 6, width: 1470, height: 956,
                                       pixelWidth: 2940, pixelHeight: 1912, originX: 0, originY: 0)
        let dell = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false)
        let value = Self.serial([builtin, dell])
        #expect(value >= 2)
        #expect(value != empty)
    }

    @Test func serialIsStableAcrossOrderDisplayIDAndEphemeralMetadata() {
        let builtin = Self.makeDisplay(id: 1, uuidByte: 0x01, isMain: true, modeID: 6, width: 1470, height: 956,
                                       pixelWidth: 2940, pixelHeight: 1912, originX: 0, originY: 0)
        let dell = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false, modeID: 37,
                                    refreshMilliHz: 60_000, modeIOFlags: 0x2000001, rotation: 0)
        let dellWithEphemeralDiffs = Self.makeDisplay(id: 9, uuidByte: 0x02, isMain: false, modeID: 99,
                                                      refreshMilliHz: 59_940, modeIOFlags: 0x1, rotation: 360)
        let dellNegativeRotation = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false, rotation: -90)
        let dellPositiveRotation = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false, rotation: 270)
        let inactiveClamshellA = Self.makeDisplay(id: 3, uuidByte: 0x03, isActive: false, isMain: false,
                                                  modeID: 6, width: 1470, height: 956, originX: 0, originY: 0)
        let inactiveClamshellB = Self.makeDisplay(id: 3, uuidByte: 0x03, isActive: false, isMain: false,
                                                  modeID: 8, width: 1710, height: 1112, originX: 100, originY: 200)

        let base = Self.serial([builtin, dell])
        #expect(base == Self.serial([dellWithEphemeralDiffs, builtin]))
        #expect(Self.serial([builtin, dellNegativeRotation]) == Self.serial([builtin, dellPositiveRotation]))
        #expect(base == Self.serial([builtin, dell, inactiveClamshellA]))
        #expect(base == Self.serial([builtin, dell, inactiveClamshellB]))
    }

    @Test func serialChangesWhenPersistedPhysicalDisplaySettingsChange() {
        let builtin = Self.makeDisplay(id: 1, uuidByte: 0x01, isMain: true, modeID: 6, width: 1470, height: 956,
                                       pixelWidth: 2940, pixelHeight: 1912, originX: 0, originY: 0)
        let baseDell = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false)
        let baseSerial = Self.serial([builtin, baseDell])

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
            let changed = Self.serial([builtin, variant])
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

    @Test func driftDetectionBailsOutOnHotplugClamshellAndSleep() {
        let builtin = Self.makeDisplay(id: 1, uuidByte: 0x01, isMain: true, modeID: 6, width: 1470, height: 956,
                                       pixelWidth: 2940, pixelHeight: 1912, originX: 0, originY: 0)
        let dellDual = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false)
        let dellClamshell = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: true, modeID: 52,
                                             width: 2048, height: 858, pixelWidth: 4096, pixelHeight: 1716,
                                             refreshMilliHz: 100_000, originX: 0, originY: 0)
        let builtinSleeping = Self.makeDisplay(id: 1, uuidByte: 0x01, isActive: false, isMain: false,
                                               modeID: 8, width: 1710, height: 1112, originX: 0, originY: 0)

        #expect(!Self.drifted(expected: [builtin, dellDual], current: [dellClamshell]))
        #expect(!Self.drifted(expected: [builtin], current: [builtin, dellDual]))
        #expect(!Self.drifted(expected: [builtin, dellDual], current: [builtinSleeping, dellClamshell]))
        #expect(!Self.drifted(expected: [builtinSleeping, dellClamshell], current: [builtin, dellDual]))
        #expect(!Self.drifted(expected: [builtinSleeping, dellDual], current: [builtinSleeping, dellDual]))

        let mirrorSlave = Self.makeDisplay(id: 2, uuidByte: 0x02, isActive: false, isMain: false,
                                           mirrorOfDisplayID: 1, mirrorOfUUIDByte: 0x01)
        let mirrorSlaveSleeping = Self.makeDisplay(id: 2, uuidByte: 0x02, isActive: false, isMain: false)
        #expect(!Self.drifted(expected: [builtin, mirrorSlave], current: [builtin, mirrorSlaveSleeping]))
    }

    @Test func driftDetectionHandlesFallbackIDsMirrorsAndNullMode() {
        let masterNoUUID = Self.makeDisplay(id: 10, hasUUID: false, isMain: true, modeID: 6,
                                            width: 1470, height: 956, pixelWidth: 2940, pixelHeight: 1912,
                                            originX: 0, originY: 0)
        let slaveNoUUID = Self.makeDisplay(id: 20, hasUUID: false, isActive: false, isMain: false,
                                           mirrorOfDisplayID: 10)
        let unmirroredNoUUID = Self.makeDisplay(id: 20, hasUUID: false, isActive: true, isMain: false)

        #expect(!Self.drifted(expected: [masterNoUUID, slaveNoUUID], current: [masterNoUUID, slaveNoUUID]))
        #expect(Self.drifted(expected: [masterNoUUID, slaveNoUUID], current: [masterNoUUID, unmirroredNoUUID]))
        #expect(Self.serial([masterNoUUID, slaveNoUUID]) != Self.serial([masterNoUUID, unmirroredNoUUID]))

        let expNullMode = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false, hasMode: false, modeID: 0,
                                           width: 0, height: 0, pixelWidth: 0, pixelHeight: 0)
        let curWithMode = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false, hasMode: true, modeID: 49,
                                           width: 3440, height: 1440, pixelWidth: 3440, pixelHeight: 1440)
        let curShifted = Self.makeDisplay(id: 2, uuidByte: 0x02, isMain: false, hasMode: true, modeID: 49,
                                          width: 3440, height: 1440, pixelWidth: 3440, pixelHeight: 1440,
                                          originX: -3440, originY: -720)
        #expect(!Self.drifted(expected: [expNullMode], current: [curWithMode]))
        #expect(Self.drifted(expected: [expNullMode], current: [curShifted]))
    }
}
