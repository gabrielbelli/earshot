// Mutes every microphone, with Earshot's own backend or with Vorssaint's Mic Mute.

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreAudio

enum MuteBackend: String, CaseIterable {
    case earshot, vorssaint

    var title: String {
        switch self {
        case .earshot: "Earshot"
        case .vorssaint: "Vorssaint"
        }
    }
}

/// One input device as the mute proof sees it.
struct MicReading: Equatable {
    var name: String
    /// An iPhone used through Continuity, or a virtual device without controls, such as the one a
    /// meeting app installs. Nothing can mute them, so the proof leaves them out.
    var leftOut: Bool
    var controls: Bool
    var muted: Bool
}

enum MicProof {
    /// Muted: the main mute is on, every channel is muted, or every volume is zero.
    static func isMuted(mutes: [Int: Bool], volumes: [Int: Float32]) -> Bool {
        if mutes[0] == true { return true }
        if !mutes.isEmpty, mutes.values.allSatisfy({ $0 }) { return true }
        return !volumes.isEmpty && volumes.values.allSatisfy { $0 <= 0.0001 }
    }

    /// Devices the proof counts, and those of them still live.
    static func summary(_ mics: [MicReading]) -> (total: Int, live: [String]) {
        let counted = mics.filter { !$0.leftOut }
        return (counted.count, counted.filter { !$0.muted }.map(\.name))
    }
}

/// CoreAudio reads and writes for input mute and volume.
enum MicControls {
    static let continuityTransport: UInt32 = 0x6363_7764 // 'ccwd'
    static let elements = 0...8

    static func inputDevices() -> [AudioDevice] {
        Audio.allDevices().filter { Audio.hasStreams($0.id, kAudioObjectPropertyScopeInput) }
    }

    private static func address(_ selector: AudioObjectPropertySelector, _ element: Int) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeInput,
                                   mElement: AudioObjectPropertyElement(element))
    }

    static func mutes(_ id: AudioObjectID) -> [Int: Bool] {
        var out: [Int: Bool] = [:]
        for element in elements {
            var addr = address(kAudioDevicePropertyMute, element)
            guard AudioObjectHasProperty(id, &addr) else { continue }
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr { out[element] = value != 0 }
        }
        return out
    }

    static func volumes(_ id: AudioObjectID) -> [Int: Float32] {
        var out: [Int: Float32] = [:]
        for element in elements {
            var addr = address(kAudioDevicePropertyVolumeScalar, element)
            guard AudioObjectHasProperty(id, &addr) else { continue }
            var value: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr { out[element] = value }
        }
        return out
    }

    /// The control is there but takes no writes, so there is nothing to put back.
    static func fixed(_ id: AudioObjectID, mute: Bool, _ element: Int) -> Bool {
        var addr = address(mute ? kAudioDevicePropertyMute : kAudioDevicePropertyVolumeScalar, element)
        return AudioObjectHasProperty(id, &addr) && !settable(id, &addr)
    }

    private static func settable(_ id: AudioObjectID, _ addr: inout AudioObjectPropertyAddress) -> Bool {
        var ok: DarwinBoolean = false
        return AudioObjectHasProperty(id, &addr) && AudioObjectIsPropertySettable(id, &addr, &ok) == noErr && ok.boolValue
    }

    @discardableResult
    static func setMute(_ id: AudioObjectID, _ element: Int, _ on: Bool) -> Bool {
        var addr = address(kAudioDevicePropertyMute, element)
        guard settable(id, &addr) else { return false }
        var value: UInt32 = on ? 1 : 0
        return AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    @discardableResult
    static func setVolume(_ id: AudioObjectID, _ element: Int, _ volume: Float32) -> Bool {
        var addr = address(kAudioDevicePropertyVolumeScalar, element)
        guard settable(id, &addr) else { return false }
        var value = volume
        return AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }

    static func reading(_ device: AudioDevice) -> MicReading {
        let mutes = mutes(device.id)
        let volumes = volumes(device.id)
        let controls = !mutes.isEmpty || !volumes.isEmpty
        let transport = Audio.transportType(device.id)
        let virtual = transport == kAudioDeviceTransportTypeVirtual || transport == kAudioDeviceTransportTypeAggregate
        return MicReading(name: Audio.label(device),
                          leftOut: transport == continuityTransport || (virtual && !controls),
                          controls: controls,
                          muted: MicProof.isMuted(mutes: mutes, volumes: volumes))
    }

    static func readings() -> [MicReading] { inputDevices().map(reading) }
}

