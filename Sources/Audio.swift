// Default-device switching.
//
// Each role has its own list, top to bottom, and takes the first device that is ready and has a
// stream for that role. A Lark is ready when a transmitter is linked. A headset is ready when it
// is on. Any other device is ready when it is connected. Until the first report, a Lark or a
// headset is not treated as off: that role waits, so a slow report cannot hand it to the next
// device. Sound effects follow sound output until given their own list.
// When nothing in the list is ready, a role goes to the last device that was in use, a chosen
// device, or stays where it is.

import CoreAudio
import Foundation
import os

enum Role: String, CaseIterable {
    case output, alerts, input

    var title: String {
        switch self {
        case .output: "Sound output"
        case .alerts: "Sound effects (alerts)"
        case .input: "Microphone"
        }
    }

    var selector: AudioObjectPropertySelector {
        switch self {
        case .output: kAudioHardwarePropertyDefaultOutputDevice
        case .alerts: kAudioHardwarePropertyDefaultSystemOutputDevice
        case .input: kAudioHardwarePropertyDefaultInputDevice
        }
    }

    var scope: AudioObjectPropertyScope {
        self == .input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput
    }
}

/// Where a role goes when no preferred device is ready.
enum Fallback: Equatable {
    case none
    case previous
    case device(uid: String, name: String)

    var stored: String {
        switch self {
        case .none: "none"
        case .previous: "previous"
        case .device(let uid, let name): "device\t\(uid)\t\(name)"
        }
    }

    init(stored: String?) {
        let parts = stored?.components(separatedBy: "\t") ?? []
        switch parts.first {
        case "none": self = .none
        case "device" where parts.count == 3: self = .device(uid: parts[1], name: parts[2])
        default: self = .previous
        }
    }
}

struct AudioDevice {
    let id: AudioObjectID
    let uid: String
    let name: String
    /// Stable across USB ports. Nil for some virtual devices, which then use `uid`.
    let modelUID: String?
}

/// One entry in the preferred-device list. `key` is the model UID when the device has one.
struct Preferred: Equatable {
    var key: String
    var name: String

    var stored: String { "\(key)\t\(name)" }

    init(key: String, name: String) {
        self.key = key
        self.name = name
    }

    init?(stored: String) {
        let parts = stored.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, !parts[0].isEmpty else { return nil }
        key = parts[0]
        name = parts.dropFirst().joined(separator: "\t")
    }

    static let larkKind = "kind:lark"
    static let headsetKind = "kind:headset"

    var isLark: Bool {
        key == Self.larkKind || Audio.matchesModel(key, vendor: larkVendorID, products: [larkProductID])
    }
    var isHeadset: Bool {
        key == Self.headsetKind || Audio.matchesModel(key, vendor: vendorID, products: productIDs)
    }
}

// MARK: - CoreAudio helpers

