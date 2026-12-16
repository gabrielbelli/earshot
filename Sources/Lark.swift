// Hollyland Lark M2 USB-C receiver (3547:0007), through its vendor HID report 0x55.
//
// The desktop upgrader calls this framing hid_hup. A read is a 64-byte output report:
// 55 AA DD <cmd> <40 | device> 00 00 <xor>, and the xor covers those six frame bytes.
// Device 0 is the receiver, 1 is mic 1, 2 is mic 2. The reply starts BB DD, with bit 7
// set on the control byte, and the upgrader skips the xor on that reply.
//
// Command 10 is the link report: byte 0 mic 1 linked (01), byte 1 mic 2, byte 2 mic 1
// battery, byte 3 mic 2 battery. The receiver sends nothing until asked.
// Command 03 is four firmware bytes, command 15 is a serial string.
// Commands 09 and 0d put a device into firmware update. This file never sends them.

import Foundation
import IOKit.hid

let larkVendorID = 0x3547
let larkProductID = 0x0007
let larkDisplayName = "Lark M2"
private let larkReportID: UInt8 = 0x55
/// While a firmware or serial reply is missing, it is asked for again every this many polls.
private let larkInfoRetryEvery = 5

/// Menu name for a Lark receiver. Its USB product string, "Wireless microphone", does not say Lark.
func larkLabel(_ usbName: String) -> String {
    usbName.caseInsensitiveCompare("Wireless microphone") == .orderedSame ? larkDisplayName : usbName
}

/// The only commands Earshot sends. The firmware-update commands (09, 0d) are deliberately not
/// here, so they cannot be sent.
enum LarkCommand: UInt8, CaseIterable {
    case link = 0x10
    case firmware = 0x03
    case serial = 0x15
}

/// A read request: report ID 55, then AA DD <cmd> <40 | device> 00 00 <xor>, zero-padded to 64 bytes.
func larkRequest(_ command: LarkCommand, device: UInt8) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 64)
    bytes[0] = larkReportID
    bytes[1] = 0xAA
    bytes[2] = 0xDD
    bytes[3] = command.rawValue
    bytes[4] = 0x40 | (device & 0x0f)
    var xor: UInt8 = 0
    for byte in bytes[1...6] { xor ^= byte }
    bytes[7] = xor
    return bytes
}

struct LarkReply: Equatable {
    var command: UInt8
    var device: Int
    var payload: [UInt8]
}

/// Decodes a reply frame. macOS usually leaves the report ID in the buffer; when it only passes it
/// beside the buffer, `reportID` puts it back. Nil for anything that is not a reply from the receiver.
func parseLarkReply(_ bytes: [UInt8], reportID: UInt32) -> LarkReply? {
    guard bytes.count >= 7 else { return nil }
    var raw = bytes
    if reportID == UInt32(larkReportID) && raw.first != larkReportID {
        raw.insert(larkReportID, at: 0)
    }
    let start = raw.first == larkReportID ? 1 : 0
    guard start + 6 <= raw.count else { return nil }
    guard raw[start] == 0xBB, raw[start + 1] == 0xDD else { return nil }
    let ctl = raw[start + 3]
    // Bit 7 marks a reply. Without it this is an echo of a host frame.
    guard ctl & 0x80 != 0 else { return nil }
    let len = (Int(raw[start + 4]) << 8) | Int(raw[start + 5])
    let payloadAt = start + 6
    guard len <= 48, payloadAt + len <= raw.count else { return nil }
    return LarkReply(command: raw[start + 2], device: Int(ctl & 0x0f), payload: Array(raw[payloadAt..<(payloadAt + len)]))
}

/// Link and battery of both transmitters from a link-report payload. Nil when it is too short.
func larkLinks(_ payload: [UInt8]) -> [(linked: Bool, battery: Int)]? {
    guard payload.count >= 4 else { return nil }
    return (0..<2).map { i in
        let linked = payload[i] == 0x01
        return (linked, linked ? min(Int(payload[i + 2]), 100) : 0)
    }
}