/// Vorssaint's Mic Mute: its state is in its preferences, and its shortcut toggles it.
enum Vorssaint {
    static let bundleID = "com.vorssaint.utils"

    static var installed: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil }
    static var running: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }

    static var muteActive: Bool {
        CFPreferencesAppSynchronize(bundleID as CFString)
        return CFPreferencesCopyAppValue("micMuteActive" as CFString, bundleID as CFString) as? Bool ?? false
    }

    /// Vorssaint's Mic Mute shortcut, as set there. Nil when it is turned off, or in a form
    /// Earshot does not know: pressing other keys than the ones set could do anything.
    static var shortcut: KeyShortcut? {
        CFPreferencesAppSynchronize(bundleID as CFString)
        func value(_ key: String) -> Any? { CFPreferencesCopyAppValue(key as CFString, bundleID as CFString) }
        guard value("micMuteShortcutEnabled") as? Bool ?? false else { return nil }
        // Vorssaint saves the shortcut only when it differs from its default.
        guard let stored = value("micMuteShortcut") else { return .vorssaintDefault }
        return (stored as? String).flatMap(KeyShortcut.init(stored:))
    }

    /// Presses the shortcut. Needs Accessibility; asks for it the first time.
    static func pressShortcut() -> Bool {
        guard running else {
            log("anomaly: Vorssaint is not running, so Earshot cannot use its mute")
            return false
        }
        guard let shortcut else {
            log("anomaly: the Mic Mute shortcut is off in Vorssaint, so Earshot cannot use its mute")
            return false
        }
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        guard AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary) else {
            log("anomaly: Vorssaint mute needs Accessibility for Earshot")
            return false
        }
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: shortcut.keyCode, keyDown: down)
            event?.flags = shortcut.flags
            event?.post(tap: .cghidEventTap)
        }
        return true
    }
}

/// A keyboard shortcut in the form Vorssaint saves: "control+option+command:46", where the number
/// is the virtual key code.
struct KeyShortcut: Equatable {
    var keyCode: CGKeyCode
    /// Any of control, option, shift and command, in that order.
    var modifiers: [String]

    static let vorssaintDefault = KeyShortcut(keyCode: CGKeyCode(kVK_ANSI_M), modifiers: ["control", "option", "command"])
    private static let known: [(name: String, sign: String, flag: CGEventFlags)] = [
        ("control", "⌃", .maskControl), ("option", "⌥", .maskAlternate),
        ("shift", "⇧", .maskShift), ("command", "⌘", .maskCommand),
    ]

    init(keyCode: CGKeyCode, modifiers: [String]) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init?(stored: String) {
        let parts = stored.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let code = CGKeyCode(parts[1]), code < 128 else { return nil }
        let names = parts[0].split(separator: "+").map(String.init)
        guard names.allSatisfy({ name in Self.known.contains { $0.name == name } }) else { return nil }
        keyCode = code
        modifiers = Self.known.map(\.name).filter(names.contains)
    }

    var flags: CGEventFlags {
        Self.known.filter { modifiers.contains($0.name) }.reduce(into: []) { $0.insert($1.flag) }
    }

    /// "⌃⌥⌘M", with the key as the current keyboard layout names it.
    var title: String {
        Self.known.filter { modifiers.contains($0.name) }.map(\.sign).joined() + keyName
    }

    private var keyName: String {
        let unnamed = "key \(keyCode)"
        guard let layout = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(layout, kTISPropertyUnicodeKeyLayoutData) else { return unnamed }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var characters = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { bytes in
            UCKeyTranslate(bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress!, keyCode, UInt16(kUCKeyActionDisplay), 0,
                           UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead,
                           characters.count, &length, &characters)
        }
        let name = String(utf16CodeUnits: characters, count: length).uppercased()
        let printable = name.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }
        return status == noErr && !name.isEmpty && printable ? name : unnamed
    }
}

