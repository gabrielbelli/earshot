// The watchdog that reports a role left off the list's choice.

import Foundation

func runWatchdogTests() {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let lark = Fake.lark.id, buds = Fake.budsIn.id

    test("a mismatch is reported once, after the grace period") {
        var dog = Watchdog()
        expect(!dog.check(.input, current: buds, want: lark, at: t0))
        expect(!dog.check(.input, current: buds, want: lark, at: t0.addingTimeInterval(19)))
        expect(dog.check(.input, current: buds, want: lark, at: t0.addingTimeInterval(20)))
        expect(!dog.check(.input, current: buds, want: lark, at: t0.addingTimeInterval(60)), "only once")
    }

    test("a match, or no choice, ends the episode") {
        var dog = Watchdog()
        _ = dog.check(.input, current: buds, want: lark, at: t0)
        expect(!dog.check(.input, current: lark, want: lark, at: t0.addingTimeInterval(10)))
        expect(!dog.check(.input, current: buds, want: lark, at: t0.addingTimeInterval(25)), "the clock restarted")
        expect(dog.check(.input, current: buds, want: lark, at: t0.addingTimeInterval(45)))
        expect(!dog.check(.input, current: buds, want: nil, at: t0.addingTimeInterval(50)))
    }

    test("roles are watched separately") {
        var dog = Watchdog()
        _ = dog.check(.input, current: buds, want: lark, at: t0)
        expect(!dog.check(.output, current: buds, want: lark, at: t0.addingTimeInterval(20)))
        expect(dog.check(.input, current: buds, want: lark, at: t0.addingTimeInterval(20)))
    }
}
