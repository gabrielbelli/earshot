// How list entries and fallbacks are stored as strings.

import Foundation

func runStorageTests() {
    test("fallback parsing") {
        expectEqual(Fallback(stored: nil), .previous)
        expectEqual(Fallback(stored: ""), .previous)
        expectEqual(Fallback(stored: "rubbish"), .previous)
        expectEqual(Fallback(stored: "none"), .none)
        expectEqual(Fallback(stored: "NONE"), .previous)
        expectEqual(Fallback(stored: "device\tuid"), .previous)
        expectEqual(Fallback(stored: "device\t\t"), .previous, "an empty UID is not a device")
        expectEqual(Fallback(stored: "device\tu\tName"), .device(uid: "u", name: "Name"))
    }

    test("fallback round trip, including a name with a tab") {
        for fallback in [Fallback.none, .previous, .device(uid: "u", name: "n"), .device(uid: "u", name: "a\tb")] {
            expectEqual(Fallback(stored: fallback.stored), fallback)
        }
    }

    test("fallback options compare devices by UID only") {
        expect(Fallback.device(uid: "u", name: "Wireless microphone").selects(.device(uid: "u", name: "Lark M2")))
        expect(!Fallback.device(uid: "u", name: "n").selects(.device(uid: "v", name: "n")))
        expect(Fallback.none.selects(.none))
        expect(!Fallback.none.selects(.previous))
    }

    test("preferred entry parsing") {
        expect(Preferred(stored: "key") == nil)
        expect(Preferred(stored: "\tname") == nil)
        expectEqual(Preferred(stored: "key\t"), Preferred(key: "key", name: ""))
        expectEqual(Preferred(stored: "k\ta\tb"), Preferred(key: "k", name: "a\tb"))
        let entry = Preferred(key: "buds-model", name: "Buds 1")
        expectEqual(Preferred(stored: entry.stored), entry)
    }
}