/// Earshot's mute. While on, every input device with a control is muted, devices that connect are
/// muted too, and anything unmuted behind Earshot's back is muted again and logged. The values a
/// device had are saved, and put back when the mute ends or when the device next connects.
final class MicMute {
    var onChange: (() -> Void)?
    private var timer: Timer?
    private var lastEngaged: Bool?

    static var backend: MuteBackend {
        get { MuteBackend(rawValue: Settings.store.string(forKey: "mute.backend") ?? "") ?? .earshot }
        set { Settings.store.set(newValue.rawValue, forKey: "mute.backend") }
    }

    /// Earshot's own mute flag, also read by `Earshot --watch`.
    static var ownEngaged: Bool {
        get { Settings.store.bool(forKey: "mute.engaged") }
        set { Settings.store.set(newValue, forKey: "mute.engaged") }
    }

    /// The mute is on. That is what was asked for, not proof: see `live`. Vorssaint's saved state
    /// means nothing while it is not running.
    static var engaged: Bool { backend == .vorssaint ? Vorssaint.running && Vorssaint.muteActive : ownEngaged }

    /// The microphones still live while the mute is on, by name.
    static var live: [String] {
        guard engaged else { return [] }
        let current = Audio.defaultDevice(.input)
        let phone = MicControls.inputDevices().first {
            $0.id == current && Audio.transportType($0.id) == MicControls.continuityTransport
        }
        return MicProof.summary(MicControls.readings()).live + (phone.map { [Audio.label($0)] } ?? [])
    }

    /// What Vorssaint was last asked for. Its saved state takes a moment to follow, and a second
    /// press in that time would undo the first.
    private var asked: (on: Bool, at: Date)?
    private var isOn: Bool {
        if let asked, Date().timeIntervalSince(asked.at) < 1 { return asked.on }
        return Self.engaged
    }
    /// Devices that could not be muted, each logged once.
    private var failed: Set<String> = []

