import Foundation
import IOKit.hid
import Observation
import OSLog

private let log = Logger(subsystem: "com.hal.inputmethod", category: "peripheral")

/// Battery levels of the Logitech devices paired to plugged-in receivers, for the menu bar
/// (D31). Read-only: HAL never writes a receiver or device setting.
///
/// Everything runs on the main run loop, and nothing holds it up: a receiver that is slow to
/// take a request and a device that never answers (it is asleep) both just time out.
@Observable
@MainActor
final class PeripheralBatteryMonitor {
    struct Device: Equatable, Identifiable {
        struct ID: Hashable {
            let receiver: UInt
            let slot: UInt8
        }

        let id: ID
        let name: String
        let kind: HIDPP.DeviceKind
        let battery: HIDPP.Battery
        /// False while it is asleep, switched off or in use elsewhere: the level is its last.
        let isLinked: Bool

        var isLow: Bool {
            guard !battery.isCharging, let percent = battery.percent else { return false }
            return percent <= PeripheralBatteryMonitor.lowPercent
        }
    }

    static let shared = PeripheralBatteryMonitor()
    nonisolated static let lowPercent = 15
    private static let refreshInterval: TimeInterval = 30 * 60
    /// Not heard from for this long, a device is no longer here.
    private static let memory: TimeInterval = 24 * 60 * 60

    private(set) var devices: [Device] = []

    var hasLowBattery: Bool { devices.contains(where: \.isLow) }

    @ObservationIgnored private var manager: IOHIDManager?
    @ObservationIgnored private var receivers: [Receiver] = []

    private init() {}

