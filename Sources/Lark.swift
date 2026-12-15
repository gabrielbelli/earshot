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
private let larkReportID = 0x55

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
    private(set) var name = "Lark M2"
    /// What to call it in the menu. The USB product string does not say Lark.
    var menuTitle: String {
        name.caseInsensitiveCompare("Wireless microphone") == .orderedSame ? "Lark M2" : name
    }
    private(set) var mics = [LarkMic(), LarkMic()]
    private(set) var receiverVersion = ""
    private(set) var receiverSerial = ""
    /// A transmitter is on and linked. The dongle alone does not count: with no mic it sends silence.
    var micLinked: Bool { mics.contains(where: \.linked) }
    /// True once a link report has arrived. Until then `micLinked` is not evidence that the mic is off.
    private(set) var linkKnown = false
    private var linkAsks = 0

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
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))

        let timer = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.request()
            self.noteLinkAttempt()
            self.ticks += 1
            if self.ticks % settingsEvery == 0 { self.requestInfo() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Link and battery. The answer arrives in `handle`.
    func request() {
        ask(0x10, device: 0)
    }

    /// No reply is not the same as "transmitters off". After a few missed reports, stop waiting.
    private func noteLinkAttempt() {
        guard device != nil, !linkKnown else { return }
        linkAsks += 1
        guard linkAsks >= 4 else { return }
        linkKnown = true
        log("lark link report missing, treating transmitters as off")
        onChange?()
    }

    /// Firmware and serial. They change rarely, and a mic serial is empty until that mic is linked.
    func requestInfo() {
        let queries: [(UInt8, UInt8)] = [
            (0x03, 0), (0x03, 1), (0x03, 2),
            (0x15, 0), (0x15, 1), (0x15, 2),
        ]
        for (n, query) in queries.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04 * Double(n + 1)) { [weak self] in
                self?.ask(query.0, device: query.1)
            }
        }
    }

    private func ask(_ cmd: UInt8, device dev: UInt8) {
        guard let device else { return }
        var bytes = [UInt8](repeating: 0, count: 64)
        let ctl: UInt8 = 0x40 | (dev & 0x0f)
        bytes[0] = UInt8(larkReportID)
        bytes[1] = 0xAA
        bytes[2] = 0xDD
        bytes[3] = cmd
        bytes[4] = ctl
        var xor: UInt8 = 0
        for byte in bytes[1...6] { xor ^= byte }
        bytes[7] = xor
        let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, larkReportID, bytes, bytes.count)
        if result != kIOReturnSuccess {
            log(String(format: "lark cmd %02x failed: 0x%x", cmd, result))
        }
    }

    private func attach(_ device: IOHIDDevice) {
        guard self.device == nil else { return }
        self.device = device
        name = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "Lark M2"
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
        linkKnown = false
        linkAsks = 0
        present = false
        log("lark unplugged")
        onChange?()
    }

    private func handle(_ bytes: UnsafeMutablePointer<UInt8>, _ length: CFIndex, _ reportID: UInt32) {
        let n = Int(length)
        guard n >= 7 else { return }
        var raw = Array(UnsafeBufferPointer(start: bytes, count: n))
        // macOS usually leaves the report ID in the buffer. If it only passes it beside the buffer, put it back.
        if reportID == UInt32(larkReportID) && raw.first != UInt8(larkReportID) {
            raw.insert(UInt8(larkReportID), at: 0)
        }
        let start = raw.first == UInt8(larkReportID) ? 1 : 0
        guard start + 6 <= raw.count else { return }
        guard raw[start] == 0xBB, raw[start + 1] == 0xDD else { return }
        let cmd = raw[start + 2]
        let ctl = raw[start + 3]
        guard ctl & 0x80 != 0 else { return }
        let len = (Int(raw[start + 4]) << 8) | Int(raw[start + 5])
        let payloadAt = start + 6
        guard len <= 48, payloadAt + len <= raw.count else { return }
        let payload = Array(raw[payloadAt..<(payloadAt + len)])
        let dev = Int(ctl & 0x0f)

        switch cmd {
        case 0x10 where payload.count >= 4:
            var next = mics
            for i in 0..<2 {
                let linked = payload[i] == 0x01
                next[i].linked = linked
                next[i].battery = linked ? min(Int(payload[i + 2]), 100) : 0
            }
            let becameKnown = !linkKnown
            linkKnown = true
            linkAsks = 0
            guard next != mics || becameKnown else { return }
            mics = next
            log(mics.enumerated().map { i, mic in
                mic.linked ? "mic \(i + 1) \(mic.battery)%" : "mic \(i + 1) off"
            }.joined(separator: ", "))
            onChange?()
        case 0x03 where payload.count >= 4:
            let version = "V\(payload[0]).\(payload[1]).\(payload[2]).\(payload[3])"
            store(dev, version: version)
        case 0x15:
            let serial = String(decoding: payload.prefix { $0 != 0 }, as: UTF8.self)
            store(dev, serial: serial)
        default:
            break
        }
    }

    private func store(_ dev: Int, version: String? = nil, serial: String? = nil) {
        if dev == 0 {
            if let version, version != receiverVersion {
                receiverVersion = version
                log("lark receiver \(version) \(receiverSerial)")
                onChange?()
            }
            if let serial, serial != receiverSerial {
                receiverSerial = serial
                log("lark receiver \(receiverVersion) \(serial)")
                onChange?()
            }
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
        log("lark mic \(dev) \(mic.version) \(mic.serial)")
        onChange?()
    }
}