    init() {
        var addr = Audio.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(Audio.system, &addr, .main) { [weak self] _, _ in self?.devicesChanged() }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.audit() }
        // Common modes: an open menu or dialog must not stop the check.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        devicesChanged()
    }

    func toggle() { set(!isOn) }

    func set(_ on: Bool) {
        switch Self.backend {
        case .vorssaint:
            if isOn != on, Vorssaint.pressShortcut() {
                asked = (on, Date())
                log("mute \(on ? "on" : "off") via Vorssaint")
            }
        case .earshot:
            Self.ownEngaged = on
            failed = []
            if on { muteAll() } else { restoreAll() }
            log("mute \(on ? "on" : "off")")
        }
        notify()
    }

    /// Refused while the mute is on: the change would make the microphones live, or leave the other
    /// app's mute on with no way back.
    func setBackend(_ backend: MuteBackend) {
        guard backend != Self.backend, !isOn else { return }
        Self.backend = backend
        notify()
    }

    private func notify() {
        let now = Self.engaged
        lastEngaged = now
        onChange?()
    }

    private func devicesChanged() {
        if Self.backend == .earshot, Self.ownEngaged { muteAll() } else { restoreAll() }
    }

    private func audit() {
        if Self.engaged != lastEngaged { notify() }
        guard Self.backend == .earshot, Self.ownEngaged else {
            // A control that was missing or refused the write when the mute ended.
            return restoreAll()
        }
        for device in MicControls.inputDevices() {
            let reading = MicControls.reading(device)
            guard reading.controls, !reading.leftOut, !reading.muted else { continue }
            if !failed.contains(device.uid) { log("anomaly: \(reading.name) was unmuted while mute is on, muting it again") }
            mute(device)
        }
    }

    // MARK: Saved values

    private static let savedKey = "mute.saved"

    private var saved: [String: [String: [String: Double]]] {
        get { Settings.store.object(forKey: Self.savedKey) as? [String: [String: [String: Double]]] ?? [:] }
        set { Settings.store.set(newValue, forKey: Self.savedKey) }
    }

    private func muteAll() {
        for device in MicControls.inputDevices() { mute(device) }
    }

    private func mute(_ device: AudioDevice) {
        guard Audio.transportType(device.id) != MicControls.continuityTransport else { return }
        let mutes = MicControls.mutes(device.id)
        let volumes = MicControls.volumes(device.id)
        let now = ["mute": Dictionary(uniqueKeysWithValues: mutes.map { (String($0.key), $0.value ? 1.0 : 0.0) }),
                   "volume": Dictionary(uniqueKeysWithValues: volumes.map { (String($0.key), Double($0.value)) })]
        let merged = Self.merge(saved: saved[device.uid] ?? [:], now: now)
        if merged != saved[device.uid] { saved[device.uid] = merged }
        var muted = false
        for element in mutes.keys.sorted() where MicControls.setMute(device.id, element, true) { muted = true }
        // No mute control that takes a write: silence it with the volume instead.
        if !muted || !MicProof.isMuted(mutes: MicControls.mutes(device.id), volumes: [:]) {
            for element in volumes.keys.sorted() { MicControls.setVolume(device.id, element, 0) }
        }
        if MicControls.reading(device).muted {
            failed.remove(device.uid)
        } else if failed.insert(device.uid).inserted {
            log("anomaly: could not mute \(Audio.label(device))")
        }
    }

    /// Adds the controls not saved yet. A device can list its controls a moment after it connects.
    /// Values already saved win: the device now has the muted ones.
    static func merge(saved: [String: [String: Double]], now: [String: [String: Double]]) -> [String: [String: Double]] {
        now.merging(saved) { new, old in new.merging(old) { _, kept in kept } }
    }

    private func restoreAll() {
        guard !saved.isEmpty else { return }
        var left = saved
        for device in MicControls.inputDevices() {
            guard var values = left[device.uid] else { continue }
            // A value stays saved until it is written, and is tried again by `audit`.
            values["volume"] = (values["volume"] ?? [:]).filter { key, volume in
                guard let element = Int(key) else { return false }
                return !MicControls.setVolume(device.id, element, Float32(volume)) && !MicControls.fixed(device.id, mute: false, element)
            }
            values["mute"] = (values["mute"] ?? [:]).filter { key, on in
                guard let element = Int(key) else { return false }
                return !MicControls.setMute(device.id, element, on != 0) && !MicControls.fixed(device.id, mute: true, element)
            }
            left[device.uid] = values.values.allSatisfy(\.isEmpty) ? nil : values
        }
        // Devices not connected now keep their values until they next connect.
        if left != saved { saved = left }
    }
}

/// Bluetooth battery levels from `system_profiler`, which takes about a second, so it is read at
/// most once a minute and in the background.
enum BluetoothBattery {
    private static var levels: [String: Int] = [:]
    private static var readAt = Date.distantPast
    private static var reading = false

    static func level(of name: String) -> Int? {
        refreshIfOld()
        return levels[name]
    }

    private static func refreshIfOld() {
        guard !reading, Date().timeIntervalSince(readAt) > 60 else { return }
        reading = true
        DispatchQueue.global(qos: .utility).async {
            let found = read()
            DispatchQueue.main.async {
                levels = found
                readAt = Date()
                reading = false
            }
        }
    }

    /// Parses "Name:" lines followed by "Left/Right/Case/Battery Level: NN%" lines.
    static func parse(_ text: String) -> [String: Int] {
        var out: [String: Int] = [:]
        var device: String?
        var found: [Int] = []
        func close() { if let device, let low = found.min() { out[device] = low } }
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasSuffix(":"), !line.contains("Battery") {
                close()
                device = String(line.dropLast())
                found = []
            } else if line.contains("Battery Level:"), !line.hasPrefix("Case"),
                      let value = Int(line.split(separator: ":").last?.trimmingCharacters(in: .whitespaces)
                        .replacingOccurrences(of: "%", with: "") ?? "") {
                found.append(value)
            }
        }
        close()
        return out
    }

    private static func read() -> [String: Int] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        task.arguments = ["SPBluetoothDataType"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return parse(String(data: data, encoding: .utf8) ?? "")
    }
}

// MARK: - State for the Stream Deck plugin