enum Audio {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static func hasStreams(_ device: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Bool {
        var addr = address(kAudioDevicePropertyStreams, scope)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr && size > 0
    }

    static func allDevices() -> [AudioDevice] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName) else { return nil }
            return AudioDevice(id: id, uid: uid, name: name, modelUID: string(id, kAudioDevicePropertyModelUID))
        }
    }

    static func devices(for role: Role) -> [AudioDevice] {
        allDevices().filter { hasStreams($0.id, role.scope) }
    }

    static func device(uid: String) -> AudioDevice? {
        allDevices().first { $0.uid == uid }
    }

    static func name(of id: AudioObjectID) -> String {
        string(id, kAudioObjectPropertyName) ?? "device \(id)"
    }

    /// Model UID when the device has one, so a dongle moved to another port still matches.
    static func devices(matching key: String) -> [AudioDevice] {
        if key == Preferred.larkKind { return allDevices().filter(isLark) }
        if key == Preferred.headsetKind { return allDevices().filter(isHeadset) }
        return allDevices().filter { device in
            if let model = device.modelUID, model.caseInsensitiveCompare(key) == .orderedSame { return true }
            return device.uid.caseInsensitiveCompare(key) == .orderedSame
        }
    }

    /// Connected devices for this role that are not already in its list, one entry per model.
    static func addableDevices(for role: Role) -> [Preferred] {
        let chosen = Settings.preferred(role)
        var seen = Set<String>()
        var found: [Preferred] = []
        for device in devices(for: role) {
            let key = device.modelUID ?? device.uid
            guard !chosen.contains(where: { covers(device, $0) }), seen.insert(key.lowercased()).inserted else { continue }
            found.append(Preferred(key: key, name: label(device)))
        }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func covers(_ device: AudioDevice, _ pref: Preferred) -> Bool {
        if let model = device.modelUID, pref.key.caseInsensitiveCompare(model) == .orderedSame { return true }
        if pref.key.caseInsensitiveCompare(device.uid) == .orderedSame { return true }
        if pref.isLark && isLark(device) { return true }
        if pref.isHeadset && isHeadset(device) { return true }
        return false
    }

    static func isLark(_ device: AudioDevice) -> Bool {
        device.modelUID.map { matchesModel($0, vendor: larkVendorID, products: [larkProductID]) } ?? false
    }

    static func isHeadset(_ device: AudioDevice) -> Bool {
        device.modelUID.map { matchesModel($0, vendor: vendorID, products: productIDs) } ?? false
    }

    /// Menu name. The Lark's USB product string is "Wireless microphone".
    static func label(_ device: AudioDevice) -> String {
        if isLark(device), device.name.caseInsensitiveCompare("Wireless microphone") == .orderedSame {
            return "Lark M2"
        }
        return device.name
    }

    static func label(_ pref: Preferred) -> String {
        if pref.isLark, pref.name.caseInsensitiveCompare("Wireless microphone") == .orderedSame {
            return "Lark M2"
        }
        return pref.name
    }

    /// Name of the device macOS is using for this role.
    static func currentName(_ role: Role) -> String {
        let id = defaultDevice(role)
        if let device = allDevices().first(where: { $0.id == id }) {
            return label(device)
        }
        return name(of: id)
    }

    /// True when `key` ends in ":<vendor>:<product>", the model UID of a USB audio device.
    static func matchesModel(_ key: String, vendor: Int, products: [Int]) -> Bool {
        let lower = key.lowercased()
        return products.contains { lower.hasSuffix(String(format: ":%04x:%04x", vendor, $0)) }
    }

    static func defaultDevice(_ role: Role) -> AudioObjectID {
        var addr = address(role.selector)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &id)
        return id
    }

    static func setDefault(_ role: Role, _ id: AudioObjectID) {
        var addr = address(role.selector)
        var value = id
        let err = AudioObjectSetPropertyData(system, &addr, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &value)
        let now = defaultDevice(role)
        if err == noErr && now == id {
            log("\(role.title) -> \(name(of: id))")
        } else if err == noErr {
            log("\(role.title) did not stay on \(name(of: id)), still \(name(of: now))")
        } else {
            log("could not set \(role.title) to \(name(of: id)): \(err)")
        }
    }
}

private let logger = Logger(subsystem: "com.gabrielbelli.Earshot", category: "earshot")

/// State changes, switches and sent commands. Read them with
/// `log show --last 1h --predicate 'subsystem == "com.gabrielbelli.Earshot"'`.
func log(_ message: String) {
    logger.notice("\(message, privacy: .public)")
}

// MARK: - Settings

enum Settings {
    static let store = UserDefaults.standard

    static func registerDefaults() {
        store.register(defaults: [
            "useHeadset.output": true,
            "useHeadset.alerts": true,
            "useHeadset.input": true,
        ])
        migrateSharedList()
    }

    /// Older builds kept one list for every role. Split it: a device stays on a role only when it
    /// has a stream there. The old key is left in place.
    private static func migrateSharedList() {
        guard store.stringArray(forKey: key(.input)) == nil,
              store.stringArray(forKey: key(.output)) == nil,
              let legacy = store.stringArray(forKey: "priority.devices") else { return }
        let all = legacy.compactMap(Preferred.init(stored:)).map { pref in
            Preferred(key: pref.key, name: Audio.label(pref))
        }
        guard !all.isEmpty else { return }
        let input = all.filter { serves($0, .input) }
        let output = all.filter { serves($0, .output) }
        setPreferred(.input, input.isEmpty ? defaultOrder(.input) : input)
        setPreferred(.output, output.isEmpty ? defaultOrder(.output) : output)
        log("split the shared priority list into sound output and microphone")
    }

    /// Connected devices must have a stream for the role. A missing device is kept when its kind
    /// is known: a Lark is microphone only, a headset is both.
    private static func serves(_ pref: Preferred, _ role: Role) -> Bool {
        let matches = Audio.devices(matching: pref.key)
        if !matches.isEmpty { return matches.contains { Audio.hasStreams($0.id, role.scope) } }
        if pref.isLark { return role == .input }
        if pref.isHeadset { return true }
        let blob = (pref.key + " " + pref.name).lowercased()
        if blob.contains("mic") { return role == .input }
        return true
    }

    static func useHeadset(_ role: Role) -> Bool { store.bool(forKey: "useHeadset.\(role.rawValue)") }
    static func setUseHeadset(_ role: Role, _ on: Bool) { store.set(on, forKey: "useHeadset.\(role.rawValue)") }

