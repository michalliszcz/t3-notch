import Foundation
import IOKit.hid
import Testing
@testable import T3NotchCore

struct MXMasterHapticsTests {
    @Test func mapsT3AlertKindsToSelectedWaveforms() {
        #expect(MX4HapticWaveform.waveform(for: .needsInput) == .happyAlert)
        #expect(MX4HapticWaveform.waveform(for: .needsApproval) == .happyAlert)
        #expect(MX4HapticWaveform.waveform(for: .needsAction) == .happyAlert)
        #expect(MX4HapticWaveform.waveform(for: .usageLimited) == .happyAlert)
        #expect(MX4HapticWaveform.waveform(for: .threadFailed) == .happyAlert)
        #expect(MX4HapticWaveform.waveform(for: .threadCompleted) == .completed)
        #expect(MX4HapticWaveform.happyAlert.rawValue == 5)
        #expect(MX4HapticWaveform.completed.rawValue == 7)
    }

    @Test func hapticConfigRespectsEnabledAndPerKindOverrides() {
        let disabled = HapticFeedbackConfig(isEnabled: false, decisionWaveform: .happyAlert, completedWaveform: .completed)
        #expect(disabled.waveform(for: .needsInput) == nil)
        #expect(disabled.waveform(for: .threadCompleted) == nil)

        let decisionsOnly = HapticFeedbackConfig(isEnabled: true, decisionWaveform: .knock, completedWaveform: nil)
        #expect(decisionsOnly.waveform(for: .needsApproval) == .knock)
        #expect(decisionsOnly.waveform(for: .needsAction) == .knock)
        #expect(decisionsOnly.waveform(for: .threadCompleted) == nil)

        let both = HapticFeedbackConfig(isEnabled: true, decisionWaveform: .happyAlert, completedWaveform: .completed)
        #expect(both.waveform(for: .needsInput) == .happyAlert)
        #expect(both.waveform(for: .threadCompleted) == .completed)
    }

    @Test func candidateDeviceIndicesSupportDirectBLEAndLogiBoltReceivers() {
        #expect(MX4HIDPPProtocol.candidateDeviceIndices(productID: 0xB042) == [0xFF])
        #expect(MX4HIDPPProtocol.candidateDeviceIndices(productID: 0xC548) == [1, 2, 3, 4, 5, 6])
        #expect(MX4HIDPPProtocol.candidateDeviceIndices(productID: 0xC548, preferredSlot: 3) == [3, 1, 2, 4, 5, 6])
    }

    @Test func buildsValidHIDPPLongReport() {
        let packet = MX4HIDPPProtocol.makeLongReport(
            deviceIndex: 0x02,
            featureIndex: 0x0B,
            function: MX4HIDPPProtocol.playFunction,
            params: [MX4HapticWaveform.happyAlert.rawValue]
        )
        #expect(packet.count == 20)
        #expect(packet[0] == 0x11)
        #expect(packet[1] == 0x02)
        #expect(packet[2] == 0x0B)
        #expect(packet[3] == 0x4A)
        #expect(packet[4] == 0x05)
        #expect(packet[5...].allSatisfy { $0 == 0 })
    }

    @Test func parsesRootFeatureResponseAndErrors() {
        let okResp: [UInt8] = [0x11, 0xFF, 0x00, 0x0A, 0x0B, 0x00, 0x00]
        #expect(!MX4HIDPPProtocol.isErrorResponse(okResp))
        #expect(MX4HIDPPProtocol.featureIndexFromRootResponse(okResp) == 0x0B)

        let errResp: [UInt8] = [0x11, 0xFF, 0xFF, 0x0B, 0x4A, 0x02]
        #expect(MX4HIDPPProtocol.isErrorResponse(errResp))
        #expect(MX4HIDPPProtocol.featureIndexFromRootResponse(errResp) == nil)

        let missingResp: [UInt8] = [0x11, 0xFF, 0x00, 0x0A, 0x00]
        #expect(MX4HIDPPProtocol.featureIndexFromRootResponse(missingResp) == nil)
    }

