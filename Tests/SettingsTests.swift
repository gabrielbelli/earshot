// The saved lists, read from a store in memory. Nothing is written to disk, and Earshot's own
// settings are never read.

import CoreAudio
import Foundation

/// Values set win over registered defaults, as in `UserDefaults`.
private final class MemoryStore: SettingsStore {
    private var values: [String: Any] = [:]
    private var registered: [String: Any] = [:]

    func object(forKey defaultName: String) -> Any? { values[defaultName] ?? registered[defaultName] }
    func string(forKey defaultName: String) -> String? { object(forKey: defaultName) as? String }
    func stringArray(forKey defaultName: String) -> [String]? { object(forKey: defaultName) as? [String] }
    func bool(forKey defaultName: String) -> Bool { object(forKey: defaultName) as? Bool ?? false }

    func set(_ value: Any?, forKey defaultName: String) {
        guard let value else { return removeObject(forKey: defaultName) }
        values[defaultName] = value
    }

    func removeObject(forKey defaultName: String) { values[defaultName] = nil }

    func register(defaults registrationDictionary: [String: Any]) {
        registered.merge(registrationDictionary) { _, new in new }
    }
}

private func withSettings(_ world: World, _ body: (SettingsStore) -> Void) {
    let store = MemoryStore()
    let saved = (Settings.store, Settings.connectedDevices, Settings.hasStreams)
    Settings.store = store
    Settings.connectedDevices = { world.devices }
    Settings.hasStreams = { world.hasStreams($0, $1) }
    defer { (Settings.store, Settings.connectedDevices, Settings.hasStreams) = saved }
    body(store)
}

private let nothing = World(devices: [], inputs: [], outputs: [])

