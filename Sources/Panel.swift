// The panel under the menu bar icon: the headset with its settings, the Lark, and a button for each
// device to switch the sound output or the microphone. The menu with every setting opens with a right click.

import AppKit
import SwiftUI

final class PanelController: NSObject, NSPopoverDelegate {
    private let model: SettingsModel
    private let popover = NSPopover()
    private var closedAt = Date.distantPast

    init(model: SettingsModel, openSettings: @escaping () -> Void) {
        self.model = model
        super.init()
        let view = PanelView(model: model, openSettings: { [weak self] in
            self?.popover.performClose(nil)
            openSettings()
        })
        let host = NSHostingController(rootView: view)
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient
        popover.delegate = self
    }

    /// Development: the panel in a window of its own, for a snapshot.
    func snapshotWindow() -> NSWindow {
        let host = NSHostingController(rootView: PanelView(model: model, openSettings: {}))
        let window = NSWindow(contentViewController: host)
        window.styleMask = .borderless
        window.setContentSize(host.view.fittingSize)
        window.isReleasedWhenClosed = false
        return window
    }

    func toggle(from button: NSStatusBarButton) {
        if popover.isShown { return popover.performClose(nil) }
        // The click on the icon that closes the panel also arrives here as a click to open it.
        guard Date().timeIntervalSince(closedAt) > 0.3 else { return }
        show(from: button)
    }

    func show(from button: NSStatusBarButton) {
        model.requestAll()
        model.setShown("panel", true)
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        let window = popover.contentViewController?.view.window
        window?.makeKey()
        // No tile starts with a focus ring; Tab still moves through them.
        window?.makeFirstResponder(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        closedAt = Date()
        model.setShown("panel", false)
    }
}

// MARK: - Glass

private extension View {
    /// The background of a button in the panel: Liquid Glass, or a plain fill before macOS 26.
    /// `tint` marks it as on.
    @ViewBuilder func glassButton(tint: Color?, hovering: Bool = false, in shape: some InsettableShape) -> some View {
        if #available(macOS 26, *) {
            foregroundStyle(tint == nil ? Color.primary : .white)
                // Solid under the glass: a tint alone hardly shows with the graphite accent.
                .background(shape.fill(tint ?? .clear))
                .glassEffect(tint.map { .regular.tint($0).interactive() } ?? .regular.interactive(), in: shape)
        } else {
            foregroundStyle(tint == nil ? Color.primary : .white)
                .background(shape.fill(tint.map { AnyShapeStyle($0) } ?? (hovering ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.quaternary))))
        }
    }

    @ViewBuilder func panelFooterButton() -> some View {
        if #available(macOS 26, *) { buttonStyle(.glass) } else { buttonStyle(.borderless) }
    }
}

/// Glass shapes near each other have to be drawn in one container.
private struct GlassGroup<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        if #available(macOS 26, *) { GlassEffectContainer(spacing: 0) { content } } else { content }
    }
}

// MARK: - Headset controls

/// One headset setting, in the Settings window and in the panel. Each pick is sent once.
struct HeadsetControl: View {
    @ObservedObject var model: SettingsModel
    let index: Int
    /// In the panel, where the width is fixed.
    var inPanel = false
    /// The slider position during a drag: only the final value is sent.
    @State private var dragged: Double?

    private var control: Control { controls[index] }
    private var current: Int? { model.state.values.indices.contains(index) ? model.state.values[index] : nil }
    private var selection: Binding<Int?> {
        Binding { current } set: { value in if let value { model.setControl(index, value) } }
    }
    /// Shown when the value is not one of the options: not read yet, or an EQ preset made in the phone app.
    private var other: String? {
        if control.options.contains(where: { $0.value == current }) { return nil }
        return (control.style == .choice ? model.state.equaliserName : nil) ?? "Not available"
    }

    var body: some View {
        switch control.style {
        case .slider: slider
        case .choice: choice
        case .toggle:
            LabeledContent(control.title) {
                Toggle(control.title, isOn: Binding { current == 1 } set: { model.setControl(index, $0 ? 1 : 0) })
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .disabled(other != nil)
            }
        case .menu:
            LabeledContent(control.title) {
                Picker(control.title, selection: selection) {
                    if let other { Text(other).tag(current) }
                    ForEach(control.options, id: \.value) { Text($0.label).tag(Int?.some($0.value)) }
                }
                .labelsHidden().fixedSize()
            }
        }
    }

