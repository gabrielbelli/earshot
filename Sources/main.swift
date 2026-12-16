// Earshot: headset battery, settings and audio switching in the macOS menu bar.

import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private let headset = Headset()
    private let lark = Lark()
    private var switcher: Switcher!
    /// False until the first reports have had a chance to arrive. Routing before that used to
    /// treat "not heard from yet" as "turned off" and take the sound away.
    private var routeReady = false
    /// Kept, not rebuilt, so its title updates live while the menu is open.
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        Settings.registerDefaults()
        switcher = Switcher()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        headset.onChange = { [weak self] in self?.route() }
        lark.onChange = { [weak self] in self?.route() }
        // The device in use leads in the menu bar, so redraw when a default changes. Never route
        // here: that would undo a hand pick.
        switcher.onDefaultChange = { [weak self] in self?.render() }
        render()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.headset.request()
            self?.lark.request()
        }
        // The first report sets who is actually on. With no dongle there is no report, so settle after 2 s.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.routeReady = true
            self.route()
        }
    }

    private func route() {
        render()
        applyRouting()
    }

    /// Nothing switches during the launch baseline, menu actions included. A setting changed in
    /// that time is already saved and applies when the baseline ends.
    private func applyRouting(force: Bool = false) {
        guard routeReady else { return }
        switcher.apply(DeviceStates(
            larkLinked: lark.micLinked,
            larkKnown: lark.routingKnown,
            headsetOn: headset.isOn,
            headsetKnown: headset.routingKnown
        ), force: force)
    }

    /// One battery shown in the menu bar. The device actually in use is drawn first.
    private struct BarReading {
        var symbol: String
        var label: String
        var text: NSAttributedString
        /// For VoiceOver, e.g. "headset 80%, charging".
        var spoken: String
        var inUse: Bool
    }

    private func render() {
        // The icon stays for as long as Earshot is running. It shows every headset or Lark
        // transmitter that is actually on. "off" is only when a dongle is plugged in and that
        // device itself is not. Setting it each time also undoes a hidden state saved by 1.0.0
        // or left by dragging the icon out of the bar.
        item.isVisible = true
        guard let button = item.button else { return }
        updateHeadsetStatus()
        button.imagePosition = .imageLeading

        var readings = barReadings()
        readings.sort { $0.inUse && !$1.inUse }
        button.appearsDisabled = false

        if readings.isEmpty {
            // A Lark that has not reported yet is not "off".
            let headsetOff = headset.state != .noDongle
            let larkOff = lark.present && lark.linkKnown
            let dongleIn = headsetOff || larkOff
            let symbol = headset.state == .noDongle && lark.present ? "mic.fill" : "headphones"
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.attributedTitle = NSAttributedString(string: dongleIn ? "off" : "")
            button.appearsDisabled = dongleIn
            var spoken: [String] = []
            if headsetOff { spoken.append("headset off") }
            if larkOff { spoken.append("\(lark.menuTitle), no microphone linked") }
            button.setAccessibilityLabel(spoken.isEmpty ? "Earshot" : "Earshot: " + spoken.joined(separator: "; "))
            return
        }

        button.setAccessibilityLabel("Earshot: " + readings.map(\.spoken).joined(separator: "; "))
        if readings.count == 1 {
            button.image = NSImage(systemSymbolName: readings[0].symbol, accessibilityDescription: readings[0].label)
            button.attributedTitle = readings[0].text
            return
        }

        button.image = nil
        let title = NSMutableAttributedString()
        for (index, reading) in readings.enumerated() {
            if index > 0 { title.append(NSAttributedString(string: "  ")) }
            title.append(symbolMark(reading.symbol, reading.label))
            title.append(NSAttributedString(string: " "))
            title.append(reading.text)
        }
        button.attributedTitle = title
    }

    private func barReadings() -> [BarReading] {
        let devices = Audio.allDevices()
        func inUse(_ match: (AudioDevice) -> Bool) -> Bool {
            Role.allCases.contains { role in
                let id = Audio.defaultDevice(role)
                return devices.contains { $0.id == id && match($0) }
            }
        }
        var readings: [BarReading] = []
        if let headset = headsetReading(inUse: inUse(Audio.isHeadset)) { readings.append(headset) }
        if let lark = larkReading(inUse: inUse(Audio.isLark)) { readings.append(lark) }
        return readings
    }

    private func headsetReading(inUse: Bool) -> BarReading? {
        let level: Int
        let charging: Bool
        var spoken: String
        switch headset.state {
        case .onBattery(let value):
            level = value
            charging = false
            spoken = "headset \(value)%"
        case .charging(let value):
            level = value
            charging = true
            spoken = "headset \(value)%, charging"
        case .pluggedIn(let value):
            level = value
            charging = true
            spoken = "headset \(value)%, plugged in"
        case .noDongle, .off:
            return nil
        }
        if headset.micMuted { spoken += ", microphone muted" }
        // Red warns about running out, which cannot happen on the cable.
        let text = NSMutableAttributedString(attributedString: percent(level, warn: !charging))
        if charging {
            let bolt = NSTextAttachment()
            bolt.image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: "charging")
            text.append(NSAttributedString(attachment: bolt))
        }
        return BarReading(symbol: "headphones", label: "Headset", text: text, spoken: spoken, inUse: inUse)
    }

    private func larkReading(inUse: Bool) -> BarReading? {
        let linked = lark.mics.filter(\.linked)
        guard !linked.isEmpty else { return nil }
        let text = NSMutableAttributedString()
        for (index, mic) in linked.enumerated() {
            if index > 0 { text.append(NSAttributedString(string: "·")) }
            text.append(percent(mic.battery, mark: linked.count == 1))
        }
        let spoken = lark.mics.enumerated().filter { $0.element.linked }
            .map { "\(lark.menuTitle) mic \($0.offset + 1) \($0.element.battery)%" }
            .joined(separator: ", ")
        return BarReading(symbol: "mic.fill", label: "Lark", text: text, spoken: spoken, inUse: inUse)
    }

    /// A single battery gets a percent sign. Two sharing one icon stay as `94·88`.
    private func percent(_ level: Int, mark: Bool = true, warn: Bool = true) -> NSAttributedString {
        let text = NSMutableAttributedString(string: mark ? "\(level)%" : "\(level)")
        if warn, level <= lowBattery {
            text.addAttribute(.foregroundColor, value: NSColor.systemRed, range: NSRange(location: 0, length: text.length))
        }
        return text
    }

    private func symbolMark(_ name: String, _ description: String) -> NSAttributedString {
        let attachment = NSTextAttachment()
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: description)?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        attachment.image = image
        if let image {
            let font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .small))
            attachment.bounds = CGRect(
                x: 0, y: (font.capHeight - image.size.height) / 2,
                width: image.size.width, height: image.size.height)
        }
        return NSAttributedString(attachment: attachment)
    }

    private func updateHeadsetStatus() {
        switch headset.state {
        case .noDongle: return  // The status line is not in the menu then.
        case .off: statusLine.title = "Off"
        case .onBattery(let level): statusLine.title = "Battery \(level)%"
        case .charging(let level): statusLine.title = "Battery \(level)%, charging"
        case .pluggedIn(let level): statusLine.title = "Battery \(level)%, plugged in, not charging"
        }
        if headset.micMuted { statusLine.title += " · mic muted" }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        headset.request()
        headset.requestSettings()
        lark.request()
        lark.requestInfo()
        menu.removeAllItems()
        // One device list for every row: each enumeration costs a round trip per device to CoreAudio.
        let devices = Audio.allDevices()
        if headset.state != .noDongle {
            menu.addItem(NSMenuItem.sectionHeader(title: headset.name))
            menu.addItem(statusLine)
            menu.addItem(submenu("Settings", controlsMenu()))
        }
        if lark.present {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            appendLark(to: menu)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        for role in Role.allCases {
            menu.addItem(NSMenuItem(title: "\(role.title): \(Audio.currentName(role, in: devices))", action: nil, keyEquivalent: ""))
        }
        menu.addItem(submenu("Audio switching", switchingMenu(devices)))
        menu.addItem(.separator())
        let login = action("Open at Login", #selector(toggleLogin), nil)
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(action("About Earshot", #selector(showAbout), nil))
        menu.addItem(withTitle: "Quit Earshot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func appendLark(to menu: NSMenu) {
        menu.addItem(NSMenuItem.sectionHeader(title: lark.menuTitle))
        for index in 0..<lark.mics.count {
            menu.addItem(larkMicItem(index))
        }
        var receiver = "Receiver"
        if !lark.receiverVersion.isEmpty { receiver += " · \(lark.receiverVersion)" }
        if !lark.receiverSerial.isEmpty { receiver += " · \(lark.receiverSerial)" }
        menu.addItem(NSMenuItem(title: receiver, action: nil, keyEquivalent: ""))
    }

    private func switchingMenu(_ devices: [AudioDevice]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for role in Role.allCases {
            menu.addItem(NSMenuItem.sectionHeader(title: role.title))
            if role == .alerts {
                let same = action("Same as sound output", #selector(toggleAlertsFollow(_:)), nil)
                same.state = Settings.alertsFollowOutput() ? .on : .off
                menu.addItem(same)
                if Settings.alertsFollowOutput() { continue }
            }
            let preferred = Settings.preferred(role)
            let current = Audio.defaultDevice(role)
            for (index, device) in preferred.enumerated() {
                let matches = Audio.devices(matching: device.key, in: devices)
                    .filter { Audio.hasStreams($0.id, role.scope) }
                // The live name when connected: the saved one can be a placeholder or out of date.
                let name = matches.first.map(Audio.label) ?? Audio.label(device)
                let title = "\(index + 1). \(name)" + unavailableSuffix(matches)
                let entry = submenu(title, preferredItemMenu(role, index, count: preferred.count))
                entry.state = matches.contains { $0.id == current } ? .on : .off
                menu.addItem(entry)
            }
            menu.addItem(submenu("Add a device", addDeviceMenu(role, devices)))
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem.sectionHeader(title: "Switch automatically"))
        for role in Role.allCases {
            let entry = action(role.title, #selector(toggleAutomatic(_:)), role.rawValue)
            entry.state = Settings.switchesAutomatically(role) ? .on : .off
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem.sectionHeader(title: "When no listed device is available"))
        for role in Role.allCases {
            menu.addItem(submenu("\(role.title): \(label(Settings.fallback(role), devices))", fallbackMenu(role, devices)))
        }
        return menu
    }

    /// Shown on a row that is in the list but should not take over yet. `matches` are the
    /// connected devices of that row with a stream for the role.
    private func unavailableSuffix(_ matches: [AudioDevice]) -> String {
        if matches.isEmpty { return " (not connected)" }
        if matches.contains(where: Audio.isLark) {
            if !lark.routingKnown { return "" }
            if !lark.micLinked { return " (not linked)" }
        }
        if matches.contains(where: Audio.isHeadset) {
            if !headset.routingKnown { return "" }
            if !headset.isOn { return " (off)" }
        }
        return ""
    }

    private func preferredItemMenu(_ role: Role, _ index: Int, count: Int) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let up = action("Move up", #selector(movePreferred(_:)), [role.rawValue, "up", String(index)])
        up.isEnabled = index > 0
        let down = action("Move down", #selector(movePreferred(_:)), [role.rawValue, "down", String(index)])
        down.isEnabled = index < count - 1
        menu.addItem(up)
        menu.addItem(down)
        menu.addItem(action("Remove", #selector(removePreferred(_:)), [role.rawValue, String(index)]))
        return menu
    }

    private func addDeviceMenu(_ role: Role, _ all: [AudioDevice]) -> NSMenu {
        let menu = NSMenu()
        let addable = Audio.addableDevices(for: role, in: all)
        guard !addable.isEmpty else {
            menu.addItem(caption("No other devices"))
            return menu
        }
        for device in addable {
            menu.addItem(action(device.name, #selector(addPreferred(_:)), [role.rawValue, device.stored]))
        }
        return menu
    }

    private func fallbackMenu(_ role: Role, _ all: [AudioDevice]) -> NSMenu {
        let menu = NSMenu()
        let current = Settings.fallback(role)
        func add(_ title: String, _ fallback: Fallback) {
            let entry = action(title, #selector(chooseFallback(_:)), [role.rawValue, fallback.stored])
            entry.state = fallback.selects(current) ? .on : .off
            menu.addItem(entry)
        }
        add(Self.dontSwitch, .none)
        add(Self.lastUsed + (switcher.previousName(role, in: all).map { " (\($0))" } ?? ""), .previous)
        menu.addItem(.separator())
        let chosen = Settings.preferred(role)
        let connected = Audio.devices(for: role, in: all)
        let devices = connected.filter { device in
            !chosen.contains { Audio.covers(device, $0) }
        }
        for device in devices {
            add(Audio.label(device), .device(uid: device.uid, name: Audio.label(device)))
        }
        // The saved device, when it is not offered above: it is either in the list or gone.
        if case .device(let uid, let name) = current, !devices.contains(where: { $0.uid == uid }) {
            if let device = connected.first(where: { $0.uid == uid }) ?? Audio.device(uid: uid, in: all) {
                add(Audio.label(device), current)
            } else {
                add("\(name) (not connected)", current)
            }
        }
        return menu
    }

    private func controlsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if !headset.isOn {
            menu.addItem(NSMenuItem.sectionHeader(title: "Headset is off"))
        }
        for (index, control) in controls.enumerated() {
            let current = control.read(headset.readings)
            // An EQ preset made in the phone app is not in our list, so show its name as it is.
            let label = current.flatMap { value in control.options.first { $0.value == value }?.label }
                ?? (control.title == "Equaliser" ? headset.readings.equaliserName : nil)
                ?? "Not available"
            let options = NSMenu()
            options.autoenablesItems = false
            for option in control.options {
                let choice = action(option.label, #selector(chooseControl(_:)), [index, option.value])
                choice.state = option.value == current ? .on : .off
                choice.isEnabled = headset.isOn
                options.addItem(choice)
            }
            menu.addItem(submenu("\(control.title): \(label)", options))
        }
        return menu
    }

    private func larkMicItem(_ index: Int) -> NSMenuItem {
        let mic = lark.mics[index]
        var title = "Mic \(index + 1)"
        if mic.linked {
            title += " · \(mic.battery)%"
            if !mic.version.isEmpty { title += " · \(mic.version)" }
            if !mic.serial.isEmpty { title += " · \(mic.serial)" }
        } else {
            title += " · not linked"
        }
        return NSMenuItem(title: title, action: nil, keyEquivalent: "")
    }

    private static let dontSwitch = "Don’t switch"
    private static let lastUsed = "Last used"

    private func label(_ fallback: Fallback, _ all: [AudioDevice]) -> String {
        switch fallback {
        case .none: Self.dontSwitch
        case .previous: Self.lastUsed
        case .device(let uid, let name): Audio.device(uid: uid, in: all).map(Audio.label) ?? name
        }
    }

    private func caption(_ title: String) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.isEnabled = false
        return entry
    }

    private func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.submenu = menu
        return entry
    }

    private func action(_ title: String, _ selector: Selector, _ value: Any?) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        entry.target = self
        entry.representedObject = value
        return entry
    }

    // MARK: Actions

    /// Sends the pick once. The headset keeps it, like the phone app's settings.
    @objc private func chooseControl(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [Int], pair.count == 2,
              controls.indices.contains(pair[0]), headset.isOn else { return }
        headset.send(commands: controls[pair[0]].commands(pair[1]))
    }

    @objc private func toggleAutomatic(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let role = Role(rawValue: raw) else { return }
        Settings.setSwitchesAutomatically(role, !Settings.switchesAutomatically(role))
        applyRouting(force: true)
    }

    @objc private func chooseFallback(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2,
              let role = Role(rawValue: pair[0]) else { return }
        Settings.setFallback(role, Fallback(stored: pair[1]))
        applyRouting(force: true)
    }

    @objc private func toggleAlertsFollow(_ sender: NSMenuItem) {
        Settings.setAlertsFollowOutput(!Settings.alertsFollowOutput())
        applyRouting(force: true)
    }

    @objc private func addPreferred(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2,
              let role = Role(rawValue: pair[0]), let device = Preferred(stored: pair[1]) else { return }
        var list = Settings.preferred(role)
        guard !list.contains(where: { $0.key.caseInsensitiveCompare(device.key) == .orderedSame }) else { return }
        list.append(device)
        Settings.setPreferred(role, list)
        applyRouting(force: true)
    }

    @objc private func movePreferred(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 3,
              let role = Role(rawValue: pair[0]), let index = Int(pair[2]) else { return }
        var list = Settings.preferred(role)
        let dest = pair[1] == "up" ? index - 1 : index + 1
        guard list.indices.contains(index), list.indices.contains(dest) else { return }
        list.swapAt(index, dest)
        Settings.setPreferred(role, list)
        applyRouting(force: true)
    }

    @objc private func removePreferred(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2,
              let role = Role(rawValue: pair[0]), let index = Int(pair[1]) else { return }
        var list = Settings.preferred(role)
        guard list.indices.contains(index) else { return }
        list.remove(at: index)
        Settings.setPreferred(role, list)
        applyRouting(force: true)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func showAbout() {
        let link = "https://github.com/gabrielbelli/earshot"
        let credits = NSMutableAttributedString(
            string: "Battery, settings and audio switching for your headset. Link and battery for a Hollyland Lark M2.\n\n",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor])
        credits.append(NSAttributedString(string: link, attributes: [.link: link, .font: NSFont.systemFont(ofSize: 11)]))
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
