// The headset status report and the wait for a first report.

import Foundation

private func status(_ power: UInt8, _ battery: UInt8, _ charging: UInt8, mute: UInt8? = nil) -> [UInt8] {
    var report: [UInt8] = [0xb0, power, battery, charging, 0, 0, 0, 0, 0]
    if let mute { report.append(mute) }
    return report
}

func runHeadsetTests() {
    let gen2 = 0x2298

    test("power, battery and charging") {
        expectEqual(parseHeadsetStatus(status(0x03, 80, 0x03), productID: gen2)?.state, .onBattery(80))
        expectEqual(parseHeadsetStatus(status(0x03, 80, 0x01), productID: gen2)?.state, .charging(80))
        expectEqual(parseHeadsetStatus(status(0x03, 100, 0x02), productID: gen2)?.state, .pluggedIn(100))
        expectEqual(parseHeadsetStatus(status(0x03, 0xC8, 0x03), productID: gen2)?.state, .onBattery(100))
    }

    test("off, including on the charger while off") {
        expectEqual(parseHeadsetStatus(status(0x02, 50, 0x03), productID: gen2)?.state, .off)
        expectEqual(parseHeadsetStatus(status(0x02, 50, 0x01), productID: gen2)?.state, .off)
        expectEqual(parseHeadsetStatus(status(0x00, 50, 0x03), productID: gen2)?.state, .off)
    }

    test("original firmware reports battery in five steps") {
        let levels = [0, 2, 4, 9].map { parseHeadsetStatus(status(0x03, UInt8($0), 0x03), productID: 0x220a)?.state }
        expectEqual(levels, [.onBattery(0), .onBattery(50), .onBattery(100), .onBattery(100)])
    }

    test("microphone mute") {
        expectEqual(parseHeadsetStatus(status(0x03, 80, 0x03, mute: 0x01), productID: gen2)?.micMuted, true)
        expectEqual(parseHeadsetStatus(status(0x02, 80, 0x03, mute: 0x01), productID: gen2)?.micMuted, false, "not while off")
        expectEqual(parseHeadsetStatus(status(0x03, 80, 0x03), productID: gen2)?.micMuted, false, "9-byte report")
    }

    test("short reports and other opcodes are ignored") {
        expect(parseHeadsetStatus([0xb0, 0x03, 80], productID: gen2) == nil)
        expect(parseHeadsetStatus([0x20, 0x03, 80, 0x03], productID: gen2) == nil)
    }

    test("unknown until a report or enough missed polls") {
        var watch = ReportWatch()
        for _ in 1..<missedReportsBeforeOff {
            expect(!watch.missed())
            expect(!watch.known, "still waiting")
        }
        expect(watch.missed(), "the last miss stops the wait")
        expect(watch.known)
        expect(!watch.missed(), "and reports it once")

        watch.reset()
        expect(!watch.known, "a replug starts unknown")
        _ = watch.missed()
        expect(watch.heard(), "the first report makes it known")
        expect(!watch.heard(), "later reports do not")
        watch.reset()
        _ = watch.missed()
        watch.heard()
        watch.reset()
        for _ in 1..<missedReportsBeforeOff { _ = watch.missed() }
        expect(!watch.known, "a replug starts the count again")
    }
}