    @Test func unrelatedLongReportCannotStandInForTheHapticFeature() {
        let otherFeature: [UInt8] = [0x11, 0xFF, 0x07, 0x0A, 0x0B, 0x00, 0x00]
        let otherCommand: [UInt8] = [0x11, 0xFF, 0x00, 0x1A, 0x0B, 0x00, 0x00]
        #expect(MX4HIDPPProtocol.featureIndexFromRootResponse(otherFeature) == nil)
        #expect(MX4HIDPPProtocol.featureIndexFromRootResponse(otherCommand) == nil)
    }

    @Test func deniedOrUndecidedInputMonitoringDoesNotOpenProtectedDevices() {
        for access in [kIOHIDAccessTypeDenied, kIOHIDAccessTypeUnknown] {
            var opens = 0
            let status = HapticDeviceStatus.openFailure(protected: true, access: access) {
                opens += 1
                return kIOReturnSuccess
            }
            #expect(opens == 0)
            #expect(status == .inputMonitoringRequired)
            #expect(status?.diagnostic == "input_monitoring_required")
            #expect(status != .notDetected)
        }
    }

    @Test func grantedAccessAndUnprotectedReceiverCanOpen() {
        var opens = 0
        for (protected, access) in [(true, kIOHIDAccessTypeGranted), (false, kIOHIDAccessTypeDenied)] {
            let failure = HapticDeviceStatus.openFailure(protected: protected, access: access) {
                opens += 1
                return kIOReturnSuccess
            }
            #expect(failure == nil)
        }
        #expect(opens == 2)
    }

    @Test func driverAccessErrorsRemainDistinctFromDisconnectedMouse() {
        // A missing protection property must not turn a real 0xe00002e2 into "no mouse".
        for code in [kIOReturnNotPermitted, kIOReturnNotPrivileged] {
            let failure = HapticDeviceStatus.openFailure(protected: false, access: kIOHIDAccessTypeDenied) { code }
            #expect(failure == .inputMonitoringRequired)
            let afterGrant = HapticDeviceStatus.openFailure(protected: true, access: kIOHIDAccessTypeGranted) { code }
            #expect(afterGrant == .restartRequired)
        }
        let busy = HapticDeviceStatus.openFailure(protected: true, access: kIOHIDAccessTypeGranted) { kIOReturnBusy }
        #expect(busy == .notResponding)
    }

    @Test func onlyMatchingHIDResponsesCanConfirmPlayback() {
        let request = MX4HIDPPProtocol.makeLongReport(deviceIndex: 2, featureIndex: 11, function: 4, params: [5])
        let reply: [UInt8] = [0x11, 2, 11, 0x4A, 0]
        #expect(MX4HIDPPProtocol.matches(reply, request: request))
        for index in 0...3 {
            var unrelated = reply
            unrelated[index] ^= 1
            #expect(!MX4HIDPPProtocol.matches(unrelated, request: request))
        }
        let error: [UInt8] = [0x11, 2, 0xFF, 11, 0x4A, 2]
        #expect(MX4HIDPPProtocol.matches(error, request: request))
        #expect(MX4HIDPPProtocol.isErrorResponse(error))
        #expect(!MX4HIDPPProtocol.matches([0x11, 2, 0xFF, 11, 0x4B, 2], request: request))
        #expect(!MX4HIDPPProtocol.matches(Array(error.prefix(5)), request: request))
        #expect(!MX4HIDPPProtocol.matches([], request: request))
        #expect(!MX4HIDPPProtocol.matches(reply, request: []))
    }

    @Test func cooldownGatePreventsRapidDuplicatePulses() {
        var gate = HapticCooldownGate(minInterval: 1.2)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(gate.shouldTrigger(at: t0) == true)
        #expect(gate.shouldTrigger(at: t0.addingTimeInterval(0.4)) == false)
        #expect(gate.shouldTrigger(at: t0.addingTimeInterval(1.19)) == false)
        #expect(gate.shouldTrigger(at: t0.addingTimeInterval(1.25)) == true)
    }

    @Test func repeatedProbesAcrossCallsDoNotCrashRunLoop() {
        let ctrl = MXMasterHapticsController(minInterval: 0)
        for _ in 0..<3 {
            _ = ctrl.probeDeviceSync()
        }
        ctrl.stop()
    }
}