    func start() {
        guard manager == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        // The HID++ long-report collection; Logitech's other vendor-page devices lack it.
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDVendorIDKey: 0x046D,
            kIOHIDDeviceUsagePageKey: 0xFF00,
            kIOHIDDeviceUsageKey: 0x0002,
        ] as CFDictionary)
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { _, _, _, device in
            MainActor.assumeIsolated { PeripheralBatteryMonitor.shared.receiverAdded(device) }
        }, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { _, _, _, device in
            MainActor.assumeIsolated { PeripheralBatteryMonitor.shared.receiverRemoved(device) }
        }, nil)
        IOHIDManagerRegisterInputReportCallback(manager, { _, _, sender, _, _, report, length in
            guard let sender else { return }
            let key = UInt(bitPattern: sender)
            let bytes = Array(UnsafeBufferPointer(start: report, count: length))
            MainActor.assumeIsolated { PeripheralBatteryMonitor.shared.received(bytes, from: key) }
        }, nil)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let status = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if status != kIOReturnSuccess {
            log.error("IOHIDManagerOpen failed: \(status)")
        }
        self.manager = manager

        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { _ in
            MainActor.assumeIsolated { PeripheralBatteryMonitor.shared.refresh() }
        }
        timer.tolerance = Self.refreshInterval / 10
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Asks every device within reach for its level. Answers arrive one by one.
    func refresh() {
        publish()
        receivers.forEach { $0.reportPairedDevices() }
    }

    // MARK: Receivers

    private func receiverAdded(_ device: IOHIDDevice) {
        let receiver = Receiver(device: device)
        receivers.append(receiver)
        log.info("Receiver added pid=\(receiver.productID, format: .hex)")
        receiver.reportPairedDevices()
    }

    private func receiverRemoved(_ device: IOHIDDevice) {
        let key = Receiver.key(of: device)
        guard let index = receivers.firstIndex(where: { $0.key == key }) else { return }
        let receiver = receivers.remove(at: index)
        receiver.cancelAll()
        log.info("Receiver removed pid=\(receiver.productID, format: .hex)")
        publish()
    }

    private func received(_ report: [UInt8], from key: UInt) {
        guard let receiver = receivers.first(where: { $0.key == key }) else { return }
        if receiver.consumeReply(report) { return }
        if let change = HIDPP.linkChange(in: report) {
            receiver.linkChanged(change)
            publish()
            if change.isLinked {
                Task { @MainActor in await self.query(change.device, on: receiver) }
            }
            return
        }
        for (slot, paired) in receiver.paired {
            guard let feature = paired.feature,
                  let payload = HIDPP.event(from: slot, featureIndex: feature.index, in: report),
                  let battery = HIDPP.battery(feature.kind, payload: payload)
            else { continue }
            update(battery, of: slot, on: receiver)
        }
    }

    // MARK: Devices

    /// Name, battery feature, then level. The first two are cached, so a refresh is one read.
    private func query(_ slot: UInt8, on receiver: Receiver) async {
        guard receiver.paired[slot]?.isQuerying == false else { return }
        receiver.paired[slot]?.isQuerying = true
        defer { receiver.paired[slot]?.isQuerying = false }

        if receiver.paired[slot]?.name == nil {
            receiver.paired[slot]?.name = await name(of: slot, on: receiver)
        }
        if receiver.paired[slot]?.feature == nil {
            for kind in HIDPP.BatteryFeature.allCases {
                // No reply at all means asleep or gone: stop rather than time out three times.
                guard case .payload(let found)? = await receiver.featureIndex(of: kind.rawValue, device: slot)
                else { return }
                if found[0] != 0 {
                    receiver.paired[slot]?.feature = (found[0], kind)
                    break
                }
            }
        }
        guard let feature = receiver.paired[slot]?.feature,
              case .payload(let payload)? = await receiver.call(
                  device: slot, featureIndex: feature.index, function: feature.kind.readFunction),
              let battery = HIDPP.battery(feature.kind, payload: payload)
        else { return }
        update(battery, of: slot, on: receiver)
    }

    /// The receiver's short codename; Bolt receivers keep names elsewhere, so fall back to the
    /// device's own full name.
    private func name(of slot: UInt8, on receiver: Receiver) async -> String? {
        if case .payload(let payload)? = await receiver.send(HIDPP.codenameRequest(device: slot)),
           let codename = HIDPP.codename(of: slot, from: payload) {
            return codename
        }
        guard case .payload(let found)? = await receiver.featureIndex(of: HIDPP.deviceNameFeature, device: slot),
              found[0] != 0,
              case .payload(let count)? = await receiver.call(device: slot, featureIndex: found[0], function: 0)
        else { return nil }
        let length = Int(count[0])
        var bytes: [UInt8] = []
        while bytes.count < length {
            guard case .payload(let chunk)? = await receiver.call(
                      device: slot, featureIndex: found[0], function: 1, params: [UInt8(bytes.count)]),
                  !chunk.isEmpty
            else { return nil }
            bytes += chunk
        }
        return String(decoding: bytes.prefix(length), as: UTF8.self)
    }

    private func update(_ battery: HIDPP.Battery, of slot: UInt8, on receiver: Receiver) {
        if receiver.paired[slot]?.battery != battery {
            log.info("Battery device=\(slot) level=\(battery.percent ?? -1) charging=\(battery.isCharging)")
        }
        receiver.paired[slot]?.battery = battery
        receiver.paired[slot]?.lastRead = .now
        publish()
    }

    private func publish() {
        let current = receivers.flatMap { receiver in
            receiver.paired.compactMap { slot, paired -> Device? in
                guard let battery = paired.battery, paired.lastRead.timeIntervalSinceNow > -Self.memory
                else { return nil }
                return Device(id: .init(receiver: receiver.key, slot: slot), name: paired.name ?? "Device \(slot)",
                              kind: paired.kind, battery: battery, isLinked: paired.isLinked)
            }
        }.sorted { ($0.name, $0.id.receiver, $0.id.slot) < ($1.name, $1.id.receiver, $1.id.slot) }
        if current != devices { devices = current }
    }
}

/// What is known about the device in one of a receiver's slots.
private struct Paired {
    let productID: UInt16
    var kind = HIDPP.DeviceKind.other
    var isLinked = false
    var name: String?
    var feature: (index: UInt8, kind: HIDPP.BatteryFeature)?
    var battery: HIDPP.Battery?
    var lastRead = Date.distantPast
    var isQuerying = false
}

/// One plugged-in receiver: a serial request queue over its HID++ interface, plus what is
/// known about each paired device.
@MainActor
private final class Receiver {
    private struct Pending {
        let request: [UInt8]
        let continuation: CheckedContinuation<HIDPP.Reply?, Never>
    }

    /// Keeps a request's bytes in place until IOKit is done with them.
    private final class Write {
        let bytes: UnsafeMutableBufferPointer<UInt8>
        let finished: @MainActor (IOReturn) -> Void

        init(_ request: [UInt8], finished: @escaping @MainActor (IOReturn) -> Void) {
            bytes = .allocate(capacity: request.count)
            _ = bytes.initialize(from: request)
            self.finished = finished
        }

        deinit { bytes.deallocate() }
    }

    private static let writeTimeout: CFTimeInterval = 500  // ms
    /// A sleeping G915 TKL misses 0.5 s but answers within 3 s (D31).
    private static let replyTimeout: Duration = .seconds(3)

