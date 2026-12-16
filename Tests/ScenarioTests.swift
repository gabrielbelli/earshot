// The microphone bug from 1.1.0, step by step: the Lark is first in the list with a transmitter
// linked, a pair of earbuds connects, and macOS moves the microphone onto them.

import CoreAudio
import Foundation

func runScenarioTests() {
    let micList = [Fake.larkEntry, Fake.headsetEntry, Fake.budsEntry, Fake.builtInMicEntry]
    let outputList = [Fake.headsetEntry, Fake.budsEntry, Fake.speakersEntry]
    let before = World.standard.without(Fake.budsIn).without(Fake.budsOut)
    let after = World.standard
    let linked = DeviceStates.known(lark: true)

    test("earbuds connect: output follows the list, the microphone is put back on the Lark") {
        expectEqual(before.choice(micList, .input, linked), .device(Fake.lark.id))
        expectEqual(before.choice(outputList, .output, linked), .device(Fake.speakers.id))

        // Output: the earbuds are next in the list after the headset, which is off.
        let output = after.choice(outputList, .output, linked)
        expectEqual(output, .device(Fake.budsOut.id))
        expectEqual(Routing.reaction(to: DefaultChange(
            new: Fake.budsOut.id, choice: output, oldGone: false, oldPreferred: true,
            newSilent: false, newJustArrived: true)), .ignore)

        // Microphone: macOS moved it onto the earbuds seconds after they connected.
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var arrivals = Arrivals(listed: Set(before.devices.map(\.id)), at: start - 60)
        expect(arrivals.note(listed: Set(after.devices.map(\.id)), at: start))
        let input = after.choice(micList, .input, linked)
        expectEqual(input, .device(Fake.lark.id))
        expectEqual(Routing.reaction(to: DefaultChange(
            new: Fake.budsIn.id, choice: input, oldGone: !arrivals.isListed(Fake.lark.id), oldPreferred: true,
            newSilent: false, newJustArrived: arrivals.mayBeMacOSMove(Fake.budsIn.id, at: start + 3))),
                    .putBack("was picked by macOS when it arrived"))
        // The same move after the window is taken as a hand pick.
        expectEqual(Routing.reaction(to: DefaultChange(
            new: Fake.budsIn.id, choice: input, oldGone: false, oldPreferred: true,
            newSilent: false, newJustArrived: arrivals.mayBeMacOSMove(Fake.budsIn.id, at: start + Arrivals.window))),
                    .keep)
        expect(!Routing.remembersPrevious(oldPreferred: true, newPreferred: true, oldJustArrived: false),
               "putting it back does not touch Last used")
    }

    test("a hand pick is kept until the ready devices change") {
        let input = after.choice(micList, .input, linked)
        expectEqual(Routing.reaction(to: DefaultChange(
            new: Fake.budsIn.id, choice: input, oldGone: false, oldPreferred: true,
            newSilent: false, newJustArrived: false)), .keep)

        // A battery report leaves link and power as they were, so the states are equal and nothing routes.
        expect(!Routing.shouldRoute(from: linked, to: linked, started: true, force: false))

        // The transmitter goes off: readiness changes, so Earshot routes again.
        let off = DeviceStates.known()
        expect(Routing.shouldRoute(from: linked, to: off, started: true, force: false))
        expect(after.readiness(micList, .input, off) != after.readiness(micList, .input, linked))
        expectEqual(after.choice(micList, .input, off), .device(Fake.budsIn.id))
    }

    test("headset on: output and alerts go to it, the Lark keeps the microphone") {
        let both = DeviceStates.known(lark: true, headset: true)
        expectEqual(after.choice(outputList, .output, both), .device(Fake.headset.id))
        expectEqual(after.choice(outputList, .alerts, both), .device(Fake.headset.id))
        expectEqual(after.choice(micList, .input, both), .device(Fake.lark.id))
    }

    test("transmitters and headset off: the microphone does not stay on the Lark dongle") {
        let defaultList = [Fake.larkEntry, Fake.headsetEntry]
        let off = DeviceStates.known()
        expect(before.choice(defaultList, .input, off) == nil)
        // Fallback "Don't switch", no Last used device: the built-in microphone.
        let live = [FallbackCandidate(id: Fake.builtInMic.id, builtIn: true)]
        expectEqual(Routing.fallbackTarget(.none, current: Fake.lark.id, silent: [Fake.lark.id],
                                           previous: nil, named: nil, live: live), Fake.builtInMic.id)
        // macOS bouncing it back onto the silent dongle is put back.
        expectEqual(Routing.reaction(to: DefaultChange(
            new: Fake.lark.id, choice: nil, oldGone: false, oldPreferred: false,
            newSilent: true, newJustArrived: false)), .putBack("is not ready"))
    }

    test("Lark plugged in but not reported yet: the microphone waits") {
        var states = DeviceStates.known()
        states.larkKnown = false
        expectEqual(after.choice(micList, .input, states), .wait)
    }
}
