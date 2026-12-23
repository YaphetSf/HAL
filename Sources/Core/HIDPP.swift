import Foundation

/// Logitech HID++ framing and battery decoding (D31). Bytes in, values out; the IOKit side
/// lives in Peripheral/.
///
/// Both protocol generations reply the same way: the receiver or device echoes request bytes
/// 1...3 (device index, sub ID or feature index, register or function|software ID). An error
/// carries those three bytes one place later, behind 0x8F (HID++ 1.0) or 0xFF (HID++ 2.0).
enum HIDPP {
    static let shortReport: UInt8 = 0x10
    static let longReport: UInt8 = 0x11
    static let longLength = 20
    static let receiverIndex: UInt8 = 0xFF
    /// Every program sees every reply, and tells its own by this nibble. Zero marks reports the
    /// device sends on its own, and LinearMouse uses 8.
    static let softwareIDs: ClosedRange<UInt8> = 0xA...0xF
    static let deviceNameFeature: UInt16 = 0x0005

    struct Battery: Equatable {
        /// nil while charging, if the device cannot tell how far it has got.
        var percent: Int?
        /// On external power, including full and still plugged in.
        var isCharging: Bool
    }

    enum BatteryFeature: UInt16, CaseIterable {
        case unified = 0x1004
        case status = 0x1000
        case voltage = 0x1001

        /// Reads the current level. Battery events reuse this function's payload layout.
        var readFunction: UInt8 { self == .unified ? 1 : 0 }
    }

    enum Reply: Equatable {
        case payload([UInt8])
        case error
    }

    enum DeviceKind: Equatable {
        case keyboard
        case mouse
        case other

        /// The low nibble of a 0x41 notification's flags byte.
        init(nibble: UInt8) {
            switch nibble {
            case 0x01, 0x03: self = .keyboard  // keyboard, numpad
            case 0x02, 0x08: self = .mouse     // mouse, trackball
            default: self = .other
            }
        }
    }

    // MARK: Requests

    /// - Parameter softwareID: comes back in the reply. A lookup that differs from the last
    ///   one in nothing else needs a new ID, or a late reply to the first would answer the
    ///   second.
    static func featureRequest(device: UInt8, featureIndex: UInt8, function: UInt8,
                               params: [UInt8] = [], softwareID: UInt8) -> [UInt8] {
        var report = [UInt8](repeating: 0, count: longLength)
        report[0] = longReport
        report[1] = device
        report[2] = featureIndex
        report[3] = function << 4 | softwareID
        report.replaceSubrange(4..<4 + params.count, with: params)
        return report
    }

    /// Root feature (index 0), function 0: where `feature` sits on the device, 0 if absent.
    static func featureIndexRequest(device: UInt8, feature: UInt16, softwareID: UInt8) -> [UInt8] {
        featureRequest(device: device, featureIndex: 0, function: 0,
                       params: [UInt8(feature >> 8), UInt8(feature & 0xFF)], softwareID: softwareID)
    }

    /// Receiver register 0x02: report every paired device's link state as if it had just
    /// connected. Answered by one 0x41 notification per paired device.
    static let reportPairedDevices: [UInt8] = [shortReport, receiverIndex, 0x80, 0x02, 0x02, 0, 0]

    /// Receiver register 0xB5: the short name of the device paired at `device` (1-based).
    static func codenameRequest(device: UInt8) -> [UInt8] {
        [shortReport, receiverIndex, 0x83, 0xB5, 0x40 + device - 1, 0, 0]
    }

    // MARK: Reports

    static func reply(to request: [UInt8], in report: [UInt8]) -> Reply? {
        guard report.count >= 7, request.count >= 4,
              report[0] == shortReport || report[0] == longReport,
              report[1] == request[1]
        else { return nil }
        if report[2] == request[2] && report[3] == request[3] {
            // A long register holds several records, and LinearMouse reads the others.
            if request[2] == 0x83, report[4] != request[4] { return nil }
            return .payload(Array(report[4...]))
        }
        if report[2] == 0x8F || report[2] == 0xFF, report[3] == request[2], report[4] == request[3] {
            return .error
        }
        return nil
    }

    struct LinkChange: Equatable {
        let device: UInt8
        let isLinked: Bool
        let kind: DeviceKind
        /// Tells one paired device from another that later takes its slot.
        let productID: UInt16
    }

