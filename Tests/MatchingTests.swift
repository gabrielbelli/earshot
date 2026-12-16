// Which devices count as a Lark or a headset, list-entry matching, and menu names.

import Foundation

func runMatchingTests() {
    test("model UID suffix decides the kind, case-insensitively") {
        expect(Audio.matchesModel("Wireless microphone:3547:0007", vendor: larkVendorID, products: [larkProductID]))
        expect(Audio.matchesModel("X:1038:22A7", vendor: vendorID, products: productIDs))
        for product in productIDs {
            expect(Audio.matchesModel(String(format: "X:1038:%04x", product), vendor: vendorID, products: productIDs))
        }
        expect(!Audio.matchesModel("3547:0007", vendor: larkVendorID, products: [larkProductID]), "needs a leading colon")
        expect(!Audio.matchesModel("X:3547:0007:1", vendor: larkVendorID, products: [larkProductID]), "must be a suffix")
    }

    test("a device without a model UID is neither kind") {
        expect(!Audio.isLark(Fake.monitor))
        expect(!Audio.isHeadset(Fake.monitor))
        expect(Audio.isLark(Fake.lark))
        expect(Audio.isHeadset(Fake.headset))
    }

    test("kind entries") {
        expect(Fake.larkEntry.isLark)
        expect(Fake.headsetEntry.isHeadset)
        expect(!Fake.larkEntry.isHeadset)
        // Keys are written only by Earshot, so the comparison is exact.
        expect(!Preferred(key: "KIND:LARK", name: "x").isLark)
    }

    test("covers matches by model, by UID and by kind, never across kinds") {
        expect(Audio.covers(Fake.budsIn, Fake.budsEntry))
        expect(Audio.covers(Fake.budsOut, Preferred(key: "BUDS-MODEL", name: "")))
        expect(Audio.covers(Fake.monitor, Preferred(key: "monitor-uid", name: "")))
        expect(Audio.covers(Fake.lark, Fake.larkEntry))
        expect(Audio.covers(Fake.headset, Fake.headsetEntry))
        expect(!Audio.covers(Fake.lark, Fake.headsetEntry))
        expect(!Audio.covers(Fake.headset, Fake.larkEntry))
    }

    test("devices(matching:in:) finds kinds, models and UIDs") {
        let all = World.standard.devices
        expectEqual(Audio.devices(matching: Preferred.larkKind, in: all).map(\.id), [Fake.lark.id])
        expectEqual(Audio.devices(matching: Preferred.headsetKind, in: all).map(\.id), [Fake.headset.id])
        expectEqual(Audio.devices(matching: "BUDS-MODEL", in: all).map(\.id), [Fake.budsIn.id, Fake.budsOut.id])
        expectEqual(Audio.devices(matching: "Builtin-Mic-UID", in: all).map(\.id), [Fake.builtInMic.id])
        expect(Audio.devices(matching: "nothing", in: all).isEmpty)
    }

    test("the Lark's USB name is shown as Lark M2, and only for a Lark") {
        expectEqual(Audio.label(Fake.lark), "Lark M2")
        expectEqual(Audio.label(Fake.larkEntry), "Lark M2")
        expectEqual(Audio.label(Preferred(key: Preferred.larkKind, name: "wireless MICROPHONE")), "Lark M2")
        let other = AudioDevice(id: 99, uid: "u", name: "Wireless microphone", modelUID: "Other:1111:2222")
        expectEqual(Audio.label(other), "Wireless microphone")
        expectEqual(Audio.label(Fake.headset), "Arctis Nova 7P Gen 2")
        expectEqual(larkLabel("Something else"), "Something else")
    }
}
