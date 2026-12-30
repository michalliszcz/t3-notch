import Foundation
import IOKit
import IOKit.hid

/// Wbudowane wzory haptyki Logitech MX Master 4 (HID++ 2.0 feature 0x19B0).
public enum MX4HapticWaveform: UInt8, Sendable, Equatable {
    case sharpStateChange = 0
    case dampStateChange = 1
    case sharpCollision = 2
    case dampCollision = 3
    case subtleCollision = 4
    case happyAlert = 5
    case angryAlert = 6
    case completed = 7
    case knock = 12

    /// Mapowanie zdarzeń T3 Code na wybrane wzory haptyki.
    public static func waveform(for kind: NotchEventAlert.Kind) -> MX4HapticWaveform {
        switch kind {
        case .needsInput, .needsApproval, .needsAction, .usageLimited, .threadFailed:
            return .happyAlert
        case .threadCompleted:
            return .completed
        }
    }
}

/// Czyste narzędzia protokołu HID++ 2.0 dla MX Master 4 (testowalne bez sprzętu).
public enum MX4HIDPPProtocol {
    public static let vendorID: Int = 0x046D
    public static let productID: Int = 0xB042
    public static let longReportID: UInt8 = 0x11
    public static let longReportLength: Int = 20
    public static let directDeviceIndex: UInt8 = 0xFF
    public static let hapticFeatureID: UInt16 = 0x19B0
    public static let playFunction: UInt8 = 0x04
    public static let softwareID: UInt8 = 0x0A

    public static func makeLongReport(
        featureIndex: UInt8,
        function: UInt8,
        params: [UInt8] = [],
        softwareID: UInt8 = MX4HIDPPProtocol.softwareID
    ) -> [UInt8] {
        var packet = [UInt8](repeating: 0, count: longReportLength)
        packet[0] = longReportID
        packet[1] = directDeviceIndex
        packet[2] = featureIndex
        packet[3] = ((function & 0x0F) << 4) | (softwareID & 0x0F)
        for (i, byte) in params.prefix(longReportLength - 4).enumerated() {
            packet[4 + i] = byte
        }
        return packet
    }

    public static func isErrorResponse(_ report: [UInt8]) -> Bool {
        report.count > 2 && report[2] == 0xFF
    }

    public static func featureIndexFromRootResponse(_ report: [UInt8]) -> UInt8? {
        guard report.count > 4, !isErrorResponse(report), report[4] != 0 else {
            return nil
        }
        return report[4]
    }
}

/// Prosty filtr cooldownu zapobiegający serii nakładających się wibracji.
public struct HapticCooldownGate: Sendable {
    public let minInterval: TimeInterval
    private var lastTriggeredAt: Date?

    public init(minInterval: TimeInterval = 1.2) {
        self.minInterval = minInterval
    }

    public mutating func shouldTrigger(at now: Date) -> Bool {
        if let last = lastTriggeredAt, now.timeIntervalSince(last) < minInterval {
            return false
        }
        lastTriggeredAt = now
        return true
    }
}