    /// The receiver's 0x41 notification: a paired device connected, or dropped its link.
    static func linkChange(in report: [UInt8]) -> LinkChange? {
        guard report.count >= 7, report[0] == shortReport, report[2] == 0x41,
              (1...6).contains(report[1])
        else { return nil }
        return LinkChange(device: report[1], isLinked: report[4] & 0x40 == 0,
                          kind: DeviceKind(nibble: report[4] & 0x0F),
                          productID: UInt16(report[6]) << 8 | UInt16(report[5]))
    }

    /// The payload of a report `device` sent on its own on `featureIndex`.
    static func event(from device: UInt8, featureIndex: UInt8, in report: [UInt8]) -> [UInt8]? {
        guard report.count >= 7, report[0] == longReport, report[1] == device,
              report[2] == featureIndex, report[3] & 0x0F == 0
        else { return nil }
        return Array(report[4...])
    }

    /// Codename reply payload: [slot asked for, length, ASCII…].
    static func codename(of device: UInt8, from payload: [UInt8]) -> String? {
        guard payload.count >= 2, payload[0] == 0x40 + device - 1 else { return nil }
        let length = Int(payload[1])
        guard length > 0, payload.count >= 2 + length else { return nil }
        return String(decoding: payload[2..<2 + length], as: UTF8.self)
    }

    static func battery(_ feature: BatteryFeature, payload: [UInt8]) -> Battery? {
        guard payload.count >= 4 else { return nil }
        switch feature {
        case .unified:
            // [state of charge %, level flags, status, external power]. A device without a
            // percentage reports 0 and only the coarse level flags. Status 1 is charging,
            // 2 slowly, 3 full; 4 is a fault.
            let percent = payload[0] > 0 ? Int(payload[0]) : approximatePercent(levelFlags: payload[1])
            return Battery(percent: percent, isCharging: (1...3).contains(payload[2]))
        case .status:
            // [level %, next level %, status]. Status 1 is recharging, 2 almost full, 3 full,
            // 4 slowly; in those the level is 0, for unknown.
            let isCharging = (1...4).contains(payload[2])
            if payload[0] > 0 { return Battery(percent: Int(payload[0]), isCharging: isCharging) }
            return isCharging ? Battery(percent: payload[2] == 3 ? 100 : nil, isCharging: true) : nil
        case .voltage:
            // [millivolts, big-endian; flags]. Bit 7 is external power, and then 1 in the low
            // bits means full. Charging lifts the voltage, so it says nothing about the level.
            if payload[2] & 0x80 != 0 {
                return Battery(percent: payload[2] & 0x07 == 1 ? 100 : nil, isCharging: true)
            }
            return Battery(percent: percent(millivolts: Int(payload[0]) << 8 | Int(payload[1])), isCharging: false)
        }
    }

    /// Solaar's `BatteryLevelApproximation` for the 0x1004 level flags.
    private static func approximatePercent(levelFlags: UInt8) -> Int {
        if levelFlags & 0x08 != 0 { return 90 }
        if levelFlags & 0x04 != 0 { return 50 }
        if levelFlags & 0x02 != 0 { return 20 }
        if levelFlags & 0x01 != 0 { return 5 }
        return 0
    }

    /// Solaar's measured discharge points (`estimate_battery_level_percentage`), interpolated
    /// linearly. Data, not code (D20).
    private static let dischargeCurve: [(millivolts: Int, percent: Int)] = [
        (4186, 100), (4067, 90), (3989, 80), (3922, 70), (3859, 60), (3811, 50), (3778, 40),
        (3751, 30), (3717, 20), (3671, 10), (3646, 5), (3579, 2), (3500, 0),
    ]

    static func percent(millivolts: Int) -> Int {
        guard let top = dischargeCurve.first, let bottom = dischargeCurve.last else { return 0 }
        if millivolts >= top.millivolts { return top.percent }
        if millivolts <= bottom.millivolts { return bottom.percent }
        for (high, low) in zip(dischargeCurve, dischargeCurve.dropFirst()) where millivolts >= low.millivolts {
            let fraction = Double(millivolts - low.millivolts) / Double(high.millivolts - low.millivolts)
            return Int((Double(low.percent) + fraction * Double(high.percent - low.percent)).rounded())
        }
        return 0
    }
}
