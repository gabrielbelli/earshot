// Which drawing the Stream Deck keys and the Settings window show for each audio device.

import AppKit
import CoreAudio

enum DeviceArt {
    /// Built-in pictures. Most are Apple's SF Symbols, drawn on this Mac at run time; the others
    /// are drawings in the plugin's art folder. Newer symbols are missing on older macOS, so each
    /// entry lists its symbols best first.
    static let builtIn: [(id: String, title: String, symbols: [String])] = [
        ("airpods", "AirPods", ["airpods"]),
        ("airpods3", "AirPods 3", ["airpods.gen3"]),
        ("airpods4", "AirPods 4", ["airpods.gen4", "airpods.gen3"]),
        ("airpodspro", "AirPods Pro", ["airpods.pro", "airpodspro"]),
        ("airpodspro3", "AirPods Pro 3", ["airpods.pro.gen3", "airpods.pro", "airpodspro"]),
        ("airpodsmax", "AirPods Max", ["airpods.max", "airpodsmax"]),
        ("earbuds", "Earbuds", ["earbuds"]),
        ("headphones", "Headphones", ["headphones"]), ("headset", "Headset", ["headset", "headphones"]),
        ("lark", "Clip-on microphone", []), ("mic", "Microphone", ["mic.fill"]),
        ("speakers", "Bookshelf speakers", ["hifispeaker.2.fill"]), ("speaker", "Speaker", ["speaker.wave.2.fill"]),
        ("tv", "TV", ["tv.fill"]), ("display", "Display", ["display"]),
        ("laptop", "MacBook", ["laptopcomputer"]), ("phone", "iPhone", ["iphone"]),
        ("loopback", "Loopback", ["waveform.circle.fill"]),
    ]

    /// The first symbol of a built-in picture that this macOS has. Nil for a drawing.
    static func symbol(_ id: String) -> String? {
        builtIn.first { $0.id == id }?.symbols.first {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil
        }
    }

    /// Called after a choice changes, so the menu bar can redraw.
    static var onChange: () -> Void = {}

