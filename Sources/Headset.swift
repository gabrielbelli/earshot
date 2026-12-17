// The headset, as seen through its USB dongle's vendor HID interface (usage page 0xFFC0).
//
// The dongle answers a b0 request with a status report: byte 1 headset power (03 on, 02 off),
// byte 2 battery percent (0-4 on the original 7P firmware), byte 3 charging (1 charging, 2 plugged
// in but not charging, 3 on battery), byte 9 mic muted. It never sends one unasked, so Earshot asks
// every second. Settings reports (20, a0, a6) are described in Controls.swift and docs/protocol.md.

import Foundation
import IOKit.hid

let vendorID = 0x1038
/// Arctis Nova 7P product IDs. 0x220a is the original firmware, which reports battery in five steps.
let productIDs = [0x2298, 0x22a7, 0x220a]
let discreteBatteryIDs: Set<Int> = [0x220a]
/// The dongle answers a request with the current state at once but does not report changes by
/// itself, so ask often. A request is one 64-byte USB report.
let pollInterval: TimeInterval = 1
/// Settings change rarely (from the phone app or this menu), so they are read every few polls.
let settingsEvery = 5
/// Unanswered polls before a plugged-in device that never reported is treated as off.
let missedReportsBeforeOff = 4
let lowBattery = 15

/// Whether a plugged-in device has reported yet. Until it reports, or `missedReportsBeforeOff`
/// polls go unanswered, its state is unknown and routing waits rather than treating it as off.
struct ReportWatch {
    private(set) var known = false
    private var misses = 0

    /// Counts one unanswered poll. True only on the miss that stops the wait.
    mutating func missed() -> Bool {
        guard !known else { return false }
        misses += 1
        guard misses >= missedReportsBeforeOff else { return false }
        known = true
        return true
    }

    /// A report arrived. True when the state was not known before.
    @discardableResult
    mutating func heard() -> Bool {
        let wasKnown = known
        known = true
        misses = 0
        return !wasKnown
    }

    mutating func reset() {
        known = false
        misses = 0
    }
}

enum HeadsetState: Equatable {
    case noDongle
    case off
    case onBattery(Int)
    case charging(Int)
    /// On the cable but not charging, i.e. full.
    case pluggedIn(Int)
}

/// Decodes a b0 status report. Nil for a short report or another opcode.
func parseHeadsetStatus(_ report: [UInt8], productID: Int) -> (state: HeadsetState, micMuted: Bool)? {
    guard report.count >= 4, report[0] == 0xb0 else { return nil }
    let raw = Int(report[2])
    let level = discreteBatteryIDs.contains(productID) ? min(raw, 4) * 25 : min(raw, 100)
    // Anything but 03 is off, including 02 while on the charger.
    let on = report[1] == 0x03
    let state: HeadsetState
    if !on {
        state = .off
    } else {
        switch report[3] {
        case 0x01: state = .charging(level)
        case 0x02: state = .pluggedIn(level)
        default: state = .onBattery(level)
        }
    }
    return (state, report.count > 9 && on && report[9] == 0x01)
}

/// The latest reply to each read query, as received (byte 0 is the query's own opcode).
struct Readings {
    var status: [UInt8] = []     // b0
    var settings: [UInt8] = []   // 20: mic volume, sidetone, limiter
    var power: [UInt8] = []      // a0: idle power-off minutes, mute light
    var equaliserName: String?   // a6: name of the stored EQ preset
    /// The last b2 sent, which cannot be read back. Kept in Earshot's settings.
    var bluetoothAtPowerOn: Int?

    /// Whether Bluetooth is on now.
    var bluetoothOn: Bool? { status.count > 7 ? status[7] == 0x00 : nil }
}

private let bluetoothKey = "headset.bluetoothAtPowerOn"

