import Foundation
import IOKit
import IOKit.hid

/// Wbudowane wzory haptyki Logitech HID++ 2.0 (feature 0x19B0, np. MX Master 4).
public enum MX4HapticWaveform: UInt8, Sendable, Equatable, CaseIterable, Codable {
    case sharpStateChange = 0
    case dampStateChange = 1
    case sharpCollision = 2
    case dampCollision = 3
    case subtleCollision = 4
    case happyAlert = 5
    case angryAlert = 6
    case completed = 7
    case knock = 12

    /// Zestaw najczytelniejszych wzorów pokazywanych w menu ustawień.
    public static let menuChoices: [MX4HapticWaveform] = [
        .happyAlert,
        .completed,
        .dampStateChange,
        .knock,
        .subtleCollision,
    ]

    public var displayName: String {
        switch self {
        case .sharpStateChange: L10n.pick("Sharp state change", pl: "Ostry impuls")
        case .dampStateChange: L10n.pick("Soft pulse", pl: "Miękki impuls")
        case .sharpCollision: L10n.pick("Sharp click", pl: "Ostre kliknięcie")
        case .dampCollision: L10n.pick("Soft click", pl: "Miękkie kliknięcie")
        case .subtleCollision: L10n.pick("Subtle click", pl: "Delikatne kliknięcie")
        case .happyAlert: L10n.pick("Happy alert", pl: "Przyjemny alert")
        case .angryAlert: L10n.pick("Urgent alert", pl: "Mocny alert")
        case .completed: L10n.pick("Completed", pl: "Ukończono")
        case .knock: L10n.pick("Knock", pl: "Pukanie")
        }
    }

    /// Domyślne mapowanie zdarzeń T3 Code na wzory haptyki.
    public static func waveform(for kind: NotchEventAlert.Kind) -> MX4HapticWaveform {
        switch kind {
        case .needsInput, .needsApproval, .needsAction, .usageLimited, .threadFailed:
            return .happyAlert
        case .threadCompleted:
            return .completed
        }
    }
}

/// Konfiguracja powiadomień haptycznych (osobny wzór dla decyzji/uwagi i zakończenia wątku).
public struct HapticFeedbackConfig: Sendable, Equatable {
    public var isEnabled: Bool
    public var decisionWaveform: MX4HapticWaveform?
    public var completedWaveform: MX4HapticWaveform?

    public init(
        isEnabled: Bool = false,
        decisionWaveform: MX4HapticWaveform? = .happyAlert,
        completedWaveform: MX4HapticWaveform? = .completed
    ) {
        self.isEnabled = isEnabled
        self.decisionWaveform = decisionWaveform
        self.completedWaveform = completedWaveform
    }

    public func waveform(for kind: NotchEventAlert.Kind) -> MX4HapticWaveform? {
        guard isEnabled else { return nil }
        switch kind {
        case .needsInput, .needsApproval, .needsAction, .usageLimited, .threadFailed:
            return decisionWaveform
        case .threadCompleted:
            return completedWaveform
        }
    }
}

/// Czyste narzędzia protokołu HID++ 2.0 dla urządzeń Logitech z feature 0x19B0 (testowalne bez sprzętu).
public enum MX4HIDPPProtocol {
    public static let vendorID: Int = 0x046D
    public static let mxMaster4ProductID: Int = 0xB042
    public static let boltReceiverProductIDs: Set<Int> = [0xC548, 0xC547, 0xC52B]
    public static let longReportID: UInt8 = 0x11
    public static let longReportLength: Int = 20
    public static let directDeviceIndex: UInt8 = 0xFF
    public static let hapticFeatureID: UInt16 = 0x19B0
    public static let playFunction: UInt8 = 0x04
    public static let softwareID: UInt8 = 0x0A

    public static func candidateDeviceIndices(productID: Int, preferredSlot: UInt8? = nil) -> [UInt8] {
        var indices: [UInt8] = []
        if let preferred = preferredSlot {
            indices.append(preferred)
        }
        if boltReceiverProductIDs.contains(productID) {
            for slot: UInt8 in 1...6 where !indices.contains(slot) {
                indices.append(slot)
            }
        } else if !indices.contains(directDeviceIndex) {
            indices.append(directDeviceIndex)
        }
        return indices
    }

