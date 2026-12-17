// Earshot: headset battery, settings and audio switching in the macOS menu bar.

import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private let headset = Headset()
    private let lark = Lark()
    private var switcher: Switcher!
    private var micMute: MicMute!
    private var model: SettingsModel!
    private var settingsWindow: SettingsWindowController!
    private var panel: PanelController!
    private let menu = NSMenu()
    /// False until the first reports have had a chance to arrive. Routing before that used to
    /// treat "not heard from yet" as "turned off" and take the sound away.
    private var routeReady = false
    private var waitingURLs: [URL] = []
    /// Kept, not rebuilt, so its title updates live while the menu is open.
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        Settings.registerDefaults()
        switcher = Switcher()
        micMute = MicMute()
        model = SettingsModel(headset: headset, lark: lark, switcher: switcher, micMute: micMute)
        model.onRoutingChange = { [weak self] in self?.applyRouting(force: true) }
        settingsWindow = SettingsWindowController(model: model)
        panel = PanelController(model: model, openSettings: { [weak self] in self?.settingsWindow.show() })
        DeviceArt.onChange = { [weak self] in self?.render() }
        micMute.onChange = { [weak self] in self?.model.refreshIfShown() }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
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
            let waiting = self.waitingURLs
            self.waitingURLs = []
            self.open(waiting)
        }
    }

    /// Quitting while Earshot's own mute is on would leave every microphone muted with nothing to
    /// unmute it. Only a quit from Earshot's own menu or panel asks: a log-out or an update must not
    /// wait, and the mute then goes on at the next launch.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard MicMute.backend == .earshot, MicMute.ownEngaged, NSAppleEventManager.shared().currentAppleEvent == nil else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "All microphones are muted"
        alert.informativeText = "If they stay muted, open Earshot again to unmute them."
        alert.addButton(withTitle: "Unmute and Quit")
        alert.addButton(withTitle: "Keep Muted and Quit")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            micMute.set(false)
            return .terminateNow
        case .alertSecondButtonReturn: return .terminateNow
        default: return .terminateCancel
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
        var image: NSImage?
        var text: NSAttributedString
        /// For VoiceOver, e.g. "headset 80%, charging".
        var spoken: String
        var inUse: Bool
    }

    /// A click opens the panel. A right click or Control-click opens the menu.
    @objc private func clicked() {
        guard let button = item.button else { return }
        let event = NSApp.currentEvent
        guard event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true else {
            return panel.toggle(from: button)
        }
        // Attached only for this click: a status item with a menu never sends its action.
        item.menu = menu
        button.performClick(nil)
        item.menu = nil
    }

    private func render() {
        publishBatteries()
        model.refreshIfShown()
        // The icon stays for as long as Earshot is running. It shows every headset or Lark
        // transmitter that is actually on. "off" is only when a dongle is plugged in and that
        // device itself is not. Setting it each time also undoes a hidden state saved by 1.0.0
        // or left by dragging the icon out of the bar.
        item.isVisible = true
        guard let button = item.button else { return }
        updateHeadsetStatus()
        button.imagePosition = .imageLeading

        let devices = Audio.allDevices()
        var readings = barReadings(devices)
        readings.sort { $0.inUse && !$1.inUse }
        button.appearsDisabled = false

        if readings.isEmpty {
            // A Lark that has not reported yet is not "off".
            let headsetOff = headset.state != .noDongle
            let larkOff = lark.present && lark.linkKnown
            let dongleIn = headsetOff || larkOff
            button.image = headset.state == .noDongle && lark.present
                ? barImage(Audio.isLark, "lark", "Lark", devices) : barImage(Audio.isHeadset, "headphones", "Headset", devices)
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
            button.image = readings[0].image
            button.attributedTitle = readings[0].text
            return
        }

        button.image = nil
        let title = NSMutableAttributedString()
        for (index, reading) in readings.enumerated() {
            if index > 0 { title.append(NSAttributedString(string: "  ")) }
            title.append(mark(reading.image))
            title.append(NSAttributedString(string: " "))
            title.append(reading.text)
        }
        button.attributedTitle = title
    }

    /// The picture chosen in Settings for a device, or its automatic one. `fallback` is for a
    /// device CoreAudio does not list.
    private func barImage(_ match: (AudioDevice) -> Bool, _ fallback: String, _ label: String,
                          _ devices: [AudioDevice]) -> NSImage? {
        let choice = devices.first(where: match).map { DeviceArt.shown($0, input: false) } ?? "builtin:" + fallback
        let image: NSImage?
        // A symbol drawn by the system is sharper at this size than the key picture scaled down.
        if choice.hasPrefix("builtin:"), let symbol = DeviceArt.symbol(String(choice.dropFirst(8))) {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
            image?.isTemplate = true
        } else {
            // An imported picture can have been deleted from the folder.
            image = DeviceArt.smallImage(choice) ?? DeviceArt.smallImage("builtin:" + fallback)
        }
        image?.accessibilityDescription = label
        return image
    }

    private func barReadings(_ devices: [AudioDevice]) -> [BarReading] {
        func inUse(_ match: (AudioDevice) -> Bool) -> Bool {
            Role.allCases.contains { role in
                let id = Audio.defaultDevice(role)
                return devices.contains { $0.id == id && match($0) }
            }
        }
        var readings: [BarReading] = []
        if var headset = headsetReading(inUse: inUse(Audio.isHeadset)) {
            headset.image = barImage(Audio.isHeadset, "headphones", "Headset", devices)
            readings.append(headset)
        }
        if var lark = larkReading(inUse: inUse(Audio.isLark)) {
            lark.image = barImage(Audio.isLark, "lark", "Lark", devices)
            readings.append(lark)
        }
        return readings
    }

    /// Batteries for `Earshot --watch` and the Stream Deck plugin, which cannot read the USB
    /// devices themselves while Earshot holds them. Absent when unknown or off.
    private func publishBatteries() {
        var levels: [String: Int] = [:]
        switch headset.state {
        case .onBattery(let value), .charging(let value), .pluggedIn(let value): levels["headset"] = value
        case .noDongle, .off: break
        }
        if let low = lark.mics.filter(\.linked).map(\.battery).min() { levels["lark"] = low }
        if Settings.store.object(forKey: "battery.levels") as? [String: Int] != levels {
            Settings.store.set(levels, forKey: "battery.levels")
        }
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
        return BarReading(text: text, spoken: spoken, inUse: inUse)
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
        return BarReading(text: text, spoken: spoken, inUse: inUse)
    }

    /// A single battery gets a percent sign. Two sharing one icon stay as `94·88`.
    private func percent(_ level: Int, mark: Bool = true, warn: Bool = true) -> NSAttributedString {
        let text = NSMutableAttributedString(string: mark ? "\(level)%" : "\(level)")
        if warn, level <= lowBattery {
            text.addAttribute(.foregroundColor, value: NSColor.systemRed, range: NSRange(location: 0, length: text.length))
        }
        return text
    }

    private func mark(_ image: NSImage?) -> NSAttributedString {
        let attachment = NSTextAttachment()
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
        // Without a dongle the status line is not in the menu.
        if headset.state != .noDongle { statusLine.title = headset.statusText }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        model.requestAll()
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
        let mute = action("Mute All Microphones", #selector(toggleMute), nil)
        let live = MicMute.live
        mute.state = MicMute.engaged ? (live.isEmpty ? .on : .mixed) : .off
        if !live.isEmpty { mute.title += " (still live: \(live.joined(separator: ", ")))" }
        menu.addItem(mute)
        menu.addItem(submenu("Mute With: \(MicMute.backend.title)", muteBackendMenu()))
        menu.addItem(.separator())
        let settings = action("Settings…", #selector(showSettings), nil)
        settings.keyEquivalent = ","
        menu.addItem(settings)
        let login = action("Open at Login", #selector(toggleLogin), nil)
        login.state = model.openAtLogin ? .on : .off
        menu.addItem(login)
        menu.addItem(action("About Earshot", #selector(showAbout), nil))
        menu.addItem(withTitle: "Quit Earshot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func appendLark(to menu: NSMenu) {
        menu.addItem(NSMenuItem.sectionHeader(title: lark.menuTitle))
        for index in 0..<lark.mics.count {
            menu.addItem(larkMicItem(index))
        }
        let receiver = ["Receiver", lark.receiverText].filter { !$0.isEmpty }.joined(separator: " · ")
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
            let rows = model.rows(role, devices)
            for (index, row) in rows.enumerated() {
                let title = "\(index + 1). \(row.name)" + (row.unavailable.map { " (\($0))" } ?? "")
                let entry = submenu(title, preferredItemMenu(role, row.key, index, count: rows.count))
                entry.state = row.inUse ? .on : .off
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

    private func preferredItemMenu(_ role: Role, _ key: String, _ index: Int, count: Int) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let up = action("Move up", #selector(movePreferred(_:)), [role.rawValue, key, String(index - 1)])
        up.isEnabled = index > 0
        let down = action("Move down", #selector(movePreferred(_:)), [role.rawValue, key, String(index + 1)])
        down.isEnabled = index < count - 1
        menu.addItem(up)
        menu.addItem(down)
        menu.addItem(action("Remove", #selector(removePreferred(_:)), [role.rawValue, key]))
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
        for (index, option) in model.fallbacks(role, all).enumerated() {
            if index == 2 { menu.addItem(.separator()) }
            let entry = action(option.title, #selector(chooseFallback(_:)), [role.rawValue, option.fallback.stored])
            entry.state = option.fallback.selects(current) ? .on : .off
            menu.addItem(entry)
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
        NSMenuItem(title: "Mic \(index + 1) · \(lark.micText(index))", action: nil, keyEquivalent: "")
    }

    private func label(_ fallback: Fallback, _ all: [AudioDevice]) -> String {
        switch fallback {
        case .none: Fallback.dontSwitch
        case .previous: Fallback.lastUsed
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

    @objc private func chooseControl(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [Int], pair.count == 2 else { return }
        model.setControl(pair[0], pair[1])
    }

    @objc private func toggleAutomatic(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let role = Role(rawValue: raw) else { return }
        model.setAutomatic(role, !Settings.switchesAutomatically(role))
    }

    @objc private func chooseFallback(_ sender: NSMenuItem) {
        guard let (role, value) = rolePick(sender) else { return }
        model.setFallback(role, Fallback(stored: value))
    }

    @objc private func toggleAlertsFollow(_ sender: NSMenuItem) {
        model.setAlertsFollowOutput(!Settings.alertsFollowOutput())
    }

    @objc private func addPreferred(_ sender: NSMenuItem) {
        guard let (role, value) = rolePick(sender), let device = Preferred(stored: value) else { return }
        model.add(device, to: role)
    }

    @objc private func movePreferred(_ sender: NSMenuItem) {
        guard let (role, key) = rolePick(sender),
              let index = (sender.representedObject as? [String])?.last.flatMap(Int.init) else { return }
        model.move(key: key, in: role, to: index)
    }

    @objc private func removePreferred(_ sender: NSMenuItem) {
        guard let (role, key) = rolePick(sender) else { return }
        model.remove(key: key, from: role)
    }

    /// The role and the value a menu item carries.
    private func rolePick(_ sender: NSMenuItem) -> (Role, String)? {
        guard let parts = sender.representedObject as? [String], parts.count >= 2,
              let role = Role(rawValue: parts[0]) else { return nil }
        return (role, parts[1])
    }

    private func muteBackendMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for backend in MuteBackend.allCases {
            let installed = backend != .vorssaint || Vorssaint.installed
            let entry = action(backend.title + (installed ? "" : " (not installed)"),
                               #selector(chooseMuteBackend(_:)), backend.rawValue)
            entry.state = MicMute.backend == backend ? .on : .off
            entry.isEnabled = installed && (!MicMute.engaged || entry.state == .on)
            menu.addItem(entry)
        }
        return menu
    }

    @objc private func toggleMute() { micMute.toggle() }

    @objc private func showSettings() { settingsWindow.show() }

    @objc private func chooseMuteBackend(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let backend = MuteBackend(rawValue: raw) else { return }
        model.setBackend(backend)
    }

    /// earshot://panel, earshot://settings, earshot://mute/toggle, earshot://mute/on, earshot://mute/off,
    /// earshot://pick?role=output&uid=<device UID> (role: output, alerts or input).
    /// A link that starts Earshot arrives before anything is set up, and a pick in the first two
    /// seconds would be undone by the first route, so early links wait.
    func application(_ application: NSApplication, open urls: [URL]) {
        if routeReady { open(urls) } else { waitingURLs += urls }
    }

    private func open(_ urls: [URL]) {
        for url in urls where url.scheme == "earshot" {
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let query = Dictionary((parts?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { a, _ in a }
            switch (url.host ?? "", url.path) {
            case ("mute", "/toggle"): micMute.toggle()
            case ("mute", "/on"): micMute.set(true)
            case ("mute", "/off"): micMute.set(false)
            case ("settings", let page): settingsWindow.show(page: page.isEmpty ? nil : String(page.dropFirst()))
            case ("panel", _): if let button = item.button { panel.show(from: button) }
            case ("snapshot", let name) where Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String == "dev":
                snapshot(String(name.dropFirst()))
            case ("pick", _):
                guard let role = Role(rawValue: query["role"] ?? ""), let uid = query["uid"] else { break }
                switcher.pick(role, uid: uid)
            default:
                log("unknown URL \(url.absoluteString)")
            }
        }
    }

    @objc private func toggleLogin() {
        model.setOpenAtLogin(!model.openAtLogin)
    }

    /// Development builds only: puts the panel or a Settings page in a window behind the wallpaper
    /// for five seconds, so it can be captured without taking the focus or covering anything.
    private func snapshot(_ name: String) {
        guard let window = name == "panel" ? panel.snapshotWindow() : settingsWindow.snapshotWindow(page: name) else { return }
        model.setShown("snapshot", true)
        // Under the wallpaper: a window cannot be moved completely off the screens.
        window.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            window.close()
            self?.model.setShown("snapshot", false)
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

if CommandLine.arguments.contains("--watch") { StateWatch.run() }
// Development: renders every built-in picture and prints "<id> <path>" lines.
if CommandLine.arguments.contains("--render-art") {
    for art in DeviceArt.builtIn { print(art.id, DeviceArt.builtInPicture(art.id)?.path ?? "-") }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