func runSettingsTests() {
    test("a list edit adds once, moves to the final position and removes by key") {
        withSettings(.standard) { _ in
            let a = Fake.larkEntry, b = Fake.headsetEntry, c = Fake.budsEntry
            Settings.setPreferred(.input, [a, b])
            expect(Settings.add(c, to: .input), "new device")
            expect(!Settings.add(Preferred(key: c.key.uppercased(), name: "x"), to: .input), "already listed")
            expectEqual(Settings.preferred(.input), [a, b, c])
            expect(Settings.move(key: a.key, in: .input, to: 2), "first to last")
            expectEqual(Settings.preferred(.input), [b, c, a])
            expect(Settings.move(key: a.key, in: .input, to: 0), "last to first")
            expectEqual(Settings.preferred(.input), [a, b, c])
            expect(!Settings.move(key: a.key, in: .input, to: 0), "already there")
            expect(!Settings.move(key: a.key, in: .input, to: 3), "past the end")
            expect(!Settings.move(key: a.key, in: .input, to: -1), "before the start")
            expect(!Settings.move(key: "gone", in: .input, to: 0), "not listed")
            expect(Settings.remove(key: b.key, from: .input), "listed")
            expect(!Settings.remove(key: b.key, from: .input), "already removed")
            expectEqual(Settings.preferred(.input), [a, c])
        }
    }
    test("a tile drops the owner from a device name") {
        func short(_ name: String) -> String { SettingsModel.Source(uid: "u", name: name, art: "", inUse: false).shortName }
        expectEqual(short("Sam’s AirPods Pro"), "AirPods Pro")
        expectEqual(short("Sam's Mic"), "Mic")
        expectEqual(short("MacBook Pro Speakers"), "MacBook Pro Speakers")
    }
    test("fallback options are identified by UID, not by name") {
        expectEqual(Fallback.device(uid: "u", name: "Old").id, Fallback.device(uid: "u", name: "New").id)
        expect(Fallback.none.id != Fallback.previous.id)
    }

    test("a missing key means the default order") {
        withSettings(nothing) { _ in
            expectEqual(Settings.preferred(.input), [
                Preferred(key: Preferred.larkKind, name: "Lark M2"),
                Preferred(key: Preferred.headsetKind, name: "Headset"),
            ])
            expectEqual(Settings.preferred(.output), [Preferred(key: Preferred.headsetKind, name: "Headset")])
        }
    }

    test("default names follow what is plugged in") {
        withSettings(.standard) { _ in
            expectEqual(Settings.preferred(.input).map(\.name), ["Lark M2", "Arctis Nova 7P Gen 2"])
        }
    }

    test("an empty stored list stays empty") {
        withSettings(nothing) { _ in
            Settings.setPreferred(.input, [])
            expectEqual(Settings.preferred(.input), [])
        }
    }

    test("an unreadable stored row is dropped") {
        withSettings(nothing) { store in
            store.set(["no tab here", "k\tName"], forKey: "priority.input")
            expectEqual(Settings.preferred(.input), [Preferred(key: "k", name: "Name")])
        }
    }

    test("alerts follow output until given their own list") {
        withSettings(nothing) { store in
            expect(Settings.alertsFollowOutput())
            Settings.setPreferred(.output, [Fake.budsEntry])
            expectEqual(Settings.preferred(.alerts), [Fake.budsEntry])
            Settings.setAlertsFollowOutput(false)
            expect(!Settings.alertsFollowOutput())
            Settings.setPreferred(.output, [Fake.speakersEntry])
            expectEqual(Settings.preferred(.alerts), [Fake.budsEntry], "the copy is separate")
            Settings.setAlertsFollowOutput(true)
            expect(store.object(forKey: "priority.alerts") == nil)
            expectEqual(Settings.preferred(.alerts), [Fake.speakersEntry])
        }
    }

    test("automatic switching is on by default under the historical key") {
        withSettings(nothing) { store in
            Settings.registerDefaults()
            for role in Role.allCases { expect(Settings.switchesAutomatically(role)) }
            Settings.setSwitchesAutomatically(.input, false)
            expect(store.object(forKey: "useHeadset.input") as? Bool == false)
        }
    }

    test("the shared list from 1.0.0 is split once") {
        let world = World(devices: [Fake.budsIn, Fake.budsOut], inputs: [Fake.budsIn.id], outputs: [Fake.budsOut.id])
        withSettings(world) { store in
            let legacy = [Fake.larkEntry, Fake.headsetEntry, Fake.budsEntry,
                          Preferred(key: "gone-uid", name: "Desk Mic"), Preferred(key: "gone-2", name: "Speaker")]
            store.set(legacy.map(\.stored), forKey: "priority.devices")
            Harness.logged = []
            Settings.registerDefaults()
            expectEqual(Settings.preferred(.input).map(\.key), [Preferred.larkKind, Preferred.headsetKind, "buds-model", "gone-uid", "gone-2"])
            expectEqual(Settings.preferred(.output).map(\.key), [Preferred.headsetKind, "buds-model", "gone-2"])
            expect(store.stringArray(forKey: "priority.devices") != nil, "the old key stays")
            expectEqual(Harness.logged, ["split the shared priority list into sound output and microphone"])
        }
    }

    test("the split does not run once a new list exists, and an empty side gets the default") {
        withSettings(nothing) { store in
            store.set([Fake.larkEntry.stored], forKey: "priority.devices")
            Settings.registerDefaults()
            expectEqual(Settings.preferred(.input).map(\.key), [Preferred.larkKind])
            expectEqual(Settings.preferred(.output).map(\.key), [Preferred.headsetKind])
            Settings.setPreferred(.input, [])
            store.set([Fake.budsEntry.stored], forKey: "priority.devices")
            Settings.registerDefaults()
            expectEqual(Settings.preferred(.input), [])
        }
    }

    test("the split does not run once a sound output list exists") {
        withSettings(nothing) { store in
            store.set([Fake.budsEntry.stored], forKey: "priority.output")
            store.set([Fake.larkEntry.stored], forKey: "priority.devices")
            Settings.registerDefaults()
            expectEqual(Settings.preferred(.output).map(\.key), ["buds-model"])
            expect(store.stringArray(forKey: "priority.input") == nil, "the microphone list is not written")
        }
    }

    test("fallback and Last used are stored per role") {
        withSettings(nothing) { _ in
            expectEqual(Settings.fallback(.input), .previous)
            Settings.setFallback(.input, .none)
            expectEqual(Settings.fallback(.input), .none)
            expectEqual(Settings.fallback(.output), .previous)
            Settings.setPrevious(.output, "abc")
            expectEqual(Settings.previous(.output), "abc")
            expect(Settings.previous(.input) == nil)
        }
    }
}
