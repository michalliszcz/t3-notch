import Foundation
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

    @Test func buildsValidHIDPPLongReport() {
        let packet = MX4HIDPPProtocol.makeLongReport(
            featureIndex: 0x0B,
            function: MX4HIDPPProtocol.playFunction,
            params: [MX4HapticWaveform.happyAlert.rawValue]
        )
        #expect(packet.count == 20)
        #expect(packet[0] == 0x11)
        #expect(packet[1] == 0xFF)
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

    @Test func cooldownGatePreventsRapidDuplicatePulses() {
        var gate = HapticCooldownGate(minInterval: 1.2)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(gate.shouldTrigger(at: t0) == true)
        #expect(gate.shouldTrigger(at: t0.addingTimeInterval(0.4)) == false)
        #expect(gate.shouldTrigger(at: t0.addingTimeInterval(1.19)) == false)
        #expect(gate.shouldTrigger(at: t0.addingTimeInterval(1.25)) == true)
    }
}
