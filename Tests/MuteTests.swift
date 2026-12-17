// The proof that every microphone is muted.

import CoreAudio
import Foundation

func runMuteTests() {
    test("a device is muted by its main mute, every channel mute, or every volume at zero") {
        expect(MicProof.isMuted(mutes: [0: true], volumes: [0: 1]))
        expect(MicProof.isMuted(mutes: [1: true, 2: true], volumes: [:]))
        expect(!MicProof.isMuted(mutes: [1: true, 2: false], volumes: [1: 0.5]))
        expect(MicProof.isMuted(mutes: [:], volumes: [1: 0, 2: 0]))
        expect(!MicProof.isMuted(mutes: [:], volumes: [:]), "no control is not muted")
    }

    test("the proof leaves out an iPhone and lists what is still live") {
        let mics = [
            MicReading(name: "iPhone", leftOut: true, controls: false, muted: false),
            MicReading(name: "Lark M2", leftOut: false, controls: true, muted: true),
            MicReading(name: "AirPods", leftOut: false, controls: true, muted: false),
        ]
        let proof = MicProof.summary(mics)
        expectEqual(proof.total, 2)
        expectEqual(proof.live, ["AirPods"])
    }

    test("saved values: controls that appear later are added, values already saved are kept") {
        let first = MicMute.merge(saved: [:], now: ["mute": [:], "volume": ["0": 0.7]])
        let later = MicMute.merge(saved: first, now: ["mute": ["0": 0], "volume": ["0": 0, "1": 0.5]])
        expectEqual(later, ["mute": ["0": 0], "volume": ["0": 0.7, "1": 0.5]])
    }
}

func runBluetoothBatteryTests() {
    test("Bluetooth battery: the lower earbud, the case left out") {
        let text = """
        Bluetooth:
              Connected:
                  Alex’s AirPods Pro 3:
                      Address: 00:11:22:33:44:55
                      Case Battery Level: 90%
                      Left Battery Level: 39%
                      Right Battery Level: 41%
                  Keyboard:
                      Battery Level: 77%
        """
        let levels = BluetoothBattery.parse(text)
        expectEqual(levels["Alex’s AirPods Pro 3"], 39)
        expectEqual(levels["Keyboard"], 77)
    }
}

func runArtTests() {
    test("every built-in picture has a symbol on this macOS or a bundled drawing") {
        for art in DeviceArt.builtIn where !art.symbols.isEmpty { expect(DeviceArt.symbol(art.id) != nil, art.id) }
        expectEqual(DeviceArt.builtIn.filter { $0.symbols.isEmpty }.map(\.id), ["lark"])
    }
    test("Vorssaint's saved shortcut is read, and anything else refused") {
        expectEqual(KeyShortcut(stored: "control+option+command:46"), .vorssaintDefault)
        expectEqual(KeyShortcut(stored: "command+shift:0"), KeyShortcut(keyCode: 0, modifiers: ["shift", "command"]))
        expectEqual(KeyShortcut(stored: "command+shift:0")?.flags, [.maskShift, .maskCommand])
        for bad in ["", "46", "control:", "hyper:46", "control:999", "control:4:6"] {
            expect(KeyShortcut(stored: bad) == nil, bad)
        }
        expect(KeyShortcut.vorssaintDefault.title.hasPrefix("⌃⌥⌘"), KeyShortcut.vorssaintDefault.title)
    }
    test("automatic drawings follow the name and the connection") {
        expectEqual(DeviceArt.automatic(name: "Alex’s AirPods Pro 3", transport: kAudioDeviceTransportTypeBluetooth,
                                        lark: false, headset: false, input: false), "airpodspro3")
        // The product ID wins over a name someone changed.
        for (model, art) in [("200F 4C", "airpods"), ("2013 4c", "airpods3"), ("201b 4c", "airpods4"),
                             ("2014 4c", "airpodspro"), ("2027 4c", "airpodspro3"), ("201f 4c", "airpodsmax")] {
            expectEqual(DeviceArt.airPods(name: "Kitchen", modelUID: model), art, model)
        }
        for (name, art) in [("Sam’s AirPods", "airpods"), ("Sam’s AirPods #2", "airpods"), ("AirPods 3", "airpods3"),
                            ("AirPods 4", "airpods4"), ("AirPods Pro", "airpodspro"), ("Sam’s AirPods Max", "airpodsmax")] {
            expectEqual(DeviceArt.airPods(name: name, modelUID: nil), art, name)
        }
        expect(DeviceArt.airPods(name: "Galaxy Buds", modelUID: "2027 75") == nil, "another maker's product ID")
        expectEqual(DeviceArt.automatic(name: "Arctis Nova 7P Gen 2", transport: kAudioDeviceTransportTypeUSB,
                                        lark: false, headset: true, input: false), "headset")
        expectEqual(DeviceArt.automatic(name: "Wireless microphone", transport: kAudioDeviceTransportTypeUSB,
                                        lark: true, headset: false, input: true), "lark")
        expectEqual(DeviceArt.automatic(name: "Some Speaker", transport: kAudioDeviceTransportTypeBluetooth,
                                        lark: false, headset: false, input: false), "headphones")
        expectEqual(DeviceArt.automatic(name: "TV-55", transport: kAudioDeviceTransportTypeHDMI,
                                        lark: false, headset: false, input: false), "tv")
        expectEqual(DeviceArt.automatic(name: "MacBook Pro Microphone", transport: kAudioDeviceTransportTypeBuiltIn,
                                        lark: false, headset: false, input: true), "laptop")
    }
}