    private var slider: some View {
        let values = control.options.map(\.value)
        let top = values.max() ?? 1
        let shown = dragged ?? Double(current ?? 0)
        return LabeledContent(control.title) {
            HStack(spacing: 8) {
                Slider(value: Binding { shown } set: { dragged = $0 }, in: 0...Double(top), step: 1) {
                    Text(control.title)
                } onEditingChanged: { editing in
                    guard !editing, let value = dragged else { return }
                    dragged = nil
                    if Int(value) != current { model.setControl(index, Int(value)) }
                }
                .labelsHidden().frame(width: 130)
                Text(other ?? (shown == 0 ? "Off" : "\(Int(shown))"))
                    .monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 22, alignment: .trailing)
            }
            .disabled(other != nil)
        }
    }

    private var choice: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(control.title) { if let other { Text(other) } }
            if inPanel {
                // Not a segmented Picker: that one can take its natural width, wider than the panel,
                // after an update, and push the whole panel sideways.
                GlassGroup {
                    HStack(spacing: 6) {
                        ForEach(control.options, id: \.value) { option in
                            let on = option.value == current
                            Button { model.setControl(index, option.value) } label: {
                                Text(option.label).lineLimit(1).minimumScaleFactor(0.8)
                                    .font(.callout)
                                    .frame(maxWidth: .infinity).frame(height: 24)
                                    .contentShape(Capsule())
                                    .glassButton(tint: on ? .accentColor : nil, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(control.title): \(option.label)")
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
            } else {
                Picker(control.title, selection: selection) {
                    ForEach(control.options, id: \.value) { Text($0.label).tag(Int?.some($0.value)) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
        }
    }
}

/// Label left, control right. Outside a Form, LabeledContent leaves them side by side.
private struct SpreadLabel: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.lineLimit(1)
            Spacer(minLength: 8)
            configuration.content.layoutPriority(1).foregroundStyle(.secondary)
        }
        .frame(minHeight: 22)
    }
}

// MARK: - Panel

private let panelWidth: CGFloat = 360
private let panelPadding: CGFloat = 14

private struct PanelView: View {
    @ObservedObject var model: SettingsModel
    var openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let name = model.state.headset { headset(name) }
            if let name = model.state.lark { lark(name) }
            SourceRow(model: model, role: .output)
            SourceRow(model: model, role: .input)
            Divider()
            HStack {
                Button { openSettings() } label: { Label("Settings…", systemImage: "gearshape") }
                    .keyboardShortcut(",").panelFooterButton()
                Spacer()
                Button("Quit Earshot") { NSApp.terminate(nil) }.keyboardShortcut("q").panelFooterButton()
            }
        }
        .padding(panelPadding)
        .frame(width: panelWidth)
    }

    private func headset(_ name: String) -> some View {
        Card {
            header(model.state.headsetArt, name, model.state.headsetNote) {
                if let level = model.state.headsetBattery {
                    let red = level <= lowBattery && !model.state.headsetNote.hasPrefix("Charging")
                    Text("\(level)%").font(.title2.weight(.semibold).monospacedDigit()).foregroundStyle(red ? Color.red : .primary)
                }
            }
            if model.state.headsetOn {
                Divider()
                ForEach(controls.indices, id: \.self) { HeadsetControl(model: model, index: $0, inPanel: true) }
                    .labeledContentStyle(SpreadLabel())
                    .font(.callout)
                    .controlSize(.small)
            }
        }
    }

    private func lark(_ name: String) -> some View {
        Card {
            header(model.state.larkArt, name, model.state.larkReceiver.isEmpty ? "Receiver connected" : "Receiver " + model.state.larkReceiver) { EmptyView() }
            HStack(spacing: 8) {
                ForEach(Array(model.state.larkBatteries.enumerated()), id: \.offset) { index, level in
                    HStack {
                        Text("Mic \(index + 1)")
                        Spacer()
                        if let level {
                            Text("\(level)%").fontWeight(.semibold).monospacedDigit()
                                .foregroundStyle(level <= lowBattery ? Color.red : .primary)
                        } else {
                            Text("Not linked").foregroundStyle(.secondary)
                        }
                    }
                    .font(.callout)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 9).fill(.quaternary))
                }
            }
        }
    }

    private func header(_ art: String, _ name: String, _ note: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 10) {
            if let image = DeviceArt.smallImage(art, side: 38) { Image(nsImage: image).frame(width: 38, height: 38) }
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.headline).lineLimit(1)
                Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

private struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(12)
            // Exact, so wide content can never move the rest of the panel.
            .frame(width: panelWidth - 2 * panelPadding, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(.quaternary.opacity(0.5)))
    }
}

/// One role: the device in use by name, and a button with the picture of each device to switch.
private struct SourceRow: View {
    @ObservedObject var model: SettingsModel
    let role: Role
    @State private var hovered: String?

    private var sources: [SettingsModel.Source] { model.state.sources[role] ?? [] }
    /// The device under the pointer, or the one in use.
    private var named: SettingsModel.Source? { sources.first { $0.uid == hovered } ?? sources.first(where: \.inUse) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(role.title).fontWeight(.semibold)
                Text([named?.shortName, named?.unavailable].compactMap { $0 }.joined(separator: ", "))
                    .foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                if role == .input { muteButton }
            }
            .font(.callout)
            .frame(height: 22)
            GlassGroup {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 46, maximum: 46), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(sources) { source in button(source) }
                }
            }
        }
    }

    private func button(_ source: SettingsModel.Source) -> some View {
        Button { model.pick(role, uid: source.uid) } label: {
            Group {
                if let image = DeviceArt.smallImage(source.art, side: 30) { Image(nsImage: image) } else { Color.clear }
            }
            // The picture, not the button: glass ignores the opacity around it.
            .opacity(source.unavailable != nil && !source.inUse ? 0.35 : 1)
            .frame(width: 46, height: 40)
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .glassButton(tint: source.inUse ? .accentColor : nil, hovering: hovered == source.uid, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = source.uid } else if hovered == source.uid { hovered = nil }
        }
        .help(source.name + (source.battery.map { ", \($0)%" } ?? ""))
        .accessibilityLabel([source.name, source.unavailable, source.battery.map { "\($0)%" }].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(source.inUse ? .isSelected : [])
    }

    private var muteButton: some View {
        let muted = model.state.muted
        let live = model.state.stillLive
        return Button { model.setMuted(!muted) } label: {
            Label(live.isEmpty ? (muted ? "Muted" : "Mute all") : "\(live.count) live",
                  systemImage: live.isEmpty ? (muted ? "mic.slash.fill" : "mic.fill") : "exclamationmark.triangle.fill")
                .fontWeight(.medium)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .contentShape(Capsule())
                .glassButton(tint: muted ? (live.isEmpty ? .red : .orange) : nil, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Mute all microphones")
        .help(live.isEmpty ? "" : "Still live: " + live.joined(separator: ", "))
        .accessibilityValue((muted ? "on" : "off") + (live.isEmpty ? "" : ", still live: " + live.joined(separator: ", ")))
    }
}
