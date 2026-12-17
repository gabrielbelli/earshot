// Default-device switching.
//
// Each role (sound output, sound effects, microphone) has its own list, top to bottom, and takes
// the first device that is ready and has a stream for that role. A Lark is ready when a
// transmitter is linked, and only for the microphone. A headset is ready when it is on. Any other
// device is ready when it is connected. Until the first report, a Lark or a headset is not treated
// as off: that role waits, so a slow report cannot hand it to the next device. Sound effects follow
// sound output until given their own list.
//
// When nothing in the list is ready, a role goes to the last device that was in use, a chosen
// device, or stays where it is. A listed Lark with no transmitter linked, or a listed headset that
// is off, is left, because it gives silence.
//
// A device picked by hand stays until a listed device becomes ready or stops being ready. macOS
// also moves the defaults by itself, onto a device that has just connected or away from one that
// has gone. Earshot puts a move onto a device that has just connected back while a listed device
// is ready for the role, and routes again after a move away from a device that has gone.
//
// The decisions are pure functions in `Routing`, so they can be tested without hardware.
// `Switcher` reads CoreAudio and Settings, asks `Routing`, and writes the result.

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
        let parts = (stored ?? "").split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            .map(String.init)
        switch parts.first {
        case "none": self = .none
        case "device" where parts.count == 3 && !parts[1].isEmpty: self = .device(uid: parts[1], name: parts[2])
        default: self = .previous
        }
    }

    /// The same option. A device is compared by UID only, so a saved name that differs from the
    /// name shown today still counts.
    func selects(_ other: Fallback) -> Bool {
        switch (self, other) {
        case (.none, .none), (.previous, .previous): true
        case (.device(let a, _), .device(let b, _)): a == b
        default: false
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

    /// The lookups below take the device list as an argument, so a caller that makes many of them,
    /// such as the menu, enumerates the devices once.
    static func devices(for role: Role, in all: [AudioDevice]) -> [AudioDevice] {
        all.filter { hasStreams($0.id, role.scope) }
    }

    static func device(uid: String, in all: [AudioDevice]) -> AudioDevice? {
        all.first { $0.uid == uid }
    }

    /// For log lines. The menu uses `label` or `currentName`.
    static func name(of id: AudioObjectID) -> String {
        string(id, kAudioObjectPropertyName) ?? "device \(id)"
    }

    /// Model UID when the device has one, so a dongle moved to another port still matches.
    static func devices(matching key: String) -> [AudioDevice] {
        devices(matching: key, in: allDevices())
    }

    static func devices(matching key: String, in devices: [AudioDevice]) -> [AudioDevice] {
        if key == Preferred.larkKind { return devices.filter(isLark) }
        if key == Preferred.headsetKind { return devices.filter(isHeadset) }
        return devices.filter { device in
            if let model = device.modelUID, model.caseInsensitiveCompare(key) == .orderedSame { return true }
            return device.uid.caseInsensitiveCompare(key) == .orderedSame
        }
    }

    /// Connected devices for this role that are not already in its list, one entry per model.
    static func addableDevices(for role: Role, in all: [AudioDevice]) -> [Preferred] {
        let chosen = Settings.preferred(role)
        var seen = Set<String>()
        var found: [Preferred] = []
        for device in devices(for: role, in: all) {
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

    /// Menu name. Only a Lark's USB product string is renamed.
    static func label(_ device: AudioDevice) -> String {
        isLark(device) ? larkLabel(device.name) : device.name
    }

    static func label(_ pref: Preferred) -> String {
        pref.isLark ? larkLabel(pref.name) : pref.name
    }

    /// Name of the device macOS is using for this role, or "None" when it has none.
    static func currentName(_ role: Role, in all: [AudioDevice]) -> String {
        let id = defaultDevice(role)
        guard id != kAudioObjectUnknown, let device = all.first(where: { $0.id == id }) else {
            return "None"
        }
        return label(device)
    }

    /// True when `key` ends in ":<vendor>:<product>", the model UID of a USB audio device.
    static func matchesModel(_ key: String, vendor: Int, products: [Int]) -> Bool {
        let lower = key.lowercased()
        return products.contains { lower.hasSuffix(String(format: ":%04x:%04x", vendor, $0)) }
    }

    static func transportType(_ id: AudioObjectID) -> UInt32? {
        var addr = address(kAudioDevicePropertyTransportType)
        var type: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &type) == noErr else { return nil }
        return type
    }

    static func isBluetooth(_ id: AudioObjectID) -> Bool {
        let type = transportType(id)
        return type == kAudioDeviceTransportTypeBluetooth || type == kAudioDeviceTransportTypeBluetoothLE
    }

    static func isBuiltIn(_ id: AudioObjectID) -> Bool {
        transportType(id) == kAudioDeviceTransportTypeBuiltIn
    }

    /// A loopback driver or an aggregate device: it may carry no sound of its own.
    static func isVirtualOrAggregate(_ id: AudioObjectID) -> Bool {
        let type = transportType(id)
        return type == kAudioDeviceTransportTypeVirtual || type == kAudioDeviceTransportTypeAggregate
    }

    static func defaultDevice(_ role: Role) -> AudioObjectID {
        var addr = address(role.selector)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &id)
        return id
    }

    /// True when the read-back shows the new device.
    @discardableResult
    static func setDefault(_ role: Role, _ id: AudioObjectID) -> Bool {
        var addr = address(role.selector)
        var value = id
        let err = AudioObjectSetPropertyData(system, &addr, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &value)
        let now = defaultDevice(role)
        if err == noErr && now == id {
            log("\(role.title) -> \(name(of: id))")
        } else if err == noErr {
            log("anomaly: \(role.title) did not stay on \(name(of: id)), still \(name(of: now))")
        } else {
            log("could not set \(role.title) to \(name(of: id)): \(err)")
        }
        return err == noErr && now == id
    }
}

private let logger = Logger(subsystem: "com.gabrielbelli.Earshot", category: "earshot")

/// Where log lines go. The tests replace it so they do not write to Earshot's log.
var logSink: (String) -> Void = { message in logger.notice("\(message, privacy: .public)") }

/// State changes, switches and sent commands. Read them with
/// `/usr/bin/log show --last 1h --predicate 'subsystem == "com.gabrielbelli.Earshot"'`.
func log(_ message: String) {
    logSink(message)
}

// MARK: - Settings

/// The part of `UserDefaults` that Settings uses, so the tests can keep their values in memory.
protocol SettingsStore: AnyObject {
    func object(forKey defaultName: String) -> Any?
    func string(forKey defaultName: String) -> String?
    func stringArray(forKey defaultName: String) -> [String]?
    func bool(forKey defaultName: String) -> Bool
    func set(_ value: Any?, forKey defaultName: String)
    func removeObject(forKey defaultName: String)
    func register(defaults registrationDictionary: [String: Any])
}

extension UserDefaults: SettingsStore {}

enum Settings {
    /// The tests replace this with a store in memory.
    static var store: SettingsStore = UserDefaults.standard
    /// How Settings sees connected devices. The tests replace both.
    static var connectedDevices: () -> [AudioDevice] = Audio.allDevices
    static var hasStreams: (AudioObjectID, AudioObjectPropertyScope) -> Bool = Audio.hasStreams

    static func registerDefaults() {
        // "useHeadset" is historical: the keys now mean "switch this role automatically".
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
        let matches = Audio.devices(matching: pref.key, in: connectedDevices())
        if !matches.isEmpty { return matches.contains { hasStreams($0.id, role.scope) } }
        if pref.isLark { return role == .input }
        if pref.isHeadset { return true }
        let blob = (pref.key + " " + pref.name).lowercased()
        if blob.contains("mic") { return role == .input }
        return true
    }

    static func switchesAutomatically(_ role: Role) -> Bool { store.bool(forKey: "useHeadset.\(role.rawValue)") }
    static func setSwitchesAutomatically(_ role: Role, _ on: Bool) { store.set(on, forKey: "useHeadset.\(role.rawValue)") }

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
        let devices = connectedDevices()
        let larkName = devices.first(where: Audio.isLark).map(Audio.label) ?? larkDisplayName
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

// MARK: - Routing decisions

/// Link and power of the Lark and the headset, as last reported. Battery levels are left out on
/// purpose: a battery report must never move the sound.
struct DeviceStates: Equatable {
    var larkLinked = false
    /// False until the receiver has answered a link report. Missing is not the same as off.
    var larkKnown = false
    var headsetOn = false
    /// False until the dongle has answered a status report.
    var headsetKnown = false
}

/// How one list entry stands for a role.
enum Availability: Equatable {
    case ready(AudioObjectID)
    /// Ready, or not yet known, but its sound device is not usable yet. The role waits for it.
    case soon
    case skip
}

/// What a role should be on. Nil (no choice) means nothing in the list is ready.
enum Choice: Equatable {
    case device(AudioObjectID)
    case wait
}

/// A change of a role's default device, as seen by the listener.
struct DefaultChange {
    var new: AudioObjectID
    /// Earshot itself wrote `new` for this role, and the read-back showed it.
    var ownWrite = false
    /// What the role should be on now.
    var choice: Choice?
    /// CoreAudio no longer lists the old device.
    var oldGone: Bool
    /// The old device was a listed device of this role.
    var oldPreferred: Bool
    /// The new device is in the role's list but not ready: a Lark with no transmitter linked, or a
    /// headset that is off.
    var newSilent: Bool
    /// The new device connected only a few seconds ago.
    var newJustArrived: Bool
    /// The new device is Bluetooth. macOS moves roles onto Bluetooth devices by itself at any time,
    /// for example when an app starts to record, not only when they connect.
    var newBluetoothMic = false
}

enum Reaction: Equatable {
    /// Earshot's own write, the device wanted, or the role is waiting for a device.
    case ignore
    /// The device in use went away. Route the role again.
    case reroute
    /// Treated as a hand pick, kept until the ready devices change.
    case keep
    /// macOS moved the role. The text says why, for the log.
    case putBack(String)
}

/// A device Earshot could fall back to.
struct FallbackCandidate {
    var id: AudioObjectID
    var builtIn = false
    var virtualOrAggregate = false
}

enum Routing {
    /// `matches` are the devices that match the entry and have a stream for the role.
    static func availability(_ pref: Preferred, _ role: Role, matches: [AudioDevice],
                             states: DeviceStates) -> Availability {
        if let device = matches.first {
            if Audio.isLark(device) {
                // The Lark is a microphone. It never takes sound output, even if it lists a stream.
                guard role == .input else { return .skip }
                if !states.larkKnown { return .soon }
                return states.larkLinked ? .ready(device.id) : .skip
            }
            if Audio.isHeadset(device) {
                if !states.headsetKnown { return .soon }
                return states.headsetOn ? .ready(device.id) : .skip
            }
            return .ready(device.id)
        }
        if pref.isLark, role == .input, !states.larkKnown || states.larkLinked { return .soon }
        if pref.isHeadset, !states.headsetKnown || states.headsetOn { return .soon }
        return .skip
    }

    /// First entry that is ready. `.wait` when a higher entry is ready but not usable yet.
    static func choice(_ prefs: [Preferred], _ role: Role, matches: (Preferred) -> [AudioDevice],
                       states: DeviceStates) -> Choice? {
        for pref in prefs {
            switch availability(pref, role, matches: matches(pref), states: states) {
            case .ready(let id): return .device(id)
            case .soon: return .wait
            case .skip: continue
            }
        }
        return nil
    }

    /// Every entry's state, not just the winner, so a device becoming ready lower down the list
    /// also ends a hand pick. Battery levels cannot be part of it.
    static func readiness(_ prefs: [Preferred], _ role: Role, matches: (Preferred) -> [AudioDevice],
                          states: DeviceStates) -> String {
        let entries = prefs.map { pref in
            switch availability(pref, role, matches: matches(pref), states: states) {
            case .ready(let id): "\(id)"
            case .soon: "soon"
            case .skip: "-"
            }
        }
        return "\(role.rawValue)=" + entries.joined(separator: ",")
    }

    /// A listed device that is ready for the role. A Lark counts only for the microphone and only
    /// when linked, a headset only when on.
    static func isReady(_ device: AudioDevice, _ role: Role, states: DeviceStates) -> Bool {
        if Audio.isLark(device) { return role == .input && states.larkKnown && states.larkLinked }
        if Audio.isHeadset(device) { return states.headsetKnown && states.headsetOn }
        return true
    }

    /// Link, power or a forced route changes the routing. A battery report on its own does not.
    static func shouldRoute(from old: DeviceStates, to new: DeviceStates, started: Bool, force: Bool) -> Bool {
        force || !started || old != new
    }

    /// The device in use just before a listed device took over is kept for "Last used". A move
    /// between listed devices does not count, nor does Earshot undoing a macOS move onto a device
    /// that had just connected.
    static func remembersPrevious(oldPreferred: Bool, newPreferred: Bool, oldJustArrived: Bool) -> Bool {
        !oldPreferred && newPreferred && !oldJustArrived
    }

    /// CoreAudio does not say who changed a default. A move onto a silent listed device, or onto a
    /// device that has just connected, or of the microphone onto a Bluetooth device, while a higher listed device is ready for the
    /// role, is taken to be macOS, and is put back. A move away from a
    /// device that went away is routed again. Any other move is taken to be a hand pick.
    static func reaction(to change: DefaultChange) -> Reaction {
        // Includes the fallback, which by definition is not the list's choice.
        if change.ownWrite { return .ignore }
        if change.oldGone {
            if change.oldPreferred { return .reroute }
            // A hand pick ends when its device goes away. Route again only when a listed device
            // is ready, so an unplug of an unlisted device never sends the role to the fallback.
            if case .device = change.choice { return .reroute }
        }
        let want: AudioObjectID?
        switch change.choice {
        case .device(let id): want = id
        case .wait: return .ignore
        case nil: want = nil
        }
        guard change.new != want else { return .ignore }
        if change.newSilent { return .putBack("is not ready") }
        if want != nil, change.newJustArrived { return .putBack("was picked by macOS when it arrived") }
        if want != nil, change.newBluetoothMic { return .putBack("is Bluetooth, which macOS picks by itself") }
        return .keep
    }

    /// Where a put-back writes: the device the role was on before macOS moved it, when that device
    /// is still connected, has a stream for the role and is not silent. That keeps a hand pick
    /// through a move macOS made. Nil means route the role from its list.
    static func putBackTarget(old: AudioObjectID, oldListed: Bool, oldHasStream: Bool,
                              oldSilent: Bool) -> AudioObjectID? {
        oldListed && oldHasStream && !oldSilent ? old : nil
    }

    /// Somewhere live to go from a silent Lark or headset dongle when no fallback is known: the
    /// built-in device, then the first device that is not virtual or an aggregate. Nil when there
    /// is none, and the role stays.
    static func escape(_ live: [FallbackCandidate]) -> AudioObjectID? {
        (live.first(where: \.builtIn) ?? live.first { !$0.virtualOrAggregate })?.id
    }

    /// Where the fallback sends a role, or nil when nothing should be written.
    /// - Parameters:
    ///   - silent: listed devices that are not ready for the role. The role never goes to one,
    ///     and leaves `current` when it is one.
    ///   - previous: the "Last used" device, if it is connected.
    ///   - named: the chosen fallback device, if it is connected.
    ///   - live: devices with a stream for the role, without the silent listed ones.
    static func fallbackTarget(_ fallback: Fallback, current: AudioObjectID, silent: Set<AudioObjectID>,
                               previous: AudioObjectID?, named: AudioObjectID?,
                               live: [FallbackCandidate]) -> AudioObjectID? {
        let currentSilent = silent.contains(current)
        let previous = previous.flatMap { silent.contains($0) ? nil : $0 }
        let named = named.flatMap { silent.contains($0) ? nil : $0 }
        var target: AudioObjectID?
        switch fallback {
        // "Don't switch" still leaves a silent device.
        case .none: target = currentSilent ? previous : nil
        case .previous: target = previous
        case .device: target = named ?? previous
        }
        if target == nil, currentSilent { target = escape(live) }
        return target == current ? nil : target
    }
}

/// Bounds how often Earshot puts one role back, so a tug of war with another app ends. The count
/// starts again after a quiet period with no correction, after a route, or when a device arrives.
struct CorrectionBudget {
    static let limit = 3
    static let quietPeriod: TimeInterval = 30

    enum Verdict: Equatable {
        case allowed
        /// The first refusal, worth one log line.
        case exhausted
        case refused
    }

    private var count: [Role: Int] = [:]
    private var last: [Role: Date] = [:]

    /// Every attempt, allowed or not, restarts the quiet period, so a steady tug of war stays capped.
    mutating func spend(_ role: Role, at now: Date) -> Verdict {
        if let last = last[role], now.timeIntervalSince(last) > Self.quietPeriod { count[role] = 0 }
        let used = count[role, default: 0]
        count[role] = used + 1
        last[role] = now
        if used < Self.limit { return .allowed }
        return used == Self.limit ? .exhausted : .refused
    }

    mutating func reset() {
        count = [:]
        last = [:]
    }
}

/// Spots a role that stays off the list's choice: a macOS move Earshot did not put back, a put-back
/// that did not stick, or a hand pick. Each episode is reported once, with an "anomaly:" log line.
struct Watchdog {
    static let grace: TimeInterval = 20

    private var since: [Role: (current: AudioObjectID, want: AudioObjectID, at: Date)] = [:]
    private var reported: Set<Role> = []

    /// Takes what the role is on and what the list wants, or nil when the list wants nothing in
    /// particular. Returns true once per episode, when the mismatch has lasted `grace` seconds.
    mutating func check(_ role: Role, current: AudioObjectID, want: AudioObjectID?, at now: Date) -> Bool {
        guard let want, current != want else {
            since[role] = nil
            reported.remove(role)
            return false
        }
        if let open = since[role], open.current == current, open.want == want {
            guard !reported.contains(role), now.timeIntervalSince(open.at) >= Self.grace else { return false }
            reported.insert(role)
            return true
        }
        since[role] = (current, want, now)
        reported.remove(role)
        return false
    }
}

/// Which devices connected in the last few seconds. macOS moves the defaults onto a new device by
/// itself, more than once and up to a few seconds later, so a move onto it inside the window is not
/// a hand pick. A later move is. A device listed at launch may have connected just before it, so
/// for the first window after launch a move onto one of those may also be macOS.
struct Arrivals {
    static let window: TimeInterval = 6

    private var listed: Set<AudioObjectID>
    private var arrived: [AudioObjectID: Date] = [:]
    private let launchListed: Set<AudioObjectID>
    private let launched: Date

    /// `listed` is what CoreAudio lists at launch, at `launched`. Those devices never count as
    /// arrived, but count for `mayBeMacOSMove` until the window after launch ends.
    init(listed: Set<AudioObjectID>, at launched: Date) {
        self.listed = listed
        launchListed = listed
        self.launched = launched
    }

    /// Takes the current device list. True when a device is new since the last call.
    mutating func note(listed now: Set<AudioObjectID>, at date: Date) -> Bool {
        let new = now.subtracting(listed)
        arrived = arrived.filter { date.timeIntervalSince($0.value) < Self.window }
        for id in new { arrived[id] = date }
        listed = now
        return !new.isEmpty
    }

    /// CoreAudio listed the device at the last `note`.
    func isListed(_ id: AudioObjectID) -> Bool {
        listed.contains(id)
    }

    func justArrived(_ id: AudioObjectID, at date: Date) -> Bool {
        arrived[id].map { date.timeIntervalSince($0) < Self.window } ?? false
    }

    /// A move onto the device may be macOS: it just arrived, or it was listed at launch and the
    /// window after launch has not ended.
    func mayBeMacOSMove(_ id: AudioObjectID, at date: Date) -> Bool {
        justArrived(id, at: date) || (launchListed.contains(id) && date.timeIntervalSince(launched) < Self.window)
    }
}

// MARK: - Switcher

final class Switcher {
    /// Called on every change of a default device, before any routing, so the menu bar can redraw.
    var onDefaultChange: (() -> Void)?
    private var lastDefault: [Role: AudioObjectID] = [:]
    private var states = DeviceStates()
    /// A preferred device is ready, but CoreAudio has not listed it yet.
    private var connectPending = false
    /// False until the first settle, so a device appearing at launch does not steal the sound.
    private var started = false
    private var described: [Role: String] = [:]
    private var lastReadiness: [String] = []
    /// Object ids of each role's preferred devices seen while they were listed, so an unplug is
    /// still recognisable after CoreAudio has dropped the device.
    private var preferredIDs: [Role: Set<AudioObjectID>] = [:]
    private var arrivals: Arrivals
    private var corrections = CorrectionBudget()
    /// The device Earshot last wrote for each role, until the listener reports it. That report is
    /// Earshot's own write, not a hand pick.
    private var ownWrite: [Role: AudioObjectID] = [:]
    /// One device list for the whole of a routing event, while `withSnapshot` runs. Reading it
    /// costs three property reads per device, and a single event needs it dozens of times.
    private var snapshot: [AudioDevice]?
    /// Roles whose listed device went away while a higher entry was still waiting. When the wait
    /// ends with nothing ready, the fallback applies even though the role is on macOS's choice.
    private var owedFallback: Set<Role> = []
    private var watchdog = Watchdog()
    /// Devices picked through Earshot itself (the Stream Deck picker), kept like a hand pick and
    /// not reported by the watchdog. Cleared when the role is routed again.
    private var deliberate: [Role: AudioObjectID] = [:]
    /// Roles last put back or kept as a hand pick, for the anomaly line.
    private var lastReaction: [Role: String] = [:]
    private var auditTimer: Timer?

    init() {
        arrivals = Arrivals(listed: Set(Audio.allDevices().map(\.id)), at: Date())
        for role in Role.allCases {
            lastDefault[role] = Audio.defaultDevice(role)
            var addr = Audio.address(role.selector)
            AudioObjectAddPropertyListenerBlock(Audio.system, &addr, .main) { [weak self] _, _ in self?.defaultChanged(role) }
        }
        var devicesAddr = Audio.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(Audio.system, &devicesAddr, .main) { [weak self] _, _ in
            guard let self else { return }
            self.withSnapshot {
                self.noteArrivals()
                guard self.started else { return }
                let now = self.readiness()
                guard now != self.lastReadiness || self.connectPending else { return }
                self.route()
            }
        }
        auditTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.audit() }
    }

    /// Logs an "anomaly:" line when a role has stayed off the list's choice for `Watchdog.grace`.
    private func audit() {
        guard started else { return }
        withSnapshot {
            for role in Role.allCases where Settings.switchesAutomatically(role) {
                var want: AudioObjectID?
                if case .device(let id) = choice(role) { want = id }
                let current = Audio.defaultDevice(role)
                if deliberate[role] == current { want = nil }
                guard watchdog.check(role, current: current, want: want, at: Date()), let want else { continue }
                let why = lastReaction[role].map { ", last reaction: \($0)" } ?? ""
                log("anomaly: \(role.title) on \(Audio.name(of: current)) for \(Int(Watchdog.grace)) s, "
                    + "list wants \(Audio.name(of: want))\(why)")
            }
        }
    }

    /// Routes on the first call, when link or power changes, or when forced by a settings change.
    /// A battery tick must not pull a role back after someone picked a device by hand.
    func apply(_ next: DeviceStates, force: Bool = false) {
        let changed = Routing.shouldRoute(from: states, to: next, started: started, force: force)
        states = next
        guard changed else { return }
        started = true
        withSnapshot { route() }
    }

    /// Called from both listeners: HAL does not promise the device list is reported before the
    /// default change it caused.
    private func noteArrivals() {
        if arrivals.note(listed: Set(devices().map(\.id)), at: Date()) { corrections.reset() }
    }

    private func justArrived(_ id: AudioObjectID) -> Bool {
        arrivals.justArrived(id, at: Date())
    }

    /// Runs `body` with one device list for all lookups in it. Nested calls share the outer list.
    private func withSnapshot(_ body: () -> Void) {
        guard snapshot == nil else { return body() }
        snapshot = Audio.allDevices()
        defer { snapshot = nil }
        body()
    }

    private func devices() -> [AudioDevice] {
        snapshot ?? Audio.allDevices()
    }

    /// Writes a default and remembers it, so its listener report is not taken for a hand pick.
    private func write(_ role: Role, _ id: AudioObjectID) {
        if Audio.setDefault(role, id) { ownWrite[role] = id }
    }

    /// Records "Last used", then puts the role back when macOS moved it (see
    /// `Routing.reaction`). Earshot's own writes also arrive here, after `route()` has returned,
    /// and are ignored.
    private func defaultChanged(_ role: Role) {
        let new = Audio.defaultDevice(role)
        let old = lastDefault[role]
        lastDefault[role] = new
        // Any report ends the record: a later move onto the same device is someone else's.
        let own = ownWrite.removeValue(forKey: role) == new
        onDefaultChange?()
        guard started, let old, old != new else { return }
        withSnapshot { react(role, old: old, new: new, own: own) }
    }

    private func react(_ role: Role, old: AudioObjectID, new: AudioObjectID, own: Bool) {
        noteArrivals()
        rememberPreferred()
        let preferred = preferredIDs[role, default: []]
        if Routing.remembersPrevious(oldPreferred: preferred.contains(old), newPreferred: preferred.contains(new),
                                     oldJustArrived: justArrived(old)),
           let uid = Audio.string(old, kAudioDevicePropertyDeviceUID) {
            Settings.setPrevious(role, uid)
        }
        guard Settings.switchesAutomatically(role) else { return }
        let choice = choice(role)
        let change = DefaultChange(
            new: new, ownWrite: own, choice: choice, oldGone: !arrivals.isListed(old),
            oldPreferred: preferred.contains(old), newSilent: isSilent(new, role),
            newJustArrived: arrivals.mayBeMacOSMove(new, at: Date()),
            newBluetoothMic: role == .input && Audio.isBluetooth(new))
        switch Routing.reaction(to: change) {
        case .ignore:
            return
        case .reroute:
            preferredIDs[role]?.remove(old)
            if choice == .wait, preferred.contains(old) { owedFallback.insert(role) }
            follow(role)
        case .keep:
            owedFallback.remove(role)
            // The next route line for this role must not be dropped as a repeat.
            described[role] = nil
            lastReaction[role] = "kept \(Audio.name(of: new)) as a hand pick"
            log("\(role.title): \(Audio.name(of: new)) chosen, keeping it until the ready devices change")
        case .putBack(let reason):
            switch corrections.spend(role, at: Date()) {
            case .allowed:
                if let target = Routing.putBackTarget(
                    old: old, oldListed: arrivals.isListed(old), oldHasStream: Audio.hasStreams(old, role.scope),
                    oldSilent: isSilent(old, role)) {
                    log("\(role.title): \(Audio.name(of: new)) \(reason), putting it back on \(Audio.name(of: target))")
                    write(role, target)
                    note(role, Audio.name(of: Audio.defaultDevice(role)))
                } else {
                    log("\(role.title): \(Audio.name(of: new)) \(reason), routing it again")
                    follow(role)
                }
            case .exhausted:
                lastReaction[role] = "gave up putting back \(Audio.name(of: new))"
                log("anomaly: \(role.title): \(Audio.name(of: new)) keeps coming back, leaving it")
            case .refused:
                break
            }
        }
    }

    /// A device picked on purpose through Earshot. Kept until the ready devices change, as a hand
    /// pick is. Alerts follow when they follow output.
    func pick(_ role: Role, uid: String) {
        guard let device = Audio.device(uid: uid, in: Audio.allDevices()),
              Audio.hasStreams(device.id, role.scope) else {
            log("pick \(role.title): no device \(uid.suffix(8))")
            return
        }
        var roles = [role]
        if role == .output, Settings.alertsFollowOutput() { roles.append(.alerts) }
        for each in roles {
            deliberate[each] = device.id
            owedFallback.remove(each)
            described[each] = nil
            write(each, device.id)
            lastReaction[each] = "picked \(Audio.label(device)) on purpose"
            log("\(each.title): \(Audio.label(device)) picked on purpose")
        }
    }

    private func route() {
        corrections.reset()
        deliberate = [:]
        defer { lastReadiness = readiness() }
        rememberPreferred()
        var waiting = false
        for role in Role.allCases where Settings.switchesAutomatically(role) {
            switch choice(role) {
            case .device(let id):
                owedFallback.remove(role)
                if Audio.defaultDevice(role) != id { write(role, id) }
                note(role, Audio.name(of: Audio.defaultDevice(role)))
            case .wait:
                waiting = true
                note(role, "waiting for \(soonName(role) ?? "a device")")
            case nil:
                let owed = owedFallback.remove(role) != nil
                if owed || managed(role).contains(Audio.defaultDevice(role)) {
                    moveToFallback(role)
                } else {
                    note(role, "left on \(Audio.name(of: Audio.defaultDevice(role)))")
                }
            }
        }
        connectPending = waiting
    }

    private func follow(_ role: Role) {
        switch choice(role) {
        case .device(let id):
            if Audio.defaultDevice(role) != id { write(role, id) }
            note(role, Audio.name(of: Audio.defaultDevice(role)))
        case .wait:
            connectPending = true
        case nil:
            moveToFallback(role)
        }
    }

    private func moveToFallback(_ role: Role) {
        let current = Audio.defaultDevice(role)
        let fallback = Settings.fallback(role)
        var named: AudioObjectID?
        let all = devices()
        if case .device(let uid, _) = fallback { named = all.first { $0.uid == uid }?.id }
        let silent = Set(managed(role).filter { !isReady($0, role) })
        let live = all.filter { Audio.hasStreams($0.id, role.scope) && !silent.contains($0.id) }.map {
            FallbackCandidate(id: $0.id, builtIn: Audio.isBuiltIn($0.id),
                              virtualOrAggregate: Audio.isVirtualOrAggregate($0.id))
        }
        let previous = Settings.previous(role).flatMap { uid in all.first { $0.uid == uid } }?.id
        guard let target = Routing.fallbackTarget(
            fallback, current: current, silent: silent,
            previous: previous, named: named, live: live)
        else {
            if fallback == .none {
                note(role, "staying on \(Audio.name(of: current))")
            }
            return
        }
        write(role, target)
        note(role, Audio.name(of: Audio.defaultDevice(role)))
    }

    // MARK: Lookups

    /// Devices that match the entry and have a stream for the role.
    private func matches(_ pref: Preferred, _ role: Role) -> [AudioDevice] {
        Audio.devices(matching: pref.key, in: devices()).filter { Audio.hasStreams($0.id, role.scope) }
    }

    private func choice(_ role: Role) -> Choice? {
        Routing.choice(Settings.preferred(role), role, matches: { self.matches($0, role) }, states: states)
    }

    private func readiness() -> [String] {
        Role.allCases.map { role in
            Routing.readiness(Settings.preferred(role), role, matches: { self.matches($0, role) }, states: states)
        }
    }

    private func soonName(_ role: Role) -> String? {
        Settings.preferred(role).first {
            Routing.availability($0, role, matches: matches($0, role), states: states) == .soon
        }.map(Audio.label)
    }

    /// Preferred devices that are listed and have a stream for the role, ready or not.
    private func managed(_ role: Role) -> [AudioObjectID] {
        Settings.preferred(role).flatMap { matches($0, role).map(\.id) }
    }

    private func isReady(_ id: AudioObjectID, _ role: Role) -> Bool {
        guard managed(role).contains(id), let device = devices().first(where: { $0.id == id }) else {
            return false
        }
        return Routing.isReady(device, role, states: states)
    }

    private func isSilent(_ id: AudioObjectID, _ role: Role) -> Bool {
        managed(role).contains(id) && !isReady(id, role)
    }

    private func rememberPreferred() {
        let listedNow = Set(devices().map(\.id))
        for role in Role.allCases {
            let live = Set(managed(role))
            let kept = preferredIDs[role, default: []].filter { !listedNow.contains($0) || live.contains($0) }
            preferredIDs[role] = kept.union(live)
        }
    }

    private func note(_ role: Role, _ text: String) {
        guard described[role] != text else { return }
        described[role] = text
        log("route \(role.title) -> \(text)")
    }

    func previousName(_ role: Role, in all: [AudioDevice]) -> String? {
        Settings.previous(role).flatMap { Audio.device(uid: $0, in: all) }.map(Audio.label)
    }
}
