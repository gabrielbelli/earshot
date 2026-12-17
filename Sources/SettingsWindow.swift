// Earshot's Settings window: general options, audio switching, the headset, device icons and the
// Stream Deck plugin. What it shows and changes goes through `SettingsModel`, like the menu.

import AppKit
import CoreAudio
import SwiftUI
import UniformTypeIdentifiers

/// The pages in the sidebar. The raw value is the name used by earshot://settings/<name>.
private enum SettingsPage: String {
    case headset, lark, output, input, alerts, general, icons, streamdeck

    static let audio: [SettingsPage] = [.output, .input, .alerts]
    static let app: [SettingsPage] = [.general, .icons, .streamdeck]

    var title: String {
        switch self {
        case .headset: "Headset"
        case .lark: larkDisplayName
        case .output: "Sound Output"
        case .input: "Microphone"
        case .alerts: "Sound Effects"
        case .general: "General"
        case .icons: "Device Icons"
        case .streamdeck: "Stream Deck"
        }
    }

    var symbol: String {
        switch self {
        case .headset: "headphones"
        case .lark, .input: "mic.fill"
        case .output: "speaker.wave.2.fill"
        case .alerts: "bell.fill"
        case .general: "gearshape.fill"
        case .icons: "photo.fill"
        case .streamdeck: "square.grid.3x3.fill"
        }
    }

    var colour: Color {
        switch self {
        case .headset, .lark: .black
        case .output: .pink
        case .input: .orange
        case .alerts: .red
        case .general: .gray
        case .icons: .blue
        case .streamdeck: .indigo
        }
    }
}

/// The page shown, so a link can open a given one.
private final class SettingsNavigation: ObservableObject {
    @Published var page = SettingsPage.headset
}

final class SettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private let model: SettingsModel
    private let navigation = SettingsNavigation()
    private var window: NSWindow?

    init(model: SettingsModel) {
        self.model = model
    }

    /// `page`: headset, lark, output, input, alerts, general, icons or streamdeck.
    func show(page name: String? = nil) {
        model.requestAll()
        model.setShown("settings", true)
        if let page = name.flatMap(SettingsPage.init(rawValue:)) { navigation.page = page }
        let window = window ?? makeWindow(navigation)
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// AppKit's split view rather than NavigationSplitView: on macOS 26 and later its sidebar is the
    /// floating Liquid Glass one, and the window title is set here.
    private func makeWindow(_ navigation: SettingsNavigation) -> NSWindow {
        weak var made: NSWindow?
        let sidebar = NSSplitViewItem(sidebarWithViewController:
            NSHostingController(rootView: SettingsSidebar(model: model, navigation: navigation)))
        sidebar.canCollapse = false
        sidebar.minimumThickness = 220
        sidebar.maximumThickness = 280
        let page = NSHostingController(rootView: SettingsDetail(model: model, navigation: navigation) { title in
            // Later: the first title arrives while the window is being made.
            DispatchQueue.main.async { made?.title = title }
        })
        // The window decides the size, not the page shown.
        page.sizingOptions = []
        let detail = NSSplitViewItem(viewController: page)
        detail.minimumThickness = 480
        let split = NSSplitViewController()
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(detail)

        let window = NSWindow(contentViewController: split)
        made = window
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let toolbar = NSToolbar(identifier: "settings")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width: 720, height: 460)
        window.setContentSize(NSSize(width: 780, height: 600))
        window.center()
        return window
    }

    /// Development: a page in a window of its own, for a snapshot.
    func snapshotWindow(page name: String) -> NSWindow? {
        guard let page = SettingsPage(rawValue: name) else { return nil }
        let navigation = SettingsNavigation()
        navigation.page = page
        let window = makeWindow(navigation)
        window.delegate = nil
        return window
    }

    /// Only the separator that puts the title over the page instead of over the sidebar.
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.sidebarTrackingSeparator] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.sidebarTrackingSeparator] }

    func windowWillClose(_ notification: Notification) {
        model.setShown("settings", false)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // The login item can also be changed in System Settings.
        model.refreshLogin()
    }
}