    static func fallback(_ role: Role) -> Fallback { Fallback(stored: store.string(forKey: "fallback.\(role.rawValue)")) }
    static func setFallback(_ role: Role, _ fallback: Fallback) { store.set(fallback.stored, forKey: "fallback.\(role.rawValue)") }

    /// UID of the device that was in use just before a preferred device took the role.
    static func previous(_ role: Role) -> String? { store.string(forKey: "previous.\(role.rawValue)") }
    static func setPrevious(_ role: Role, _ uid: String) { store.set(uid, forKey: "previous.\(role.rawValue)") }

    /// Highest priority first. Each role keeps its own list.
    /// Sound effects use the sound-output list until someone gives them a separate one.
    static func preferred(_ role: Role) -> [Preferred] {
        if role == .alerts, alertsFollowOutput() { return preferred(.output) }
        if let stored = store.stringArray(forKey: key(role)) {
            return stored.compactMap(Preferred.init(stored:))
        }
        return defaultOrder(role)
    }

    static func setPreferred(_ role: Role, _ devices: [Preferred]) {
        store.set(devices.map(\.stored), forKey: key(role))
    }

    static func alertsFollowOutput() -> Bool {
        store.object(forKey: key(.alerts)) == nil
    }

    /// `on` drops the separate alerts list. Off copies the current output order so it can be edited.
    static func setAlertsFollowOutput(_ on: Bool) {
        if on {
            store.removeObject(forKey: key(.alerts))
        } else if alertsFollowOutput() {
            setPreferred(.alerts, preferred(.output))
        }
    }

    private static func key(_ role: Role) -> String { "priority.\(role.rawValue)" }

    /// Microphone: Lark, then a headset. Output: the headset. Names follow what is plugged in.
    private static func defaultOrder(_ role: Role) -> [Preferred] {
        let devices = Audio.allDevices()
        let larkName = devices.first(where: Audio.isLark).map(Audio.label) ?? "Lark M2"
        let headsetName = devices.first(where: Audio.isHeadset).map(Audio.label) ?? "Headset"
        switch role {
        case .input:
            return [
                Preferred(key: Preferred.larkKind, name: larkName),
                Preferred(key: Preferred.headsetKind, name: headsetName),
            ]
        case .output, .alerts:
            return [Preferred(key: Preferred.headsetKind, name: headsetName)]
        }
    }
}

// MARK: - Switcher

final class Switcher {
    private var lastDefault: [Role: AudioObjectID] = [:]
    private var larkLinked = false
    /// False until the receiver has answered a link report. Missing is not the same as off.
    private var larkKnown = false
    private var headsetOn = false
    /// False until the dongle has answered a status report.
    private var headsetKnown = false
    /// A preferred device is ready, but CoreAudio has not listed it yet.
    private var connectPending = false
    /// False until the first settle, so a device appearing at launch does not steal the sound.
    private var started = false
    private var routing = false
    private var described: [Role: String] = [:]
    private var lastReadiness: [String] = []
    /// Object ids of preferred devices seen while they were listed, so an unplug is still
    /// recognisable after CoreAudio has dropped the device.
    private var preferredIDs: Set<AudioObjectID> = []

    init() {
        for role in Role.allCases {
            lastDefault[role] = Audio.defaultDevice(role)
            var addr = Audio.address(role.selector)
            AudioObjectAddPropertyListenerBlock(Audio.system, &addr, .main) { [weak self] _, _ in self?.defaultChanged(role) }
        }
        var devicesAddr = Audio.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(Audio.system, &devicesAddr, .main) { [weak self] _, _ in
            guard let self, self.started, !self.routing else { return }
            let now = self.readiness()
            guard now != self.lastReadiness || self.connectPending else { return }
            self.route()
        }
    }

    /// Routes when the list changes, or when a Lark or a headset becomes ready or not.
    /// A battery tick must not pull a role back after someone picked a device by hand.
    func apply(larkLinked: Bool, larkKnown: Bool, headsetOn: Bool, headsetKnown: Bool, force: Bool = false) {
        let changed = force
            || self.larkLinked != larkLinked || self.larkKnown != larkKnown
            || self.headsetOn != headsetOn || self.headsetKnown != headsetKnown
        self.larkLinked = larkLinked
        self.larkKnown = larkKnown
        self.headsetOn = headsetOn
        self.headsetKnown = headsetKnown
        guard changed || !started else { return }
        started = true
        route()
    }

    /// Remembers the device in use when a preferred device takes over.
    /// A move from one preferred device to another does not count.
    private func defaultChanged(_ role: Role) {
        let new = Audio.defaultDevice(role)
        let old = lastDefault[role]
        lastDefault[role] = new
        guard started, let old, old != new else { return }
        rememberPreferred()
        if !preferredIDs.contains(old), preferredIDs.contains(new),
           let uid = Audio.string(old, kAudioDevicePropertyDeviceUID) {
            Settings.setPrevious(role, uid)
        }
        // The device vanished and macOS picked a replacement. A hand-made switch leaves the old
        // device in the list, so it is left alone until readiness changes.
        if preferredIDs.contains(old), !managed(role).contains(old) {
            preferredIDs.remove(old)
            follow(role)
        }
    }