struct LarkMic: Equatable {
    var linked = false
    var battery = 0
    var version = ""
    var serial = ""
}

final class Lark {
    var onChange: (() -> Void)?
    private(set) var present = false
    /// The dongle's product string, "Wireless microphone" on the Lark M2.
    private(set) var name = larkDisplayName
    /// What to call it in the menu. The USB product string does not say Lark.
    var menuTitle: String { larkLabel(name) }
    private(set) var mics = [LarkMic(), LarkMic()]
    private(set) var receiverVersion = ""
    private(set) var receiverSerial = ""
    /// A transmitter is on and linked. The dongle alone does not count: with no mic it sends silence.
    var micLinked: Bool { mics.contains(where: \.linked) }
    /// True once a link report has arrived, or enough polls went unanswered. Until then
    /// `micLinked` is not evidence that the mic is off.
    var linkKnown: Bool { linkWatch.known }
    /// What routing may rely on: no receiver, or one that has reported.
    var routingKnown: Bool { !present || linkKnown }
    private var linkWatch = ReportWatch()
    /// The last write result, so a failing receiver logs once, not every second.
    private var writeError: IOReturn = kIOReturnSuccess
    /// The info lines last logged, so each is logged once and only when complete.
    private var loggedReceiver = ""
    private var loggedMics = ["", ""]

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var device: IOHIDDevice?
    private var ticks = 0
    private let reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)

    init() {
        let matching: [String: Any] = [
            kIOHIDVendorIDKey: larkVendorID,
            kIOHIDProductIDKey: larkProductID,
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            Unmanaged<Lark>.fromOpaque(context!).takeUnretainedValue().attach(device)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            Unmanaged<Lark>.fromOpaque(context!).takeUnretainedValue().detach(device)
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let opened = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if opened != kIOReturnSuccess {
            log(String(format: "lark: could not open the HID manager: 0x%x", opened))
        }

        let timer = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.request()
            self.noteLinkAttempt()
            self.ticks += 1
            // A lost reply would leave the menu without a version or serial, so ask again, but
            // only while something is missing.
            if self.ticks % larkInfoRetryEvery == 0, self.infoMissing { self.requestInfo() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Link and battery. The answer arrives in `handle`.
    func request() {
        ask(.link, device: 0)
    }

    /// No reply is not the same as "transmitters off". After a few missed reports, stop waiting.
    private func noteLinkAttempt() {
        guard device != nil, linkWatch.missed() else { return }
        log("lark link report missing, treating transmitters as off")
        onChange?()
    }

    private var infoMissing: Bool {
        receiverVersion.isEmpty || receiverSerial.isEmpty
            || mics.contains { $0.linked && ($0.version.isEmpty || $0.serial.isEmpty) }
    }

    /// Firmware and serial. They change rarely, and a mic serial is empty until that mic is linked.
    /// Asked on attach, when the menu opens, when a transmitter links or unlinks, and while missing.
    func requestInfo() {
        // With no receiver there is nothing to ask, and the retry timer would only wake up the app.
        guard device != nil else { return }
        let queries: [(LarkCommand, UInt8)] = [
            (.firmware, 0), (.firmware, 1), (.firmware, 2),
            (.serial, 0), (.serial, 1), (.serial, 2),
        ]
        for (n, query) in queries.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04 * Double(n + 1)) { [weak self] in
                self?.ask(query.0, device: query.1)
            }
        }
    }

    private func ask(_ command: LarkCommand, device dev: UInt8) {
        guard let device else { return }
        let bytes = larkRequest(command, device: dev)
        let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(larkReportID), bytes, bytes.count)
        defer { writeError = result }
        if result == kIOReturnSuccess {
            if writeError != kIOReturnSuccess { log("lark writes working again") }
        } else if result != writeError {
            log(String(format: "lark cmd %02x failed: 0x%x", command.rawValue, result))
        }
    }

    private func attach(_ device: IOHIDDevice) {
        guard self.device == nil else { return }
        self.device = device
        writeError = kIOReturnSuccess
        name = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? larkDisplayName
        IOHIDDeviceRegisterInputReportCallback(device, reportBuffer, 64, { context, _, _, _, reportID, bytes, length in
            Unmanaged<Lark>.fromOpaque(context!).takeUnretainedValue().handle(bytes, length, reportID)
        }, Unmanaged.passUnretained(self).toOpaque())
        present = true
        log("lark plugged in")
        onChange?()
        request()
        requestInfo()
    }

    private func detach(_ device: IOHIDDevice) {
        guard device == self.device else { return }
        self.device = nil
        mics = [LarkMic(), LarkMic()]
        receiverVersion = ""
        receiverSerial = ""
        loggedReceiver = ""
        loggedMics = ["", ""]
        linkWatch.reset()
        writeError = kIOReturnSuccess
        present = false
        log("lark unplugged")
        onChange?()
    }

    private func handle(_ bytes: UnsafeMutablePointer<UInt8>, _ length: CFIndex, _ reportID: UInt32) {
        let raw = Array(UnsafeBufferPointer(start: bytes, count: max(Int(length), 0)))
        guard let reply = parseLarkReply(raw, reportID: reportID) else { return }
        switch reply.command {
        case LarkCommand.link.rawValue:
            guard let links = larkLinks(reply.payload) else { return }
            var next = mics
            for i in 0..<2 {
                next[i].linked = links[i].linked
                next[i].battery = links[i].battery
            }
            let becameKnown = linkWatch.heard()
            guard next != mics || becameKnown else { return }
            let linkChanged = next.map(\.linked) != mics.map(\.linked)
            mics = next
            log(mics.enumerated().map { i, mic in
                mic.linked ? "mic \(i + 1) \(mic.battery)%" : "mic \(i + 1) off"
            }.joined(separator: ", "))
            if linkChanged { requestInfo() }
            onChange?()
        case LarkCommand.firmware.rawValue where reply.payload.count >= 4:
            let p = reply.payload
            store(reply.device, version: "V\(p[0]).\(p[1]).\(p[2]).\(p[3])")
        case LarkCommand.serial.rawValue:
            store(reply.device, serial: String(decoding: reply.payload.prefix { $0 != 0 }, as: UTF8.self))
        default:
            break
        }
    }

    private func store(_ dev: Int, version: String? = nil, serial: String? = nil) {
        if dev == 0 {
            var changed = false
            if let version, version != receiverVersion {
                receiverVersion = version
                changed = true
            }
            if let serial, serial != receiverSerial {
                receiverSerial = serial
                changed = true
            }
            guard changed else { return }
            if let line = infoLine("lark receiver", version: receiverVersion, serial: receiverSerial),
               line != loggedReceiver {
                loggedReceiver = line
                log(line)
            }
            onChange?()
            return
        }
        guard (1...2).contains(dev) else { return }
        var mic = mics[dev - 1]
        var changed = false
        if let version, version != mic.version {
            mic.version = version
            changed = true
        }
        if let serial, serial != mic.serial {
            mic.serial = serial
            changed = true
        }
        guard changed else { return }
        mics[dev - 1] = mic
        // A transmitter that is not linked can still answer with stale values.
        if mic.linked, let line = infoLine("lark mic \(dev)", version: mic.version, serial: mic.serial),
           line != loggedMics[dev - 1] {
            loggedMics[dev - 1] = line
            log(line)
        }
        onChange?()
    }
}

/// A log line for a firmware version and serial, or nil while either is missing. People paste the
/// log into public issues, so only the last four characters of the serial go in it.
func infoLine(_ subject: String, version: String, serial: String) -> String? {
    guard !version.isEmpty, !serial.isEmpty else { return nil }
    return "\(subject) \(version), serial ending \(serial.suffix(4))"
}
