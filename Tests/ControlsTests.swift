// The headset settings table: every option builds frames that fit a report, and reads decode.

import Foundation

func runControlsTests() {
    test("a switch has the values 0 and 1, and a slider every step from 0") {
        for control in controls {
            let values = control.options.map(\.value)
            if control.style == .toggle { expectEqual(values, [0, 1], control.title) }
            if control.style == .slider { expectEqual(values, Array(0..<values.count), control.title) }
        }
    }

    test("every option builds frames of 1 to 64 bytes") {
        for control in controls {
            for option in control.options {
                let frames = control.commands(option.value)
                expect(!frames.isEmpty, "\(control.title) \(option.label)")
                for frame in frames {
                    expect((1...64).contains(frame.count), "\(control.title) \(option.label): \(frame.count) bytes")
                }
            }
        }
    }

    test("option values are unique within a control") {
        for control in controls {
            let values = control.options.map(\.value)
            expectEqual(Set(values).count, values.count, control.title)
        }
    }

    test("simple settings send the value, then save") {
        let opcodes: [String: UInt8] = [
            "Microphone volume": 0x37, "Volume limiter": 0x3a, "Turn off when idle": 0xa3,
            "Mute light brightness": 0xae, "Bluetooth when turned on": 0xb2, "Game audio during Bluetooth calls": 0xb3,
        ]
        for control in controls {
            guard let opcode = opcodes[control.title] else { continue }
            for option in control.options {
                expectEqual(control.commands(option.value), [[opcode, UInt8(option.value)], [0x09]], control.title)
            }
        }
        expectEqual(controls.filter { opcodes[$0.title] != nil }.count, opcodes.count, "all six found")
    }

    test("equaliser frames") {
        guard let eq = controls.first(where: { $0.title == "Equaliser" }) else {
            expect(false, "no Equaliser control")
            return
        }
        let flat = eq.commands(0)
        expectEqual(flat.map { $0.first }, [0xa7, 0x33, 0x27])
        expectEqual(Array(flat[0].prefix(3)), [0xa7, 0x00, 0x00], "Flat is the built-in preset")
        expectEqual(Array(flat[1][2..<8]), [0x20, 0x00, 0x01, 0x00, 0x86, 0x05], "32 Hz, peak, 0 dB, Q 1.414")
        guard let focus = equaliserPresets.firstIndex(where: { $0.name == "Focus" }) else {
            expect(false, "no Focus preset")
            return
        }
        let frames = eq.commands(focus)
        expectEqual(Array(frames[0].prefix(3)), [0xa7, 0x00, 0x01], "others are custom")
        expectEqual(frames[1][5], 0xCE, "-5.0 dB")
    }

    test("reads") {
        func read(_ title: String, _ readings: Readings) -> Int? {
            controls.first { $0.title == title }?.read(readings)
        }
        let empty = Readings()
        for control in controls { expect(control.read(empty) == nil, "\(control.title) with no reply") }
        let settings = Readings(settings: [0x20, 0x07, 0x00, 0x01])
        expectEqual(read("Microphone volume", settings), 7)
        expectEqual(read("Volume limiter", settings), 1)
        let power = Readings(power: [0xa0, 0x1e, 0x03])
        expectEqual(read("Turn off when idle", power), 30)
        expectEqual(read("Mute light brightness", power), 3)
        var status: [UInt8] = [0xb0, 0x03, 80, 0x03, 0, 0, 0, 0x00, 0x02]
        expectEqual(read("Bluetooth when turned on", Readings(status: status)), 1)
        expectEqual(read("Game audio during Bluetooth calls", Readings(status: status)), 2)
        status[7] = 0x01
        expectEqual(read("Bluetooth when turned on", Readings(status: status)), 0)
        // The live state stays off until the headset is next turned on, so a pick wins over it.
        expectEqual(read("Bluetooth when turned on", Readings(status: status, bluetoothAtPowerOn: 1)), 1)
        expectEqual(Readings(status: status, bluetoothAtPowerOn: 1).bluetoothOn, false)
        expectEqual(read("Equaliser", Readings(equaliserName: "Focus")), 2)
        expect(read("Equaliser", Readings(equaliserName: "Made in the phone app")) == nil)
        expect(read("Microphone volume", Readings(settings: [0x20])) == nil, "short report")
    }
}
