// A small, dependency-free test harness. scripts/test.sh compiles it with every source file
// except Sources/main.swift, which starts the app.

import CoreAudio
import Foundation

enum Harness {
    static var tests = 0
    static var failedTests = 0
    static var checks = 0
    static var current = ""
    static var currentFailed = false
    /// Log lines written by the code under test, instead of going to Earshot's log.
    static var logged: [String] = []
}

func test(_ name: String, _ body: () -> Void) {
    Harness.tests += 1
    Harness.current = name
    Harness.currentFailed = false
    body()
    if Harness.currentFailed { Harness.failedTests += 1 }
}

func expect(_ condition: Bool, _ message: @autoclosure () -> String = "",
            file: StaticString = #fileID, line: UInt = #line) {
    Harness.checks += 1
    guard !condition else { return }
    Harness.currentFailed = true
    print("FAIL \(file):\(line) \(Harness.current): \(message())")
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "",
                               file: StaticString = #fileID, line: UInt = #line) {
    expect(actual == expected, "\(message.isEmpty ? "" : message + ": ")expected \(expected), got \(actual)",
           file: file, line: line)
}

// MARK: - Invented devices
//
// None of these is a real device on any machine. The model UIDs follow the CoreAudio shape that
// Earshot matches on: "<name>:<vendor>:<product>" for USB devices.

enum Fake {
    static let lark = AudioDevice(id: 10, uid: "lark-uid", name: "Wireless microphone",
                                  modelUID: "Wireless microphone:3547:0007")
    static let headset = AudioDevice(id: 20, uid: "headset-uid", name: "Arctis Nova 7P Gen 2",
                                     modelUID: "Arctis Nova 7P Gen 2:1038:2298")
    /// A pair of earbuds is two CoreAudio devices with one model UID: input only and output only.
    static let budsIn = AudioDevice(id: 30, uid: "buds-in-uid", name: "Buds 1", modelUID: "buds-model")
    static let budsOut = AudioDevice(id: 31, uid: "buds-out-uid", name: "Buds 1", modelUID: "buds-model")
    static let builtInMic = AudioDevice(id: 40, uid: "builtin-mic-uid", name: "Built-in Microphone", modelUID: "builtin-in")
    static let speakers = AudioDevice(id: 41, uid: "builtin-speakers-uid", name: "Built-in Speakers", modelUID: "builtin-out")
    static let usbMic = AudioDevice(id: 50, uid: "usb-mic-uid", name: "USB Mic", modelUID: "USB Mic:1234:5678")
    static let monitor = AudioDevice(id: 60, uid: "monitor-uid", name: "Monitor", modelUID: nil)

    static let larkEntry = Preferred(key: Preferred.larkKind, name: "Lark M2")
    static let headsetEntry = Preferred(key: Preferred.headsetKind, name: "Headset")
    static let budsEntry = Preferred(key: "buds-model", name: "Buds 1")
    static let builtInMicEntry = Preferred(key: "builtin-in", name: "Built-in Microphone")
    static let speakersEntry = Preferred(key: "builtin-out", name: "Built-in Speakers")
}

/// The devices CoreAudio lists and which of them have input or output streams.
struct World {
    var devices: [AudioDevice]
    var inputs: Set<AudioObjectID>
    var outputs: Set<AudioObjectID>

    static let standard = World(
        devices: [Fake.lark, Fake.headset, Fake.budsIn, Fake.budsOut, Fake.builtInMic, Fake.speakers],
        inputs: [Fake.lark.id, Fake.headset.id, Fake.budsIn.id, Fake.builtInMic.id],
        outputs: [Fake.headset.id, Fake.budsOut.id, Fake.speakers.id])

    func hasStreams(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Bool {
        scope == kAudioObjectPropertyScopeInput ? inputs.contains(id) : outputs.contains(id)
    }

    func matches(_ pref: Preferred, _ role: Role) -> [AudioDevice] {
        Audio.devices(matching: pref.key, in: devices).filter { hasStreams($0.id, role.scope) }
    }

    func choice(_ prefs: [Preferred], _ role: Role, _ states: DeviceStates) -> Choice? {
        Routing.choice(prefs, role, matches: { matches($0, role) }, states: states)
    }

    func readiness(_ prefs: [Preferred], _ role: Role, _ states: DeviceStates) -> String {
        Routing.readiness(prefs, role, matches: { matches($0, role) }, states: states)
    }

    func without(_ device: AudioDevice) -> World {
        World(devices: devices.filter { $0.id != device.id },
              inputs: inputs.subtracting([device.id]), outputs: outputs.subtracting([device.id]))
    }
}

extension DeviceStates {
    static let unknown = DeviceStates()
    static func known(lark: Bool = false, headset: Bool = false) -> DeviceStates {
        DeviceStates(larkLinked: lark, larkKnown: true, headsetOn: headset, headsetKnown: true)
    }
}