/// Bezpośredni kontroler haptyki MX Master 4 przez IOKit HID++ (bez roota i bez pollingu w tle).
public final class MXMasterHapticsController: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.t3notch.mx4-haptics", qos: .userInitiated)
    private var manager: IOHIDManager?
    private var device: IOHIDDevice?
    private var hapticFeatureIndex: UInt8 = 0
    private var lastReport: [UInt8]?
    private var reportBuffer = [UInt8](repeating: 0, count: 64)
    private var cooldownGate: HapticCooldownGate

    public init(minInterval: TimeInterval = 1.2) {
        self.cooldownGate = HapticCooldownGate(minInterval: minInterval)
    }

    deinit {
        disconnectLocked()
    }

    public func trigger(for kind: NotchEventAlert.Kind) {
        let waveform = MX4HapticWaveform.waveform(for: kind)
        queue.async { [weak self] in
            guard let self else { return }
            guard self.cooldownGate.shouldTrigger(at: Date()) else { return }
            _ = self.playLocked(waveform: waveform)
        }
    }

    @discardableResult
    public func playSync(waveform: MX4HapticWaveform) -> Bool {
        queue.sync {
            playLocked(waveform: waveform)
        }
    }

    public func stop() {
        queue.async { [weak self] in
            self?.disconnectLocked()
        }
    }

    // MARK: - HID++ transport (wyłącznie na `queue`)

    private func ensureConnectedLocked() -> Bool {
        if device != nil && hapticFeatureIndex != 0 {
            return true
        }
        disconnectLocked()

        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [
            kIOHIDVendorIDKey: MX4HIDPPProtocol.vendorID,
            kIOHIDProductIDKey: MX4HIDPPProtocol.productID,
        ]
        IOHIDManagerSetDeviceMatching(mgr, matching as CFDictionary)
        guard IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess,
              let devices = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> else {
            return false
        }
        self.manager = mgr

        for dev in devices {
            let maxOut = IOHIDDeviceGetProperty(dev, kIOHIDMaxOutputReportSizeKey as CFString) as? Int ?? 0
            guard maxOut >= MX4HIDPPProtocol.longReportLength else { continue }
            guard IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { continue }

            self.device = dev
            IOHIDDeviceScheduleWithRunLoop(dev, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            IOHIDDeviceRegisterInputReportCallback(dev, &reportBuffer, reportBuffer.count, { context, _, _, _, reportID, report, reportLength in
                guard let context else { return }
                let controller = Unmanaged<MXMasterHapticsController>.fromOpaque(context).takeUnretainedValue()
                let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
                if reportID == CFIndex(MX4HIDPPProtocol.longReportID) || bytes.first == MX4HIDPPProtocol.longReportID {
                    controller.lastReport = bytes
                }
            }, ctx)

            let hi = UInt8((MX4HIDPPProtocol.hapticFeatureID >> 8) & 0xFF)
            let lo = UInt8(MX4HIDPPProtocol.hapticFeatureID & 0xFF)
            if let resp = sendLocked(featureIndex: 0x00, function: 0x00, params: [hi, lo]),
               let idx = MX4HIDPPProtocol.featureIndexFromRootResponse(resp) {
                self.hapticFeatureIndex = idx
                return true
            }
            disconnectLocked()
        }
        return false
    }

    private func disconnectLocked() {
        if let dev = device {
            IOHIDDeviceUnscheduleFromRunLoop(dev, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone))
            device = nil
        }
        if let mgr = manager {
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            manager = nil
        }
        hapticFeatureIndex = 0
        lastReport = nil
    }

    private func sendLocked(featureIndex: UInt8, function: UInt8, params: [UInt8] = []) -> [UInt8]? {
        guard let dev = device else { return nil }
        let packet = MX4HIDPPProtocol.makeLongReport(featureIndex: featureIndex, function: function, params: params)
        lastReport = nil
        let status = IOHIDDeviceSetReport(
            dev,
            kIOHIDReportTypeOutput,
            CFIndex(MX4HIDPPProtocol.longReportID),
            packet,
            packet.count
        )
        guard status == kIOReturnSuccess else {
            return nil
        }
        let deadline = Date().addingTimeInterval(0.35)
        while Date() < deadline {
            CFRunLoopRunInMode(CFRunLoopMode.defaultMode, 0.015, true)
            if let rep = lastReport {
                return rep
            }
        }
        return nil
    }

    private func playLocked(waveform: MX4HapticWaveform) -> Bool {
        for attempt in 0..<2 {
            guard ensureConnectedLocked() else { return false }
            if let resp = sendLocked(
                featureIndex: hapticFeatureIndex,
                function: MX4HIDPPProtocol.playFunction,
                params: [waveform.rawValue]
            ), !MX4HIDPPProtocol.isErrorResponse(resp) {
                return true
            }
            disconnectLocked()
            if attempt == 1 {
                return false
            }
        }
        return false
    }
}
