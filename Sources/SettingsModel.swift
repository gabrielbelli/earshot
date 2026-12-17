// What the menu and the Settings window both show and change. Every setting is written here, so
// the two cannot behave differently.

import AppKit
import ServiceManagement

// MARK: - Edits of the saved lists

extension Settings {
    /// Adds a device at the end of a role's list. False when it is already there.
    @discardableResult
    static func add(_ device: Preferred, to role: Role) -> Bool {
        var list = preferred(role)
        guard !list.contains(where: { $0.key.caseInsensitiveCompare(device.key) == .orderedSame }) else { return false }
        list.append(device)
        setPreferred(role, list)
        return true
    }

    @discardableResult
    static func remove(key: String, from role: Role) -> Bool {
        let list = preferred(role)
        let kept = list.filter { $0.key != key }
        guard kept.count != list.count else { return false }
        setPreferred(role, kept)
        return true
    }

    /// Moves one entry. `index` is its position after the move.
    @discardableResult
    static func move(key: String, in role: Role, to index: Int) -> Bool {
        var list = preferred(role)
        guard let from = list.firstIndex(where: { $0.key == key }), list.indices.contains(index), from != index else { return false }
        list.insert(list.remove(at: from), at: index)
        setPreferred(role, list)
        return true
    }
}

// MARK: - Shared wording

extension Headset {
    /// "Battery 80%, charging · mic muted", or "Off".
    var statusText: String {
        var text: String
        switch state {
        case .noDongle: return "Not connected"
        case .off: text = "Off"
        case .onBattery(let level): text = "Battery \(level)%"
        case .charging(let level): text = "Battery \(level)%, charging"
        case .pluggedIn(let level): text = "Battery \(level)%, plugged in, not charging"
        }
        if micMuted { text += " · mic muted" }
        return text
    }
}

extension Headset {
    /// The battery level and the rest of the status, for the panel, which shows the level apart.
    var levelAndNote: (Int?, String) {
        let level: Int?
        var note: String
        switch state {
        case .noDongle: (level, note) = (nil, "Not connected")
        case .off: (level, note) = (nil, "Off")
        case .onBattery(let value): (level, note) = (value, "On battery")
        case .charging(let value): (level, note) = (value, "Charging")
        case .pluggedIn(let value): (level, note) = (value, "Plugged in, not charging")
        }
        if isOn, readings.bluetoothOn == true { note += " · Bluetooth on" }
        if micMuted { note += " · mic muted" }
        return (level, note)
    }
}