    private func route() {
        guard !routing else { return }
        routing = true
        defer {
            routing = false
            lastReadiness = readiness()
        }
        rememberPreferred()
        var waiting = false
        for role in Role.allCases where Settings.useHeadset(role) {
            switch choice(role) {
            case .device(let id):
                if Audio.defaultDevice(role) != id { Audio.setDefault(role, id) }
                note(role, Audio.name(of: Audio.defaultDevice(role)))
            case .wait:
                waiting = true
                note(role, "waiting for \(soonName(role) ?? "a device")")
            case nil:
                if managed(role).contains(Audio.defaultDevice(role)) { moveToFallback(role) }
                else { note(role, "left on \(Audio.name(of: Audio.defaultDevice(role)))") }
            }
        }
        connectPending = waiting
    }

    private func follow(_ role: Role) {
        switch choice(role) {
        case .device(let id):
            if Audio.defaultDevice(role) != id { Audio.setDefault(role, id) }
            note(role, Audio.name(of: Audio.defaultDevice(role)))
        case .wait:
            connectPending = true
        case nil:
            moveToFallback(role)
        }
    }

    private func readiness() -> [String] {
        Role.allCases.map { role in
            switch choice(role) {
            case .device(let id): "\(role.rawValue)=device:\(id)"
            case .wait: "\(role.rawValue)=wait"
            case nil: "\(role.rawValue)=none"
            }
        }
    }

    private func rememberPreferred() {
        let live = Set(Role.allCases.flatMap { managed($0) })
        let listed = Set(Audio.allDevices().map(\.id))
        preferredIDs = Set(preferredIDs.filter { !listed.contains($0) || live.contains($0) })
        preferredIDs.formUnion(live)
    }

    /// First preferred device that is ready for this role. Nil means none of them are.
    /// `.wait` means a higher one is ready but its sound device is not listed yet.
    private func choice(_ role: Role) -> Choice? {
        for pref in Settings.preferred(role) {
            switch availability(pref, role) {
            case .ready(let id): return .device(id)
            case .soon: return .wait
            case .skip: continue
            }
        }
        return nil
    }

    private enum Choice { case device(AudioObjectID), wait }
    private enum Availability: Equatable { case ready(AudioObjectID), soon, skip }

    private func availability(_ pref: Preferred, _ role: Role) -> Availability {
        let matches = Audio.devices(matching: pref.key).filter { Audio.hasStreams($0.id, role.scope) }
        if let device = matches.first {
            if Audio.isLark(device) {
                if !larkKnown { return .soon }
                if !larkLinked { return .skip }
                return .ready(device.id)
            }
            if Audio.isHeadset(device) {
                if !headsetKnown { return .soon }
                if !headsetOn { return .skip }
                return .ready(device.id)
            }
            return .ready(device.id)
        }
        if pref.isLark, role == .input, !larkKnown || larkLinked { return .soon }
        if pref.isHeadset, !headsetKnown || headsetOn { return .soon }
        return .skip
    }

    private func soonName(_ role: Role) -> String? {
        Settings.preferred(role).first { availability($0, role) == .soon }.map(Audio.label)
    }

    private func moveToFallback(_ role: Role) {
        guard let target = target(for: role), Audio.defaultDevice(role) != target else {
            if Settings.fallback(role) == .none {
                note(role, "staying on \(Audio.name(of: Audio.defaultDevice(role)))")
            }
            return
        }
        Audio.setDefault(role, target)
        note(role, Audio.name(of: target))
    }

    /// Preferred devices that are listed and have a stream for the role, ready or not.
    private func managed(_ role: Role) -> [AudioObjectID] {
        Settings.preferred(role).flatMap { pref in
            Audio.devices(matching: pref.key).filter { Audio.hasStreams($0.id, role.scope) }.map(\.id)
        }
    }

    private func note(_ role: Role, _ text: String) {
        guard described[role] != text else { return }
        described[role] = text
        log("route \(role.title) -> \(text)")
    }

    private func target(for role: Role) -> AudioObjectID? {
        let previous = Settings.previous(role).flatMap(Audio.device(uid:))?.id
        switch Settings.fallback(role) {
        case .none: return nil
        case .previous: return previous
        case .device(let uid, _): return Audio.device(uid: uid)?.id ?? previous
        }
    }

    func previousName(_ role: Role) -> String? {
        Settings.previous(role).flatMap(Audio.device(uid:))?.name
    }
}