final class Headset {
    var onChange: (() -> Void)?
    private(set) var state = HeadsetState.noDongle
    /// The dongle is plugged in. Status can still be unknown: `state` stays `.noDongle` until the first report.
    private(set) var present = false
    /// True once a status report has arrived, or enough polls went unanswered. Until then the
    /// headset is not known to be off.
    var statusKnown: Bool { statusWatch.known }
    /// What routing may rely on: no dongle, or one that has reported.
    var routingKnown: Bool { !present || statusKnown }
    private var statusWatch = ReportWatch()
    /// The last write result, so a failing dongle logs once, not every second.
    private var writeError: IOReturn = kIOReturnSuccess
    /// The dongle's product string, e.g. "Arctis Nova 7P Gen 2".
    private(set) var name = "Headset"
    private(set) var micMuted = false
    private(set) var readings = Readings()
    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var device: IOHIDDevice?
    private var productID = 0
    private var ticks = 0
    private var loggedSettings = ""
    private let reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)

    init() {
        let matching = productIDs.map {
            [kIOHIDVendorIDKey: vendorID, kIOHIDProductIDKey: $0, kIOHIDPrimaryUsagePageKey: 0xFFC0]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            Unmanaged<Headset>.fromOpaque(context!).takeUnretainedValue().attach(device)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            Unmanaged<Headset>.fromOpaque(context!).takeUnretainedValue().detach(device)
        }, context)
        // Common modes, so updates still arrive while the menu is open.
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let opened = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if opened != kIOReturnSuccess {
            log(String(format: "headset: could not open the HID manager: 0x%x", opened))
        }

        let timer = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.request()
            self.noteStatusAttempt()
            self.ticks += 1
            if self.ticks % settingsEvery == 0 {
                // Also covers a model that never answers a6.
                self.logSettings()
                self.requestSettings()
            }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Asks for the status report; the answer arrives in `handle`.
    func request() {
        send([0xb0])
    }

    /// No reply is not the same as "headset off". After a few missed reports, stop waiting.
    private func noteStatusAttempt() {
        guard device != nil, statusWatch.missed() else { return }
        log("headset status report missing, treating it as off")
        if state == .noDongle { update(.off) } else { onChange?() }
    }

    /// Asks for the three settings reports.
    func requestSettings() {
        send([0x20])
        send([0xa0])
        send([0xa6, 0x00])
    }

    /// Sends commands as 64-byte output reports (report ID 0), 50 ms apart (GG spaces them 30 ms),
    /// then reads the settings back so the menu shows what the headset now has. The headset ignores
    /// every command for 1.5 s after a save (09), so the read waits for that.
    func send(commands: [[UInt8]]) {
        if device != nil, let pick = commands.first(where: { $0.first == 0xb2 && $0.count > 1 }) {
            readings.bluetoothAtPowerOn = Int(pick[1])
            Settings.store.set(Int(pick[1]), forKey: bluetoothKey)
        }
        for (n, command) in commands.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 * Double(n)) { [weak self] in self?.send(command, log: true) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 * Double(commands.count) + 1.7) { [weak self] in
            self?.requestSettings()
        }
    }

    private func send(_ command: [UInt8], log logIt: Bool = false) {
        guard let device else { return }
        var bytes = [UInt8](repeating: 0, count: 64)
        bytes.replaceSubrange(0..<min(command.count, 64), with: command.prefix(64))
        let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, bytes, bytes.count)
        defer { writeError = result }
        let hex = command.prefix(12).map { String(format: "%02x", $0) }.joined(separator: " ")
        if result == kIOReturnSuccess {
            if writeError != kIOReturnSuccess { log("headset writes working again") }
            if logIt { log("sent " + hex) }
        } else if logIt || result != writeError {
            log("sent " + hex + String(format: " failed: 0x%x", result))
        }
    }

    private func attach(_ device: IOHIDDevice) {
        self.device = device
        present = true
        statusWatch.reset()
        writeError = kIOReturnSuccess
        readings.bluetoothAtPowerOn = Settings.store.object(forKey: bluetoothKey) as? Int
        productID = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? 0
        name = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "Headset"
        IOHIDDeviceRegisterInputReportCallback(device, reportBuffer, 64, { context, _, _, _, _, bytes, length in
            Unmanaged<Headset>.fromOpaque(context!).takeUnretainedValue().handle(bytes, length)
        }, Unmanaged.passUnretained(self).toOpaque())
        request()
        requestSettings()
        onChange?()
    }

    private func detach(_ device: IOHIDDevice) {
        guard device == self.device else { return }
        self.device = nil
        present = false
        statusWatch.reset()
        writeError = kIOReturnSuccess
        readings = Readings()
        loggedSettings = ""
        // State can already be .noDongle when unplugged before the first report, and then
        // update() does not notify. The Switcher still has to hear that the dongle is gone.
        if state == .noDongle { onChange?() } else { update(.noDongle) }
    }

    private func handle(_ bytes: UnsafeMutablePointer<UInt8>, _ length: CFIndex) {
        guard length >= 4 else { return }
        let report = Array(UnsafeBufferPointer(start: bytes, count: length))
        switch report[0] {
        case 0x20: readings.settings = report
        case 0xa0: readings.power = report
        case 0xa6:
            readings.equaliserName = String(decoding: report.dropFirst(3).prefix { $0 != 0 }, as: UTF8.self)
            logSettings()
        case 0xb0:
            statusWatch.heard()
            readings.status = report
            guard let status = parseHeadsetStatus(report, productID: productID) else { return }
            update(status.state)
            if status.micMuted != micMuted {
                micMuted = status.micMuted
                log(micMuted ? "mic muted" : "mic unmuted")
                onChange?()
            }
        default: break
        }
    }

    /// One log line with every setting, whenever one changes (phone app or this menu). Waits for
    /// the settings and power replies, so a half-read state is not logged.
    private func logSettings() {
        guard !readings.settings.isEmpty, !readings.power.isEmpty else { return }
        let line = controls.map { control in
            let value = control.read(readings)
            let label = value.flatMap { v in control.options.first { $0.value == v }?.label }
            return "\(control.title)=\(label ?? value.map(String.init) ?? "?")"
        }.joined(separator: ", ") + ", EQ name=\(readings.equaliserName ?? "?")"
        guard line != loggedSettings else { return }
        loggedSettings = line
        log("settings: " + line)
    }

    /// Only a real change reaches the UI: redrawing the menu bar every poll cost 3% CPU.
    private func update(_ new: HeadsetState) {
        guard new != state else { return }
        log("headset \(new)")
        state = new
        onChange?()
    }

    var isOn: Bool {
        switch state {
        case .onBattery, .charging, .pluggedIn: true
        case .noDongle, .off: false
        }
    }
}

