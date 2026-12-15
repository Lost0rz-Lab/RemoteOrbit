import XCTest
import CoreGraphics
import Carbon.HIToolbox
@testable import RemoteOrbit

final class PhysicalModifierStateTrackerTests: XCTestCase {
    func testSyntheticHIDResidueIsFilteredAndHardwareHoldConflicts() {
        let tracker = PhysicalModifierStateTracker()
        tracker.beginObservation(seed: [])
        let command = CGEventFlags.maskCommand.rawValue
        let leftCommandDevice = UInt64(NX_DEVICELCMDKEYMASK)
        XCTAssertEqual(
            tracker.effectivePhysicalModifierKeyCodes(
                hidKeyState: [55], hidFlags: command, tapActive: true,
                secureEventInputActive: false
            ),
            []
        )
        tracker.observe(keyCode: 55, flags: command | leftCommandDevice, sourcePID: 0, synthetic: false)
        XCTAssertEqual(
            tracker.effectivePhysicalModifierKeyCodes(
                hidKeyState: [55], hidFlags: command | leftCommandDevice, tapActive: true,
                secureEventInputActive: false
            ),
            [55]
        )
        XCTAssertEqual(
            tracker.effectivePhysicalModifierKeyCodes(
                hidKeyState: [], hidFlags: command | leftCommandDevice, tapActive: true,
                secureEventInputActive: false
            ),
            []
        )
    }

    func testTapInactiveAndSecureInputUseConservativeDeviceFilteredFallback() {
        let tracker = PhysicalModifierStateTracker()
        let flags = CGEventFlags.maskCommand.rawValue | UInt64(NX_DEVICERCMDKEYMASK)
        XCTAssertEqual(
            tracker.effectivePhysicalModifierKeyCodes(
                hidKeyState: [54], hidFlags: flags, tapActive: false,
                secureEventInputActive: false
            ),
            [54]
        )
        XCTAssertEqual(
            tracker.effectivePhysicalModifierKeyCodes(
                hidKeyState: [54], hidFlags: flags, tapActive: true,
                secureEventInputActive: true
            ),
            [54]
        )
        XCTAssertEqual(
            tracker.effectivePhysicalModifierKeyCodes(
                hidKeyState: [54], hidFlags: CGEventFlags.maskCommand.rawValue, tapActive: false,
                secureEventInputActive: false
            ),
            []
        )
    }

    func testOnlyHardwareFlagsChangedUpdatesSidesAndFamilyReleaseClearsBoth() {
        let tracker = PhysicalModifierStateTracker()
        tracker.beginObservation(seed: [])
        let family = CGEventFlags.maskCommand.rawValue
        let left = UInt64(NX_DEVICELCMDKEYMASK)
        let right = UInt64(NX_DEVICERCMDKEYMASK)
        tracker.observe(keyCode: 55, flags: family | left, sourcePID: 123, synthetic: false)
        XCTAssertTrue(tracker.trackedModifiers.isEmpty)
        tracker.observe(keyCode: 55, flags: family | left, sourcePID: 0, synthetic: false)
        tracker.observe(keyCode: 54, flags: family | left | right, sourcePID: 0, synthetic: false)
        XCTAssertEqual(tracker.trackedModifiers, [55, 54])
        tracker.observe(keyCode: 55, flags: family | right, sourcePID: 0, synthetic: false)
        XCTAssertEqual(tracker.trackedModifiers, [54])
        tracker.observe(keyCode: 54, flags: 0, sourcePID: 0, synthetic: false)
        XCTAssertTrue(tracker.trackedModifiers.isEmpty)
    }
}