    private static var cache: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.gabrielbelli.Earshot/symbols", isDirectory: true)
    }

    /// A built-in picture drawn white on a transparent 288-pixel square (a 144-point key at 2x),
    /// from its SF Symbol or from its drawing in the bundled art folder, fitted to the same box so
    /// every picture has the same size. Written once to the cache folder.
    static func builtInPicture(_ id: String, colour: NSColor = .white) -> URL? {
        let suffix = colour == .white ? "" : "-" + (colour.usingColorSpace(.sRGB).map {
            String(format: "%02x%02x%02x", Int($0.redComponent * 255), Int($0.greenComponent * 255), Int($0.blueComponent * 255))
        } ?? "c")
        let url = cache.appendingPathComponent(id + suffix + "-v14.png")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        var source: NSImage?
        if let name = symbol(id) {
            // Monochrome, as a template, then tinted: keeps the cut-outs a palette colour would fill.
            let config = NSImage.SymbolConfiguration(pointSize: 160, weight: .regular)
            source = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        } else if let file = Bundle.main.url(forResource: id, withExtension: "svg", subdirectory: "art") {
            source = NSImage(contentsOf: file)
        }
        guard let source, let png = whitePicture(source, colour: colour, blackIsHole: symbol(id) == nil) else { return nil }
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        return (try? png.write(to: url)) != nil ? url : nil
    }

    /// `blackIsHole`: for drawings, black parts become transparent (cut-outs) and white parts take
    /// `colour`, so a drawing can be solid shapes with holes, like the SF Symbols ".fill" set.
    static func whitePicture(_ image: NSImage, box: CGFloat = 236, colour: NSColor = .white,
                             blackIsHole: Bool = false) -> Data? {
        guard image.size.width > 0, image.size.height > 0,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 288, pixelsHigh: 288, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        let scale = min(box / image.size.width, box / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = NSRect(x: (288 - size.width) / 2, y: (288 - size.height) / 2, width: size.width, height: size.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: rect)
        if !blackIsHole {
            colour.set()
            rect.fill(using: .sourceAtop)
        }
        NSGraphicsContext.restoreGraphicsState()
        if blackIsHole, let data = bitmap.bitmapData, let tint = colour.usingColorSpace(.deviceRGB) {
            // Premultiplied RGBA: the red channel is luminance times alpha, which becomes the new alpha.
            let tr = tint.redComponent, tg = tint.greenComponent, tb = tint.blueComponent
            for i in stride(from: 0, to: bitmap.bytesPerRow * 288, by: 4) {
                let alpha = CGFloat(data[i])
                data[i] = UInt8(tr * alpha)
                data[i + 1] = UInt8(tg * alpha)
                data[i + 2] = UInt8(tb * alpha)
                data[i + 3] = UInt8(alpha)
            }
        }
        return bitmap.representation(using: .png, properties: [:])
    }

    /// Folder for pictures imported in Settings.
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Earshot/Icons", isDirectory: true)
    }

    /// One key for a device in every role: the AirPods' input and output share it.
    static func key(_ device: AudioDevice) -> String { device.modelUID ?? device.uid }

    private static let choicesKey = "art.choices"

    /// The stored choice: "builtin:<id>" or "file:<file name in folder>".
    static func choice(for key: String) -> String? {
        (Settings.store.object(forKey: choicesKey) as? [String: String])?[key]
    }

    static func setChoice(_ value: String?, for key: String) {
        var all = Settings.store.object(forKey: choicesKey) as? [String: String] ?? [:]
        all[key] = value
        Settings.store.set(all, forKey: choicesKey)
        onChange()
    }

    /// The drawing Earshot picks when there is no choice, from the device's name and connection.
    static func automatic(name: String, modelUID: String? = nil, transport: UInt32?, lark: Bool, headset: Bool,
                          input: Bool) -> String {
        if let model = airPods(name: name, modelUID: modelUID) { return model }
        let lower = name.lowercased()
        if lower.contains("buds") { return "earbuds" }
        if lark { return "lark" }
        if headset || lower.contains("headset") || lower.contains("arctis") { return "headset" }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "laptop"
        case MicControls.continuityTransport: return "phone"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return "loopback"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
        case kAudioDeviceTransportTypeHDMI: return "tv"
        case kAudioDeviceTransportTypeDisplayPort: return "display"
        case kAudioDeviceTransportTypeUSB: return input ? "mic" : "headphones"
        default: return input ? "mic" : "speaker"
        }
    }

    /// Bluetooth product IDs of AirPods, which are the first part of the model UID ("2027 4c").
    private static let airPodsProducts = [
        "2002": "airpods", "200f": "airpods", "2013": "airpods3", "2019": "airpods4", "201b": "airpods4",
        "200e": "airpodspro", "2014": "airpodspro", "2024": "airpodspro", "2027": "airpodspro3",
        "200a": "airpodsmax", "201f": "airpodsmax",
    ]

    /// The AirPods model, from the product ID, which works after a rename, or else from the name.
    static func airPods(name: String, modelUID: String?) -> String? {
        let parts = (modelUID ?? "").lowercased().split(separator: " ")
        if parts.count == 2, parts[1] == "4c", let model = airPodsProducts[String(parts[0])] { return model }
        let lower = name.lowercased()
        guard let found = lower.range(of: "airpods") else { return nil }
        let rest = lower[found.upperBound...].split(separator: " ")
        if rest.first == "max" { return "airpodsmax" }
        if rest.first == "pro" { return rest.dropFirst().first == "3" ? "airpodspro3" : "airpodspro" }
        if rest.first == "4" { return "airpods4" }
        return rest.first == "3" ? "airpods3" : "airpods"
    }

    static func automatic(_ device: AudioDevice, input: Bool) -> String {
        automatic(name: device.name, modelUID: device.modelUID, transport: Audio.transportType(device.id), lark: Audio.isLark(device),
                  headset: Audio.isHeadset(device), input: input)
    }

    /// The stored choice, or the automatic picture as "builtin:<id>".
    static func shown(_ device: AudioDevice, input: Bool) -> String {
        choice(for: key(device)) ?? "builtin:" + automatic(device, input: input)
    }

    /// A choice as a picture of `side` points for the menu bar, the panel and Settings. Symbols and
    /// SVG drawings stay vectors, so they are sharp at every size. Built-in ones follow the text
    /// colour; an imported picture keeps its own colours, unless its file name ends in "Template",
    /// the macOS convention for a one-colour picture.
    static func smallImage(_ choice: String, side: CGFloat = 18) -> NSImage? {
        // The share of the square that a built-in picture fills, as on the keys.
        let fill = side * 236 / 288
        if choice.hasPrefix("file:") {
            let file = folder.appendingPathComponent(String(choice.dropFirst(5)))
            guard let image = NSImage(contentsOf: file), let size = fitted(image.size, side) else { return nil }
            // Drawn at the size and resolution needed, with good scaling for a large bitmap.
            let small = NSImage(size: size, flipped: false) { rect in
                NSGraphicsContext.current?.imageInterpolation = .high
                image.draw(in: rect)
                return true
            }
            small.isTemplate = isTemplate(file)
            return small
        }
        let id = choice.hasPrefix("builtin:") ? String(choice.dropFirst(8)) : choice
        var image: NSImage?
        if let name = symbol(id) {
            func at(_ points: CGFloat) -> NSImage? {
                NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: points, weight: .regular))
            }
            if let size = at(100)?.size { image = at(100 * fill / max(size.width, size.height)) }
        } else if let file = Bundle.main.url(forResource: id, withExtension: "svg", subdirectory: "art") {
            image = NSImage(contentsOf: file)
            if let image, let size = fitted(image.size, fill) { image.size = size }
        }
        image?.isTemplate = true
        return image
    }

    private static func fitted(_ size: NSSize, _ side: CGFloat) -> NSSize? {
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = side / max(size.width, size.height)
        return NSSize(width: size.width * scale, height: size.height * scale)
    }

    /// For `Earshot --watch`: {"file": "<absolute path>"} for an imported picture or a symbol,
    /// {"id": "<drawing>"} for a drawing in the plugin's art folder.
    static func resolved(_ device: AudioDevice, input: Bool) -> [String: String] {
        var id = automatic(device, input: input)
        if let choice = choice(for: key(device)) {
            if choice.hasPrefix("file:") {
                let url = folder.appendingPathComponent(String(choice.dropFirst(5)))
                if FileManager.default.fileExists(atPath: url.path) { return ["file": url.path] }
            } else if choice.hasPrefix("builtin:") {
                id = String(choice.dropFirst(8))
            }
        }
        if let url = builtInPicture(id) { return ["file": url.path, "id": id] }
        return ["id": id]
    }

    static func isTemplate(_ file: URL) -> Bool {
        file.deletingPathExtension().lastPathComponent.hasSuffix("Template")
    }

    /// Copies a picture into the folder and makes it the device's choice.
    static func importPicture(_ source: URL, for key: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = key.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let name = String(safe.prefix(60)) + (isTemplate(source) ? "-Template" : "") + "." + source.pathExtension.lowercased()
        let target = folder.appendingPathComponent(name)
        // The picture can be picked from the folder itself.
        if source.resolvingSymlinksInPath() != target.resolvingSymlinksInPath() {
            let data = try Data(contentsOf: source)
            try data.write(to: target, options: .atomic)
        }
        setChoice("file:" + name, for: key)
    }
}