    let device: IOHIDDevice
    let key: UInt
    let productID: UInt32
    var paired: [UInt8: Paired] = [:]
    private var queue: [Pending] = []
    private var inFlight: Pending?
    private var generation = 0
    private var softwareID = HIDPP.softwareIDs.lowerBound

    static func key(of device: IOHIDDevice) -> UInt {
        UInt(bitPattern: Unmanaged.passUnretained(device).toOpaque())
    }

    init(device: IOHIDDevice) {
        self.device = device
        key = Self.key(of: device)
        productID = (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? NSNumber)?.uint32Value ?? 0
    }

    /// Another device in the slot starts with a clean sheet.
    func linkChanged(_ change: HIDPP.LinkChange) {
        if paired[change.device]?.productID != change.productID {
            paired[change.device] = Paired(productID: change.productID)
        }
        paired[change.device]?.kind = change.kind
        paired[change.device]?.isLinked = change.isLinked
    }

    // MARK: Requests

    /// Answered through the 0x41 notifications the monitor already handles.
    func reportPairedDevices() {
        Task { @MainActor in _ = await self.send(HIDPP.reportPairedDevices) }
    }

    func featureIndex(of feature: UInt16, device: UInt8) async -> HIDPP.Reply? {
        await send(HIDPP.featureIndexRequest(device: device, feature: feature, softwareID: nextSoftwareID()))
    }

    func call(device: UInt8, featureIndex: UInt8, function: UInt8, params: [UInt8] = []) async -> HIDPP.Reply? {
        await send(HIDPP.featureRequest(device: device, featureIndex: featureIndex, function: function,
                                        params: params, softwareID: nextSoftwareID()))
    }

    func send(_ request: [UInt8]) async -> HIDPP.Reply? {
        await withCheckedContinuation { continuation in
            queue.append(Pending(request: request, continuation: continuation))
            pump()
        }
    }

    /// True when `report` answered the request in flight.
    func consumeReply(_ report: [UInt8]) -> Bool {
        guard let pending = inFlight, let reply = HIDPP.reply(to: pending.request, in: report) else {
            return false
        }
        finish(reply)
        return true
    }

    func cancelAll() {
        let waiting = (inFlight.map { [$0] } ?? []) + queue
        inFlight = nil
        queue = []
        waiting.forEach { $0.continuation.resume(returning: nil) }
    }

    private func nextSoftwareID() -> UInt8 {
        defer {
            softwareID = softwareID == HIDPP.softwareIDs.upperBound ? HIDPP.softwareIDs.lowerBound : softwareID + 1
        }
        return softwareID
    }

    private func pump() {
        guard inFlight == nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        inFlight = next
        generation += 1
        let token = generation
        let status = write(next.request) { [weak self] status in self?.writeFinished(status, token: token) }
        guard status == kIOReturnSuccess else { return writeFinished(status, token: token) }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.replyTimeout)
            guard let self, self.generation == token, self.inFlight != nil else { return }
            self.finish(nil)
        }
    }

    /// Returns at once. The synchronous call would hold up typing for as long as the receiver
    /// takes, up to a second.
    private func write(_ request: [UInt8], finished: @escaping @MainActor (IOReturn) -> Void) -> IOReturn {
        let write = Write(request, finished: finished)
        let context = Unmanaged.passRetained(write)
        let status = IOHIDDeviceSetReportWithCallback(
            device, kIOHIDReportTypeOutput, CFIndex(request[0]), write.bytes.baseAddress!, request.count,
            Self.writeTimeout, { context, status, _, _, _, _, _ in
                guard let context else { return }
                let write = Unmanaged<Write>.fromOpaque(context).takeRetainedValue()
                let finished = write.finished
                MainActor.assumeIsolated { finished(status) }
            }, context.toOpaque())
        // Refused outright, it never calls back.
        if status != kIOReturnSuccess { context.release() }
        return status
    }

    /// A report that was sent is answered through `consumeReply`; one that was not never will be.
    private func writeFinished(_ status: IOReturn, token: Int) {
        guard status != kIOReturnSuccess, generation == token, inFlight != nil else { return }
        log.error("HID++ write failed pid=\(self.productID, format: .hex): \(status)")
        finish(nil)
    }

    private func finish(_ reply: HIDPP.Reply?) {
        let pending = inFlight
        inFlight = nil
        pending?.continuation.resume(returning: reply)
        pump()
    }
}