/// `Earshot --watch` prints one JSON line whenever the defaults or the mute change, for the
/// Stream Deck plugin. It reads only; it never changes a device.
enum StateWatch {
    static func snapshot() -> [String: Any] {
        let all = Audio.allDevices()
        let readings = MicControls.readings()
        let proof = MicProof.summary(readings)
        let backend = MicMute.backend
        let shortcut = backend == .vorssaint
            ? Vorssaint.shortcut.map { ["keyCode": Int($0.keyCode), "modifiers": $0.modifiers] as [String: Any] } : nil
        func list(_ role: Role) -> [[String: Any]] {
            let current = Audio.defaultDevice(role)
            return all.filter { Audio.hasStreams($0.id, role.scope) }.map { device in
                var entry: [String: Any] = ["uid": device.uid, "name": Audio.label(device),
                                            "current": device.id == current, "kind": kind(device.id)]
                if let level = battery(device) { entry["battery"] = level }
                entry["art"] = DeviceArt.resolved(device, input: role == .input)
                return entry
            }
        }
        return [
            "output": Audio.currentName(.output, in: all),
            "input": Audio.currentName(.input, in: all),
            "alertsUid": all.first { $0.id == Audio.defaultDevice(.alerts) }?.uid ?? "",
            "outputs": list(.output),
            "inputs": list(.input),
            "mute": [
                "backend": backend.rawValue,
                "engaged": MicMute.engaged,
                "total": proof.total,
                "live": proof.live,
                "vorssaintRunning": Vorssaint.running,
                // Nil when the shortcut is off in Vorssaint, so the plugin can show an alert.
                "vorssaintShortcut": shortcut as Any? ?? NSNull(),
            ] as [String: Any],
        ]
    }

    /// Battery of a device, when Earshot or macOS knows it: the headset and the lowest linked Lark
    /// transmitter from the running app, Bluetooth devices from macOS (the lower earbud).
    static func battery(_ device: AudioDevice) -> Int? {
        let levels = Settings.store.object(forKey: "battery.levels") as? [String: Int] ?? [:]
        if Audio.isHeadset(device) { return levels["headset"] }
        if Audio.isLark(device) { return levels["lark"] }
        if kind(device.id) == "bluetooth" { return BluetoothBattery.level(of: device.name) }
        return nil
    }

    /// For the key art: bluetooth, usb, builtin, continuity, virtual or other.
    static func kind(_ id: AudioObjectID) -> String {
        switch Audio.transportType(id) {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "bluetooth"
        case kAudioDeviceTransportTypeUSB: "usb"
        case kAudioDeviceTransportTypeBuiltIn: "builtin"
        case MicControls.continuityTransport: "continuity"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: "virtual"
        default: "other"
        }
    }

    static func line() -> String {
        let data = (try? JSONSerialization.data(withJSONObject: snapshot(), options: [.sortedKeys])) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private static func modified() -> Date? {
        guard let path = Bundle.main.executablePath else { return nil }
        return try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
    }

    /// Never returns. Exits when stdout closes, so it ends with the plugin.
    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        var last = ""
        func emit() {
            let now = line()
            guard now != last else { return }
            last = now
            if fputs(now + "\n", stdout) < 0 || fflush(stdout) != 0 { exit(0) }
        }
        let refresh: AudioObjectPropertyListenerBlock = { _, _ in emit() }
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice, kAudioHardwarePropertyDefaultInputDevice,
                         kAudioHardwarePropertyDevices] {
            var addr = Audio.address(selector)
            AudioObjectAddPropertyListenerBlock(Audio.system, &addr, .main, refresh)
        }
        // Mute and volume changes have no single listener, so the mute is polled often and the rest
        // (batteries, pictures) every few seconds.
        let parent = getppid()
        let started = modified()
        var ticks = 0
        var lastMute: [String] = []
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            // The plugin went away without closing the pipe.
            if getppid() != parent { exit(0) }
            ticks += 1
            let mute = ["\(MicMute.engaged)", MicMute.backend.rawValue] + MicProof.summary(MicControls.readings()).live
            if mute != lastMute || ticks % 6 == 0 { emit() }
            lastMute = mute
            // Earshot was updated: the plugin starts the new one.
            if ticks % 6 == 0, modified() != started { exit(0) }
        }
        emit()
        RunLoop.main.run()
        exit(0)
    }
}