extension Lark {
    /// "88% · 1.0.2.3 · serial", or "not linked".
    func micText(_ index: Int) -> String {
        let mic = mics[index]
        guard mic.linked else { return "not linked" }
        return (["\(mic.battery)%", mic.version, mic.serial]).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Firmware and serial of the receiver; empty until it has answered.
    var receiverText: String {
        [receiverVersion, receiverSerial].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension Fallback {
    static let dontSwitch = "Don’t switch"
    static let lastUsed = "Last used"

    /// Identifies the option. A device counts by UID only, like `selects`.
    var id: String {
        if case .device(let uid, _) = self { return "device\t\(uid)" }
        return stored
    }
}

struct FallbackOption: Equatable {
    var title: String
    var fallback: Fallback
}

// MARK: - The model

final class SettingsModel: ObservableObject {
    struct Row: Identifiable, Equatable {
        var key: String
        var name: String
        /// Why the device cannot take the role now: "not connected", "not linked" or "off".
        var unavailable: String?
        var inUse: Bool
        /// "builtin:<id>" or "file:<name>", see `DeviceArt`.
        var art: String
        var id: String { key }
    }

    /// A connected device that can take a role, as the panel shows it.
    struct Source: Identifiable, Equatable {
        var uid: String
        var name: String
        var art: String
        var battery: Int?
        var unavailable: String?
        var inUse: Bool
        var id: String { uid }

        /// "Sam's AirPods Pro" as "AirPods Pro": a tile has room for the part that differs.
        var shortName: String {
            guard let owner = name.range(of: "^\\S+[’']s\\s+(?=\\S)", options: .regularExpression) else { return name }
            return String(name[owner.upperBound...])
        }
    }

    struct RoleState: Equatable {
        var automatic = true
        var current = ""
        var rows: [Row] = []
        var addable: [Preferred] = []
        var fallback = Fallback.previous
        var fallbacks: [FallbackOption] = []
    }

    struct State: Equatable {
        var roles: [Role: RoleState] = [:]
        /// Sound output and microphone.
        var sources: [Role: [Source]] = [:]
        var alertsFollowOutput = true
        /// Nil without a dongle.
        var headset: String?
        var headsetStatus = ""
        var headsetArt = ""
        /// Nil while the headset is off.
        var headsetBattery: Int?
        /// "Charging · mic muted": the status without the level.
        var headsetNote = ""
        var headsetOn = false
        /// One per entry of `controls`.
        var values: [Int?] = []
        var equaliserName: String?
        /// Nil without a receiver.
        var lark: String?
        var larkArt = ""
        var larkMics: [String] = []
        /// One per transmitter, nil when it is not linked.
        var larkBatteries: [Int?] = []
        var larkReceiver = ""
        var muted = false
        /// Microphones still live while the mute is on.
        var stillLive: [String] = []
        var backend = MuteBackend.earshot
        /// "⌃⌥⌘M", nil when it is off in Vorssaint. Read only while Vorssaint is the backend.
        var vorssaintShortcut: String?
    }

    @Published private(set) var state = State()
    @Published private(set) var openAtLogin = false

    /// A switching setting changed, so the roles have to be routed again.
    var onRoutingChange: () -> Void = {}

    private let headset: Headset
    private let lark: Lark
    private let switcher: Switcher
    private let micMute: MicMute
    /// Picks sent to the headset and not read back yet, so a picker does not jump back meanwhile.
    private var pending: [Int: (value: Int, until: Date)] = [:]

    init(headset: Headset, lark: Lark, switcher: Switcher, micMute: MicMute) {
        self.headset = headset
        self.lark = lark
        self.switcher = switcher
        self.micMute = micMute
    }

    // MARK: Reading

    /// Publishes only a real change, so an open picker or a drag is not disturbed.
    func refresh() {
        let devices = Audio.allDevices()
        var next = State()
        for role in Role.allCases { next.roles[role] = roleState(role, devices) }
        for role in [Role.output, .input] { next.sources[role] = sources(role, devices) }
        next.alertsFollowOutput = Settings.alertsFollowOutput()
        if headset.state != .noDongle {
            next.headset = headset.name
            next.headsetStatus = headset.statusText
            next.headsetOn = headset.isOn
            next.headsetArt = devices.first(where: Audio.isHeadset).map { DeviceArt.shown($0, input: false) } ?? "builtin:headset"
            (next.headsetBattery, next.headsetNote) = headset.levelAndNote
            next.values = controls.indices.map(value)
            next.equaliserName = headset.readings.equaliserName
        }
        if lark.present {
            next.lark = lark.menuTitle
            next.larkMics = lark.mics.indices.map(lark.micText)
            next.larkArt = devices.first(where: Audio.isLark).map { DeviceArt.shown($0, input: true) } ?? "builtin:lark"
            next.larkBatteries = lark.mics.map { $0.linked ? $0.battery : nil }
            next.larkReceiver = lark.receiverText
        }
        next.muted = MicMute.engaged
        // Not in the first second of a mute: the devices are still changing.
        if next.muted {
            let since = mutedSince ?? Date()
            mutedSince = since
            if Date().timeIntervalSince(since) > 0.9 { next.stillLive = MicMute.live }
        } else {
            mutedSince = nil
        }
        next.backend = MicMute.backend
        if next.backend == .vorssaint { next.vorssaintShortcut = Vorssaint.shortcut?.title }
        if next != state { state = next }
    }

    private var mutedSince: Date?
    private var shown: Set<String> = []
    private var timer: Timer?

    /// The Settings window or the panel opened or closed. Live values are read only while one is
    /// open. The default run loop mode pauses the timer during a drag and in a pop-up menu.
    func setShown(_ view: String, _ on: Bool) {
        if on { shown.insert(view) } else { shown.remove(view) }
        timer?.invalidate()
        timer = shown.isEmpty ? nil : Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        if on { refresh() }
    }

    func refreshIfShown() {
        if !shown.isEmpty { refresh() }
    }

    /// Asks the devices for fresh values and reads the login item, when a window or menu opens.
    func requestAll() {
        headset.request()
        headset.requestSettings()
        lark.request()
        lark.requestInfo()
        refreshLogin()
    }

    func refreshLogin() {
        let on = SMAppService.mainApp.status == .enabled
        if on != openAtLogin { openAtLogin = on }
    }

    private func roleState(_ role: Role, _ devices: [AudioDevice]) -> RoleState {
        RoleState(automatic: Settings.switchesAutomatically(role), current: Audio.currentName(role, in: devices),
                  rows: rows(role, devices), addable: Audio.addableDevices(for: role, in: devices),
                  fallback: Settings.fallback(role), fallbacks: fallbacks(role, devices))
    }

    /// Every connected device for the role: those in its list first, in that order, then by name.
    private func sources(_ role: Role, _ all: [AudioDevice]) -> [Source] {
        let current = Audio.defaultDevice(role)
        let list = Settings.preferred(role)
        let ranked = Audio.devices(for: role, in: all).map { device in
            (device: device, rank: list.firstIndex { Audio.covers(device, $0) } ?? list.count)
        }
        return ranked.sorted { a, b in
            a.rank != b.rank ? a.rank < b.rank
                : Audio.label(a.device).localizedStandardCompare(Audio.label(b.device)) == .orderedAscending
        }.map { device, _ in
            Source(uid: device.uid, name: Audio.label(device), art: DeviceArt.shown(device, input: role == .input),
                   battery: StateWatch.battery(device), unavailable: unavailable([device]), inUse: device.id == current)
        }
    }

    func rows(_ role: Role, _ devices: [AudioDevice]) -> [Row] {
        let current = Audio.defaultDevice(role)
        return Settings.preferred(role).map { pref in
            let matches = Audio.devices(matching: pref.key, in: devices).filter { Audio.hasStreams($0.id, role.scope) }
            let input = role == .input
            let art = matches.first.map { DeviceArt.shown($0, input: input) }
                ?? DeviceArt.choice(for: pref.key)
                ?? "builtin:" + DeviceArt.automatic(name: pref.name, modelUID: pref.key, transport: nil, lark: pref.isLark, headset: pref.isHeadset, input: input)
            // The live name when connected: the saved one can be a placeholder or out of date.
            return Row(key: pref.key, name: matches.first.map(Audio.label) ?? Audio.label(pref),
                       unavailable: unavailable(matches), inUse: matches.contains { $0.id == current }, art: art)
        }
    }

    /// Why a listed device should not take over yet. `matches` are its connected devices with a
    /// stream for the role. Nil also while a device has not reported.
    private func unavailable(_ matches: [AudioDevice]) -> String? {
        if matches.isEmpty { return "not connected" }
        if matches.contains(where: Audio.isLark) {
            return lark.routingKnown && !lark.micLinked ? "not linked" : nil
        }
        if matches.contains(where: Audio.isHeadset) {
            return headset.routingKnown && !headset.isOn ? "off" : nil
        }
        return nil
    }

    /// "Don't switch" and "Last used", then the devices that are not in the role's list.
    func fallbacks(_ role: Role, _ all: [AudioDevice]) -> [FallbackOption] {
        var options = [
            FallbackOption(title: Fallback.dontSwitch, fallback: .none),
            FallbackOption(title: Fallback.lastUsed + (switcher.previousName(role, in: all).map { " (\($0))" } ?? ""), fallback: .previous),
        ]
        let chosen = Settings.preferred(role)
        let connected = Audio.devices(for: role, in: all)
        let devices = connected.filter { device in !chosen.contains { Audio.covers(device, $0) } }
        options += devices.map { FallbackOption(title: Audio.label($0), fallback: .device(uid: $0.uid, name: Audio.label($0))) }
        // The saved device, when it is not offered above: it is either in the list or gone.
        let current = Settings.fallback(role)
        if case .device(let uid, let name) = current, !devices.contains(where: { $0.uid == uid }) {
            let device = connected.first { $0.uid == uid } ?? Audio.device(uid: uid, in: all)
            options.append(FallbackOption(title: device.map(Audio.label) ?? "\(name) (not connected)", fallback: current))
        }
        return options
    }

    /// The headset's value, or the pick just sent until the headset reports it.
    private func value(_ index: Int) -> Int? {
        let read = controls[index].read(headset.readings)
        guard let sent = pending[index] else { return read }
        if read == sent.value || Date() > sent.until {
            pending[index] = nil
            return read
        }
        return sent.value
    }

    // MARK: Changing

    /// Switches now. The device is kept like a pick made in macOS.
    func pick(_ role: Role, uid: String) {
        switcher.pick(role, uid: uid)
        refresh()
    }

    private func routingChanged() {
        onRoutingChange()
        refresh()
    }

    func setAutomatic(_ role: Role, _ on: Bool) {
        Settings.setSwitchesAutomatically(role, on)
        routingChanged()
    }

    func setFallback(_ role: Role, _ fallback: Fallback) {
        Settings.setFallback(role, fallback)
        routingChanged()
    }

    func setAlertsFollowOutput(_ on: Bool) {
        Settings.setAlertsFollowOutput(on)
        routingChanged()
    }

    func add(_ device: Preferred, to role: Role) {
        if Settings.add(device, to: role) { routingChanged() }
    }

    func remove(key: String, from role: Role) {
        if Settings.remove(key: key, from: role) { routingChanged() }
    }

    func move(key: String, in role: Role, to index: Int) {
        if Settings.move(key: key, in: role, to: index) { routingChanged() }
    }

    /// Sends the pick once. The headset keeps it, like the phone app's settings.
    func setControl(_ index: Int, _ value: Int) {
        guard controls.indices.contains(index), headset.isOn else { return }
        pending[index] = (value, Date().addingTimeInterval(8))
        headset.send(commands: controls[index].commands(value))
        refresh()
    }

    func setMuted(_ on: Bool) {
        micMute.set(on)
        refresh()
    }

    func setBackend(_ backend: MuteBackend) {
        guard backend != .vorssaint || Vorssaint.installed else { return }
        micMute.setBackend(backend)
        refresh()
    }

    func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSAlert(error: error).runModal()
        }
        refreshLogin()
    }
}