private struct SettingsDetail: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var navigation: SettingsNavigation
    var onTitle: (String) -> Void

    var body: some View {
        page
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: title, initial: true) { onTitle(title) }
    }

    private var title: String {
        switch navigation.page {
        case .headset: model.state.headset ?? navigation.page.title
        case .lark: model.state.lark ?? navigation.page.title
        default: navigation.page.title
        }
    }

    @ViewBuilder private var page: some View {
        switch navigation.page {
        case .headset: HeadsetPane(model: model)
        case .lark: LarkPane(model: model)
        // Its own identity for each role, so a selected row does not carry over.
        case .output: AudioPane(model: model, role: .output).id(Role.output)
        case .input: AudioPane(model: model, role: .input).id(Role.input)
        case .alerts: AudioPane(model: model, role: .alerts).id(Role.alerts)
        case .general: GeneralPane(model: model)
        case .icons: IconsPane()
        case .streamdeck: StreamDeckPane()
        }
    }

}

private struct SettingsSidebar: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        List(selection: Binding<SettingsPage?> { navigation.page } set: { if let page = $0 { navigation.page = page } }) {
            Section("Devices") {
                device(.headset, model.state.headset, model.state.headsetArt,
                       model.state.headsetBattery.map { "\($0)%" } ?? (model.state.headset == nil ? "Not connected" : "Off"))
                if model.state.lark != nil || navigation.page == .lark {
                    device(.lark, model.state.lark, model.state.larkArt, larkNote)
                }
            }
            Section("Audio") { ForEach(SettingsPage.audio, id: \.self) { row($0) } }
            Section("Earshot") { ForEach(SettingsPage.app, id: \.self) { row($0) } }
        }
        .listStyle(.sidebar)
    }

    private var larkNote: String {
        guard model.state.lark != nil else { return "Not connected" }
        let levels = model.state.larkBatteries.compactMap { $0 }
        return levels.isEmpty ? "Not linked" : levels.map { "\($0)%" }.joined(separator: " · ")
    }

    private func row(_ page: SettingsPage) -> some View {
        Label {
            Text(page.title)
        } icon: {
            Image(systemName: page.symbol)
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(page.colour.gradient))
        }
        .tag(page)
    }

    private func device(_ page: SettingsPage, _ name: String?, _ art: String, _ note: String) -> some View {
        HStack(spacing: 8) {
            DevicePicture(choice: name == nil ? "builtin:" + (page == .lark ? "lark" : "headset") : art, side: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text(name ?? page.title).lineLimit(1)
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .tag(page)
    }
}

// MARK: General

private struct GeneralPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding { model.openAtLogin } set: { model.setOpenAtLogin($0) })
            }
            Section {
                Toggle("Mute all microphones", isOn: Binding { model.state.muted } set: { model.setMuted($0) })
                if !model.state.stillLive.isEmpty {
                    LabeledContent("Still live", value: model.state.stillLive.joined(separator: ", ")).foregroundStyle(.orange)
                }
                Picker("Mute with", selection: Binding { model.state.backend } set: { model.setBackend($0) }) {
                    ForEach(MuteBackend.allCases, id: \.self) { backend in
                        Text(backend == .vorssaint && !Vorssaint.installed ? "Vorssaint (not installed)" : backend.title)
                            .tag(backend)
                    }
                }
                // See `MicMute.setBackend`.
                .disabled(model.state.muted)
                if model.state.backend == .vorssaint {
                    LabeledContent("Vorssaint shortcut", value: model.state.vorssaintShortcut ?? "Off. Turn it on in Vorssaint.")
                }
            } header: {
                Text("Microphone mute")
            } footer: {
                Text("Earshot mutes every microphone with a mute or volume control and puts each one back when the mute ends. It can be changed while the mute is off. An iPhone used through Continuity has no control and is left out. Vorssaint uses its own Mic Mute, through the shortcut set in Vorssaint.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                LabeledContent("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")") {
                    Link("Earshot on GitHub", destination: URL(string: "https://github.com/gabrielbelli/earshot")!)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Audio

private struct AudioPane: View {
    @ObservedObject var model: SettingsModel
    let role: Role
    @State private var selected: String?

    private var shown: SettingsModel.RoleState { model.state.roles[role] ?? .init() }
    private var follows: Bool { role == .alerts && model.state.alertsFollowOutput }

    var body: some View {
        Form {
            Section {
                LabeledContent("In use now", value: shown.current)
                Toggle("Switch automatically", isOn: Binding { shown.automatic } set: { model.setAutomatic(role, $0) })
                if role == .alerts {
                    Toggle("Use the sound output list",
                           isOn: Binding { model.state.alertsFollowOutput } set: { model.setAlertsFollowOutput($0) })
                }
            }
            if !follows {
                Section {
                    deviceList
                } header: {
                    Text("Preferred devices")
                } footer: {
                    Text("The first device in the list that is ready is used. Drag to change the order.")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Section {
                Picker("When no listed device is available", selection: Binding { shown.fallback.id } set: { id in
                    if let option = shown.fallbacks.first(where: { $0.fallback.id == id }) { model.setFallback(role, option.fallback) }
                }) {
                    ForEach(shown.fallbacks, id: \.fallback.id) { Text($0.title).tag($0.fallback.id) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var deviceList: some View {
        VStack(spacing: 0) {
            List(selection: $selected) {
                ForEach(Array(shown.rows.enumerated()), id: \.element.id) { index, row in
                    deviceRow(index, row)
                }
                .onMove { from, to in
                    guard let first = from.first, shown.rows.indices.contains(first) else { return }
                    // SwiftUI gives the gap dropped into; the model wants the final position.
                    move(shown.rows[first].key, to: to > first ? to - 1 : to)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            // The form scrolls, so the list is as tall as its rows.
            .frame(height: CGFloat(max(shown.rows.count, 1)) * 42 + 4)
            .onDeleteCommand { removeSelected() }
            .overlay {
                if shown.rows.isEmpty { Text("No devices in the list").foregroundStyle(.secondary) }
            }
            Divider()
            HStack(spacing: 2) {
                Menu {
                    if shown.addable.isEmpty { Text("No other devices") }
                    ForEach(shown.addable, id: \.key) { device in
                        Button(device.name) { model.add(device, to: role) }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 26)
                .help("Add a connected device")
                .accessibilityLabel("Add a device")
                Button { removeSelected() } label: { Image(systemName: "minus").frame(width: 22, height: 18).contentShape(Rectangle()) }
                    .buttonStyle(.borderless)
                    .disabled(selected == nil)
                    .help("Remove the selected device")
                    .accessibilityLabel("Remove the selected device")
                Spacer()
            }
            .padding(.top, 6)
        }
    }

    private func deviceRow(_ index: Int, _ row: SettingsModel.Row) -> some View {
        HStack(spacing: 10) {
            Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 16, alignment: .trailing)
            DevicePicture(choice: row.art, side: 28)
            Text(row.name).lineLimit(1)
            Spacer()
            if row.inUse {
                Text("In use").foregroundStyle(.tint)
            } else if let why = row.unavailable {
                Text(why.prefix(1).uppercased() + why.dropFirst()).foregroundStyle(.secondary)
            }
        }
        .frame(height: 34)
        .contextMenu {
            Button("Move Up") { move(row.key, to: index - 1) }.disabled(index == 0)
            Button("Move Down") { move(row.key, to: index + 1) }.disabled(index == shown.rows.count - 1)
            Divider()
            Button("Remove") { model.remove(key: row.key, from: role) }
        }
    }

    private func move(_ key: String, to index: Int) { model.move(key: key, in: role, to: index) }

    private func removeSelected() {
        guard let key = selected else { return }
        selected = nil
        model.remove(key: key, from: role)
    }
}

// MARK: Headset

private struct HeadsetPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        if model.state.headset == nil {
            ContentUnavailableView("No headset connected", systemImage: "headphones",
                                   description: Text("Plug in the USB receiver of an Arctis Nova 7P."))
        } else {
            Form { settings }.formStyle(.grouped)
        }
    }

    private var settings: some View {
        Section {
            LabeledContent("Status", value: model.state.headsetStatus)
            ForEach(controls.indices, id: \.self) { HeadsetControl(model: model, index: $0) }
                .disabled(!model.state.headsetOn)
        } footer: {
            if !model.state.headsetOn {
                Text("Turn the headset on to change its settings.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

}

// MARK: Lark

private struct LarkPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        if model.state.lark == nil {
            ContentUnavailableView("No receiver connected", systemImage: "mic",
                                   description: Text("Plug in the USB receiver of a Lark M2."))
        } else {
            Form {
                Section("Transmitters") {
                    ForEach(Array(model.state.larkMics.enumerated()), id: \.offset) { index, text in
                        LabeledContent("Mic \(index + 1)", value: text.prefix(1).uppercased() + text.dropFirst())
                    }
                }
                Section("Receiver") {
                    LabeledContent("Firmware and serial", value: model.state.larkReceiver.isEmpty ? "Not read yet" : model.state.larkReceiver)
                }
            }
            .formStyle(.grouped)
        }
    }
}

// MARK: Device icons

/// One device as the icons pane lists it: one row for the input and output of the same device.
private struct IconDevice: Identifiable, Hashable {
    var id: String // DeviceArt.key
    var name: String
    var automatic: String
}

private func iconDevices() -> [IconDevice] {
    var seen: [String: IconDevice] = [:]
    var order: [String] = []
    for device in Audio.allDevices() {
        let input = Audio.hasStreams(device.id, kAudioObjectPropertyScopeInput)
        let output = Audio.hasStreams(device.id, kAudioObjectPropertyScopeOutput)
        guard input || output else { continue }
        let key = DeviceArt.key(device)
        if seen[key] == nil {
            seen[key] = IconDevice(id: key, name: Audio.label(device), automatic: DeviceArt.automatic(device, input: !output))
            order.append(key)
        }
    }
    return order.compactMap { seen[$0] }
}

/// A device's picture with no background: built-in ones follow the text colour, as on the panel.
private struct DevicePicture: View {
    var choice: String
    var side: CGFloat
    var body: some View {
        Group {
            if let image = DeviceArt.smallImage(choice, side: side) { Image(nsImage: image) } else { Color.clear }
        }
        .frame(width: side, height: side)
    }
}

private struct IconRow: View {
    let device: IconDevice
    @State private var choice: String
    @State private var failed = false

    init(device: IconDevice) {
        self.device = device
        _choice = State(initialValue: DeviceArt.choice(for: device.id) ?? "")
    }

    private var shown: String { choice.isEmpty ? "builtin:" + device.automatic : choice }
    private func title(_ id: String) -> String { DeviceArt.builtIn.first { $0.id == id }?.title ?? id }

    var body: some View {
        HStack(spacing: 12) {
            DevicePicture(choice: shown, side: 36)
            Text(device.name).lineLimit(1).layoutPriority(1)
            Spacer()
            Picker("", selection: $choice) {
                option("Auto: \(title(device.automatic))", "builtin:" + device.automatic).tag("")
                Divider()
                ForEach(DeviceArt.builtIn, id: \.id) { art in
                    option(art.title, "builtin:" + art.id).tag("builtin:" + art.id)
                }
                if choice.hasPrefix("file:") { Divider(); option("Your picture", choice).tag(choice) }
            }
            .labelsHidden()
            .fixedSize()
            .onChange(of: choice) { _, value in DeviceArt.setChoice(value.isEmpty ? nil : value, for: device.id) }
            Button("Import…") { importPicture() }
        }
        .alert("Earshot could not import that picture.", isPresented: $failed) { Button("OK") {} }
    }

    private func option(_ title: String, _ picture: String) -> some View {
        Label {
            Text(title)
        } icon: {
            if let image = DeviceArt.smallImage(picture) { Image(nsImage: image) }
        }
        .labelStyle(.titleAndIcon)
    }

    private func importPicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .svg]
        panel.message = "Choose a picture for \(device.name). Square pictures look best."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try DeviceArt.importPicture(url, for: device.id)
            choice = DeviceArt.choice(for: device.id) ?? ""
        } catch {
            failed = true
        }
    }
}

private struct IconsPane: View {
    @State private var devices = iconDevices()

    var body: some View {
        Form {
            Section {
                ForEach(devices) { IconRow(device: $0) }
            } footer: {
                VStack(alignment: .leading, spacing: 10) {
                    Text("The picture for each device in the menu bar panel and on Stream Deck keys. Import a PNG, JPEG or SVG to use your own.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button("Show Pictures Folder") {
                            try? FileManager.default.createDirectory(at: DeviceArt.folder, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(DeviceArt.folder)
                        }
                        Spacer()
                        Button("Refresh") { devices = iconDevices() }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .onAppear { devices = iconDevices() }
    }
}

// MARK: Stream Deck

private struct StreamDeckPane: View {
    private var package: URL? { Bundle.main.url(forResource: "Earshot", withExtension: "streamDeckPlugin") }
    private var streamDeckInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.elgato.StreamDeck") != nil
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Plugin") {
                    Button("Install in Stream Deck") { if let package { NSWorkspace.shared.open(package) } }
                        .disabled(package == nil || !streamDeckInstalled)
                }
                if !streamDeckInstalled {
                    Text("Stream Deck is not installed.").font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("Keys") {
                Text("**Output and microphone** shows both, with each device's battery when Earshot knows it. Press it to pick either on the other keys. In its settings it can instead mute on a tap and open the picker on a hold.")
                Text("**Mute all microphones** mutes with the backend chosen in General.")
                Text("**Set device** and **Toggle devices** switch a role to one device, or between two.")
            }
            .font(.callout)
        }
        .formStyle(.grouped)
    }
}