    public static func makeLongReport(
        deviceIndex: UInt8 = MX4HIDPPProtocol.directDeviceIndex,
        featureIndex: UInt8,
        function: UInt8,
        params: [UInt8] = [],
        softwareID: UInt8 = MX4HIDPPProtocol.softwareID
    ) -> [UInt8] {
        var packet = [UInt8](repeating: 0, count: longReportLength)
        packet[0] = longReportID
        packet[1] = deviceIndex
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

/// Informacja o wykrytej myszce Logitech z haptyką.
public struct DetectedHapticDevice: Sendable, Equatable {
    public let name: String
    public let productID: Int
    public let deviceIndex: UInt8
    public let hapticFeatureIndex: UInt8

    public init(name: String, productID: Int, deviceIndex: UInt8, hapticFeatureIndex: UInt8) {
        self.name = name
        self.productID = productID
        self.deviceIndex = deviceIndex
        self.hapticFeatureIndex = hapticFeatureIndex
    }
}

/// Stan pojedynczej, krótkotrwałej sesji HID++ (żyje wyłącznie na jednym wątku i jednym CFRunLoop).
private final class SingleCallHIDBox {
    var lastReport: [UInt8]?
    var reportBuffer = [UInt8](repeating: 0, count: 64)
}

/// Bezpośredni kontroler haptyki Logitech (MX Master 4 i inne modele z HID++ 0x19B0, BLE + Logi Bolt).
/// Każde wywołanie otwiera i zamyka uchwyt IOKit na jednym CFRunLoop przez `defer`,
/// dzięki czemu nigdy nie trzyma zasobów w tle i nie wywala CFRunLoop między wątkami GCD.
public final class MXMasterHapticsController: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.t3notch.mx4-haptics", qos: .userInitiated)
    private var cooldownGate: HapticCooldownGate
    private var lastKnownDevice: DetectedHapticDevice?

    public init(minInterval: TimeInterval = 1.2) {
        self.cooldownGate = HapticCooldownGate(minInterval: minInterval)
    }

    public func trigger(for kind: NotchEventAlert.Kind, config: HapticFeedbackConfig) {
        guard let waveform = config.waveform(for: kind) else { return }
        queue.async { [weak self] in
            guard let self else { return }
            guard self.cooldownGate.shouldTrigger(at: Date()) else { return }
            _ = self.playInFreshSession(waveform: waveform)
        }
    }

    public func playAsync(waveform: MX4HapticWaveform) {
        queue.async { [weak self] in
            _ = self?.playInFreshSession(waveform: waveform)
        }
    }

    @discardableResult
    public func playSync(waveform: MX4HapticWaveform) -> Bool {
        queue.sync {
            playInFreshSession(waveform: waveform)
        }
    }

    public func probeDeviceName(completion: @escaping @Sendable (String?) -> Void) {
        queue.async { [weak self] in
            let detected = self?.probeInFreshSession()
            completion(detected?.name)
        }
    }

    public func probeDeviceSync() -> DetectedHapticDevice? {
        queue.sync {
            probeInFreshSession()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            self?.lastKnownDevice = nil
        }
    }

    // MARK: - Krótkotrwała sesja HID++ na bieżącym CFRunLoop (wyłącznie na `queue`)

    private func withHIDDevices(_ body: (Set<IOHIDDevice>, CFRunLoop) -> Bool) -> Bool {
        guard let runLoop = CFRunLoopGetCurrent() else { return false }
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [
            kIOHIDVendorIDKey: MX4HIDPPProtocol.vendorID,
        ]
        IOHIDManagerSetDeviceMatching(mgr, matching as CFDictionary)
        guard IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            return false
        }
        defer {
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        guard let devices = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>, !devices.isEmpty else {
            return false
        }
        return body(devices, runLoop)
    }

    private func sendAndWait(
        device: IOHIDDevice,
        box: SingleCallHIDBox,
        deviceIndex: UInt8,
        featureIndex: UInt8,
        function: UInt8,
        params: [UInt8] = [],
        timeout: TimeInterval = 0.25
    ) -> [UInt8]? {
        let packet = MX4HIDPPProtocol.makeLongReport(
            deviceIndex: deviceIndex,
            featureIndex: featureIndex,
            function: function,
            params: params
        )
        box.lastReport = nil
        let status = IOHIDDeviceSetReport(
            device,
            kIOHIDReportTypeOutput,
            CFIndex(MX4HIDPPProtocol.longReportID),
            packet,
            packet.count
        )
        guard status == kIOReturnSuccess else {
            return nil
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            CFRunLoopRunInMode(CFRunLoopMode.defaultMode, 0.015, true)
            if let rep = box.lastReport {
                return rep
            }
        }
        return nil
    }

    private func sortedCandidates(_ devices: Set<IOHIDDevice>) -> [IOHIDDevice] {
        let preferredPID = lastKnownDevice?.productID ?? MX4HIDPPProtocol.mxMaster4ProductID
        return devices
            .filter { dev in
                let maxOut = IOHIDDeviceGetProperty(dev, kIOHIDMaxOutputReportSizeKey as CFString) as? Int ?? 0
                return maxOut >= MX4HIDPPProtocol.longReportLength
            }
            .sorted { lhs, rhs in
                let lPID = IOHIDDeviceGetProperty(lhs, kIOHIDProductIDKey as CFString) as? Int ?? 0
                let rPID = IOHIDDeviceGetProperty(rhs, kIOHIDProductIDKey as CFString) as? Int ?? 0
                if (lPID == preferredPID) != (rPID == preferredPID) {
                    return lPID == preferredPID
                }
                return lPID < rPID
            }
    }

    private func deviceDisplayName(_ dev: IOHIDDevice, productID: Int) -> String {
        if let model = IOHIDDeviceGetProperty(dev, kIOHIDModelNumberKey as CFString) as? String, !model.isEmpty {
            return model
        }
        if let product = IOHIDDeviceGetProperty(dev, kIOHIDProductKey as CFString) as? String, !product.isEmpty {
            return product
        }
        if productID == MX4HIDPPProtocol.mxMaster4ProductID {
            return "MX Master 4"
        }
        return "Logitech (0x\(String(productID, radix: 16).uppercased()))"
    }

    private func resolveAndOptionallyPlay(waveform: MX4HapticWaveform?) -> DetectedHapticDevice? {
        var found: DetectedHapticDevice? = nil
        let hi = UInt8((MX4HIDPPProtocol.hapticFeatureID >> 8) & 0xFF)
        let lo = UInt8(MX4HIDPPProtocol.hapticFeatureID & 0xFF)

        _ = withHIDDevices { devices, runLoop in
            for dev in sortedCandidates(devices) {
                guard IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
                    continue
                }
                let box = SingleCallHIDBox()
                IOHIDDeviceScheduleWithRunLoop(dev, runLoop, CFRunLoopMode.defaultMode.rawValue)
                let ctx = Unmanaged.passUnretained(box).toOpaque()
                IOHIDDeviceRegisterInputReportCallback(dev, &box.reportBuffer, box.reportBuffer.count, { context, _, _, _, reportID, report, reportLength in
                    guard let context else { return }
                    let state = Unmanaged<SingleCallHIDBox>.fromOpaque(context).takeUnretainedValue()
                    let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
                    if reportID == CFIndex(MX4HIDPPProtocol.longReportID) || bytes.first == MX4HIDPPProtocol.longReportID {
                        state.lastReport = bytes
                    }
                }, ctx)

                defer {
                    IOHIDDeviceUnscheduleFromRunLoop(dev, runLoop, CFRunLoopMode.defaultMode.rawValue)
                    IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone))
                }

                let pid = IOHIDDeviceGetProperty(dev, kIOHIDProductIDKey as CFString) as? Int ?? 0
                let preferredSlot = (lastKnownDevice?.productID == pid) ? lastKnownDevice?.deviceIndex : nil
                let indices = MX4HIDPPProtocol.candidateDeviceIndices(productID: pid, preferredSlot: preferredSlot)

                for devIdx in indices {
                    guard let resp = sendAndWait(
                        device: dev,
                        box: box,
                        deviceIndex: devIdx,
                        featureIndex: 0x00,
                        function: 0x00,
                        params: [hi, lo]
                    ), let featIdx = MX4HIDPPProtocol.featureIndexFromRootResponse(resp) else {
                        continue
                    }

                    let detected = DetectedHapticDevice(
                        name: deviceDisplayName(dev, productID: pid),
                        productID: pid,
                        deviceIndex: devIdx,
                        hapticFeatureIndex: featIdx
                    )
                    lastKnownDevice = detected

                    if let wf = waveform {
                        guard let playResp = sendAndWait(
                            device: dev,
                            box: box,
                            deviceIndex: devIdx,
                            featureIndex: featIdx,
                            function: MX4HIDPPProtocol.playFunction,
                            params: [wf.rawValue]
                        ), !MX4HIDPPProtocol.isErrorResponse(playResp) else {
                            continue
                        }
                    }

                    found = detected
                    return true
                }
            }
            return false
        }
        return found
    }

    private func playInFreshSession(waveform: MX4HapticWaveform) -> Bool {
        resolveAndOptionallyPlay(waveform: waveform) != nil
    }

    private func probeInFreshSession() -> DetectedHapticDevice? {
        resolveAndOptionallyPlay(waveform: nil)
    }
}
