// The readiness rules: which list entry wins a role.

import CoreAudio
import Foundation

func runRoutingTests() {
    let world = World.standard
    let micList = [Fake.larkEntry, Fake.headsetEntry, Fake.budsEntry, Fake.builtInMicEntry]
    let outputList = [Fake.headsetEntry, Fake.budsEntry, Fake.speakersEntry]

    test("a linked Lark wins the microphone") {
        expectEqual(world.choice(micList, .input, .known(lark: true)), .device(Fake.lark.id))
    }

    test("an unlinked Lark is skipped") {
        expectEqual(world.choice(micList, .input, .known(lark: false, headset: true)), .device(Fake.headset.id))
        expectEqual(world.choice(micList, .input, .known()), .device(Fake.budsIn.id))
    }

    test("a headset that is off is skipped for every role") {
        let off = DeviceStates.known()
        expectEqual(world.choice(outputList, .output, off), .device(Fake.budsOut.id))
        expectEqual(world.choice(outputList, .alerts, off), .device(Fake.budsOut.id))
        expectEqual(world.choice([Fake.headsetEntry, Fake.builtInMicEntry], .input, off), .device(Fake.builtInMic.id))
    }

    test("a headset that is on wins in list order, with no override") {
        expectEqual(world.choice(outputList, .output, .known(headset: true)), .device(Fake.headset.id))
        let budsFirst = [Fake.budsEntry, Fake.headsetEntry]
        expectEqual(world.choice(budsFirst, .output, .known(headset: true)), .device(Fake.budsOut.id))
    }

    test("unknown means wait, not off") {
        expectEqual(world.choice(micList, .input, .unknown), .wait)
        var states = DeviceStates.known()
        states.headsetKnown = false
        expectEqual(world.choice(outputList, .output, states), .wait)
    }

    test("ready but not yet listed by CoreAudio means wait") {
        let noHeadset = world.without(Fake.headset)
        expectEqual(noHeadset.choice(outputList, .output, .known(headset: true)), .wait)
        let noLark = world.without(Fake.lark)
        expectEqual(noLark.choice(micList, .input, .known(lark: true)), .wait)
    }

    test("no dongle at all is skipped, not waited for") {
        let bare = world.without(Fake.lark).without(Fake.headset)
        expectEqual(bare.choice(micList, .input, .known()), .device(Fake.budsIn.id))
        expectEqual(bare.choice(outputList, .output, .known()), .device(Fake.budsOut.id))
    }

    test("an empty list chooses nothing") {
        expect(world.choice([], .input, .known(lark: true)) == nil)
        expect(world.choice([Fake.larkEntry], .input, .known(lark: false)) == nil)
    }

    test("two devices with one model UID: the one with a stream for the role") {
        expectEqual(world.choice([Fake.budsEntry], .input, .known()), .device(Fake.budsIn.id))
        expectEqual(world.choice([Fake.budsEntry], .output, .known()), .device(Fake.budsOut.id))
    }

    test("an entry stored by UID matches case-insensitively") {
        expectEqual(world.choice([Preferred(key: "BUILTIN-SPEAKERS-UID", name: "")], .output, .known()),
                    .device(Fake.speakers.id))
    }

    test("the Lark never wins output, even when it lists an output stream") {
        var odd = world
        odd.outputs.insert(Fake.lark.id)
        let list = [Fake.larkEntry, Fake.speakersEntry]
        expectEqual(odd.choice(list, .output, .known(lark: true)), .device(Fake.speakers.id))
        expectEqual(odd.choice(list, .output, .unknown), .device(Fake.speakers.id), "no wait for output either")
        expect(!Routing.isReady(Fake.lark, .output, states: .known(lark: true)))
        expect(Routing.isReady(Fake.lark, .input, states: .known(lark: true)))
    }

    test("an unlisted Lark only matters for the microphone") {
        let noLark = world.without(Fake.lark)
        expectEqual(Routing.availability(Fake.larkEntry, .input, matches: [], states: .unknown), .soon)
        expectEqual(Routing.availability(Fake.larkEntry, .input, matches: [], states: .known(lark: true)), .soon)
        expectEqual(Routing.availability(Fake.larkEntry, .input, matches: [], states: .known()), .skip)
        expectEqual(Routing.availability(Fake.larkEntry, .output, matches: [], states: .unknown), .skip)
        expectEqual(noLark.choice([Fake.larkEntry, Fake.speakersEntry], .output, .unknown), .device(Fake.speakers.id))
    }

    test("readiness of each device") {
        expect(Routing.isReady(Fake.headset, .output, states: .known(headset: true)))
        expect(!Routing.isReady(Fake.headset, .output, states: .known()))
        var unknown = DeviceStates.known(headset: true)
        unknown.headsetKnown = false
        expect(!Routing.isReady(Fake.headset, .output, states: unknown))
        expect(Routing.isReady(Fake.budsIn, .input, states: .unknown), "any other device is ready when connected")
    }

    test("readiness signature lists every entry, not just the winner") {
        let linked = world.readiness(micList, .input, .known(lark: true))
        expectEqual(linked, "input=10,-,30,40")
        let headsetOn = world.readiness(micList, .input, .known(lark: true, headset: true))
        expect(headsetOn != linked, "a lower entry becoming ready changes it")
        expectEqual(world.readiness(micList, .input, .unknown), "input=soon,soon,30,40")
    }
}
