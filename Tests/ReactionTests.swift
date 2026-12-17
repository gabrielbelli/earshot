// What happens when a role's default device changes outside Earshot.

import CoreAudio
import Foundation

private func change(_ new: AudioDevice, ownWrite: Bool = false, choice: Choice?, oldGone: Bool = false,
                    oldPreferred: Bool = false, newSilent: Bool = false, newJustArrived: Bool = false,
                    newBluetoothMic: Bool = false) -> DefaultChange {
    DefaultChange(new: new.id, ownWrite: ownWrite, choice: choice, oldGone: oldGone, oldPreferred: oldPreferred,
                  newSilent: newSilent, newJustArrived: newJustArrived, newBluetoothMic: newBluetoothMic)
}

func runReactionTests() {
    let lark = Choice.device(Fake.lark.id)

    test("a move onto the wanted device is ignored") {
        expectEqual(Routing.reaction(to: change(Fake.lark, choice: lark)), .ignore)
    }

    test("Earshot's own write is ignored, also onto a device other than the list's choice") {
        expectEqual(Routing.reaction(to: change(Fake.budsIn, ownWrite: true, choice: lark, newJustArrived: true)),
                    .ignore)
        expectEqual(Routing.reaction(to: change(Fake.lark, ownWrite: true, choice: lark, newSilent: true)), .ignore)
    }

    test("a put-back returns the role to where it was, when that device can still take it") {
        expectEqual(Routing.putBackTarget(old: Fake.builtInMic.id, oldListed: true, oldHasStream: true,
                                          oldSilent: false), Fake.builtInMic.id, "a hand pick is kept")
        expect(Routing.putBackTarget(old: Fake.builtInMic.id, oldListed: false, oldHasStream: true,
                                     oldSilent: false) == nil, "gone: route from the list")
        expect(Routing.putBackTarget(old: Fake.builtInMic.id, oldListed: true, oldHasStream: false,
                                     oldSilent: false) == nil, "no stream for the role")
        expect(Routing.putBackTarget(old: Fake.lark.id, oldListed: true, oldHasStream: true,
                                     oldSilent: true) == nil, "never back onto a silent device")
    }

    test("Earshot's own fallback write is ignored, also with nothing in the list ready") {
        expectEqual(Routing.reaction(to: change(Fake.speakers, ownWrite: true, choice: nil)), .ignore)
        expectEqual(Routing.reaction(to: change(Fake.builtInMic, ownWrite: true, choice: nil, oldGone: true)), .ignore,
                    "a write after an unplug is not routed again")
        expectEqual(Routing.reaction(to: change(Fake.builtInMic, ownWrite: true, choice: nil, newJustArrived: true)),
                    .ignore)
    }

    test("a move onto a device that just connected is put back") {
        expectEqual(Routing.reaction(to: change(Fake.budsIn, choice: lark, newJustArrived: true)),
                    .putBack("was picked by macOS when it arrived"))
    }

    test("a move onto a Bluetooth device while a higher listed device is ready is put back, at any time") {
        expectEqual(Routing.reaction(to: change(Fake.budsIn, choice: lark, newBluetoothMic: true)),
                    .putBack("is Bluetooth, which macOS picks by itself"))
        expectEqual(Routing.reaction(to: change(Fake.budsIn, choice: nil, newBluetoothMic: true)), .keep,
                    "with nothing ready the Bluetooth device stays")
        expectEqual(Routing.reaction(to: change(Fake.budsIn, choice: .device(Fake.budsIn.id), newBluetoothMic: true)),
                    .ignore, "a Bluetooth device that is the list's choice stays")
    }

    test("a move onto a listed but silent device is put back") {
        expectEqual(Routing.reaction(to: change(Fake.lark, choice: .device(Fake.builtInMic.id), newSilent: true)),
                    .putBack("is not ready"))
        expectEqual(Routing.reaction(to: change(Fake.lark, choice: nil, newSilent: true)), .putBack("is not ready"))
    }

    test("any other move is kept as a hand pick") {
        expectEqual(Routing.reaction(to: change(Fake.budsIn, choice: lark)), .keep)
        expectEqual(Routing.reaction(to: change(Fake.usbMic, choice: lark)), .keep)
        expectEqual(Routing.reaction(to: change(Fake.budsIn, choice: nil, newJustArrived: true)), .keep,
                    "with nothing ready there is nothing to put back")
    }

    test("a role that waits for a device does nothing") {
        expectEqual(Routing.reaction(to: change(Fake.budsIn, choice: .wait, newJustArrived: true)), .ignore)
    }

    test("a listed device going away routes again") {
        expectEqual(Routing.reaction(to: change(Fake.builtInMic, choice: lark, oldGone: true, oldPreferred: true)), .reroute)
        expectEqual(Routing.reaction(to: change(Fake.builtInMic, choice: .wait, oldGone: true, oldPreferred: true)), .reroute)
        expectEqual(Routing.reaction(to: change(Fake.builtInMic, choice: nil, oldGone: true, oldPreferred: true)), .reroute)
    }

    test("a hand-picked unlisted device going away hands the role back to a ready device") {
        expectEqual(Routing.reaction(to: change(Fake.builtInMic, choice: lark, oldGone: true)), .reroute)
    }

    test("an unlisted device going away with nothing ready leaves macOS's choice") {
        expectEqual(Routing.reaction(to: change(Fake.builtInMic, choice: nil, oldGone: true)), .keep)
        expectEqual(Routing.reaction(to: change(Fake.builtInMic, choice: .wait, oldGone: true)), .ignore)
    }

    test("Last used is recorded only when a listed device takes over from an unlisted one") {
        expect(Routing.remembersPrevious(oldPreferred: false, newPreferred: true, oldJustArrived: false))
        expect(!Routing.remembersPrevious(oldPreferred: true, newPreferred: true, oldJustArrived: false))
        expect(!Routing.remembersPrevious(oldPreferred: false, newPreferred: false, oldJustArrived: false))
        expect(!Routing.remembersPrevious(oldPreferred: false, newPreferred: true, oldJustArrived: true),
               "undoing macOS's move onto a new device is not the user's choice")
    }

    test("link or power changes route, battery reports do not") {
        let linked = DeviceStates.known(lark: true)
        expect(!Routing.shouldRoute(from: linked, to: linked, started: true, force: false))
        expect(Routing.shouldRoute(from: linked, to: .known(lark: false), started: true, force: false))
        expect(Routing.shouldRoute(from: linked, to: .known(lark: true, headset: true), started: true, force: false))
        expect(Routing.shouldRoute(from: linked, to: linked, started: false, force: false), "the first call routes")
        expect(Routing.shouldRoute(from: linked, to: linked, started: true, force: true))
    }

    test("corrections are capped, and the cap ends after a quiet period") {
        var budget = CorrectionBudget()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        for n in 0..<CorrectionBudget.limit {
            expectEqual(budget.spend(.input, at: start + Double(n)), .allowed)
        }
        expectEqual(budget.spend(.input, at: start + 3), .exhausted)
        expectEqual(budget.spend(.input, at: start + 4), .refused)
        expectEqual(budget.spend(.output, at: start + 4), .allowed, "roles are counted apart")
        // A steady tug of war every 10 s stays capped.
        expectEqual(budget.spend(.input, at: start + 14), .refused)
        expectEqual(budget.spend(.input, at: start + 24), .refused)
        expectEqual(budget.spend(.input, at: start + 34), .refused)
        expectEqual(budget.spend(.input, at: start + 44), .refused)
        // Quiet for longer than the period: a new bounce is corrected again.
        expectEqual(budget.spend(.input, at: start + 44 + CorrectionBudget.quietPeriod + 1), .allowed)
        budget.reset()
        expectEqual(budget.spend(.output, at: start), .allowed)
    }

    test("a device counts as just arrived for the length of the window") {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var arrivals = Arrivals(listed: [Fake.lark.id, Fake.builtInMic.id], at: start - 60)
        expect(!arrivals.note(listed: [Fake.lark.id, Fake.builtInMic.id], at: start), "nothing new")
        expect(!arrivals.justArrived(Fake.lark.id, at: start), "listed at launch")

        expect(arrivals.note(listed: [Fake.lark.id, Fake.builtInMic.id, Fake.budsIn.id], at: start))
        expect(arrivals.isListed(Fake.budsIn.id))
        expect(arrivals.justArrived(Fake.budsIn.id, at: start + Arrivals.window - 1))
        expect(!arrivals.justArrived(Fake.budsIn.id, at: start + Arrivals.window), "a later move is a hand pick")
        expect(!arrivals.justArrived(Fake.lark.id, at: start + 1))
    }

    test("a device listed at launch may be a macOS move for the window after launch") {
        let launch = Date(timeIntervalSinceReferenceDate: 0)
        let arrivals = Arrivals(listed: [Fake.lark.id, Fake.budsIn.id], at: launch)
        // The earbuds connected just before launch, and macOS moves onto them after the baseline.
        expect(arrivals.mayBeMacOSMove(Fake.budsIn.id, at: launch + 3))
        expect(!arrivals.justArrived(Fake.budsIn.id, at: launch + 3), "it never counts as just arrived")
        expect(!arrivals.mayBeMacOSMove(Fake.budsIn.id, at: launch + Arrivals.window), "a later move is a hand pick")
        expect(!arrivals.mayBeMacOSMove(Fake.builtInMic.id, at: launch + 3), "not listed at launch, not arrived")
    }

    test("a device that goes and comes back arrives again") {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var arrivals = Arrivals(listed: [Fake.budsIn.id], at: start - 60)
        expect(!arrivals.note(listed: [], at: start))
        expect(!arrivals.isListed(Fake.budsIn.id), "gone")
        expect(arrivals.note(listed: [Fake.budsIn.id], at: start + 60))
        expect(arrivals.justArrived(Fake.budsIn.id, at: start + 61))
        // An expired arrival no longer counts, and the device does not arrive again.
        expect(!arrivals.note(listed: [Fake.budsIn.id], at: start + 120))
        expect(!arrivals.justArrived(Fake.budsIn.id, at: start + 120))
    }
}
