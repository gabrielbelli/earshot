// The Lark M2 receiver protocol. The command set is the safety boundary: only 10, 03 and 15.

import Foundation

private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
}

/// A reply as the receiver sends it, with the report ID in front.
private func reply(_ cmd: UInt8, device: UInt8 = 0, ctl: UInt8? = nil, payload: [UInt8], declared: Int? = nil) -> [UInt8] {
    let len = declared ?? payload.count
    var bytes: [UInt8] = [0x55, 0xBB, 0xDD, cmd, ctl ?? (0x80 | device), UInt8(len >> 8), UInt8(len & 0xff)] + payload
    bytes += [UInt8](repeating: 0, count: max(0, 64 - bytes.count))
    return bytes
}

func runLarkTests() {
    test("only link, firmware and serial can be sent") {
        expectEqual(Set(LarkCommand.allCases.map(\.rawValue)), [0x10, 0x03, 0x15])
        expect(LarkCommand(rawValue: 0x09) == nil, "09 starts a firmware update")
        expect(LarkCommand(rawValue: 0x0d) == nil, "0d starts a firmware update")
        expect(LarkCommand(rawValue: 0x02) == nil)
    }

    test("request frames and their xor") {
        let cases: [(LarkCommand, UInt8, String)] = [
            (.link, 0, "55 AA DD 10 40 00 00 27"),
            (.firmware, 1, "55 AA DD 03 41 00 00 35"),
            (.serial, 2, "55 AA DD 15 42 00 00 20"),
        ]
        for (command, device, expected) in cases {
            let frame = larkRequest(command, device: device)
            expectEqual(frame.count, 64)
            expectEqual(hex(Array(frame.prefix(8))), expected)
            expect(frame[8...].allSatisfy { $0 == 0 }, "padding is zero")
        }
    }

    test("a reply is decoded with or without the report ID in the buffer") {
        let full = reply(0x10, payload: [0x01, 0x00, 0x57, 0x00, 0, 0, 0, 4, 0])
        let expected = LarkReply(command: 0x10, device: 0, payload: [0x01, 0x00, 0x57, 0x00, 0, 0, 0, 4, 0])
        expectEqual(parseLarkReply(full, reportID: 0x55), expected)
        expectEqual(parseLarkReply(Array(full.dropFirst()), reportID: 0x55), expected)
        expectEqual(parseLarkReply(reply(0x03, device: 2, payload: [1, 2, 3, 4]), reportID: 0x55)?.device, 2)
    }

    test("anything that is not a receiver reply is ignored") {
        expect(parseLarkReply([0x55, 0xBB, 0xDD, 0x10, 0x80, 0x00], reportID: 0x55) == nil, "too short")
        var header = reply(0x10, payload: [1, 0, 50, 0])
        header[1] = 0xAA
        expect(parseLarkReply(header, reportID: 0x55) == nil, "host header")
        expect(parseLarkReply(reply(0x10, ctl: 0x40, payload: [1, 0, 50, 0]), reportID: 0x55) == nil, "echo without bit 7")
        expect(parseLarkReply(reply(0x10, payload: [], declared: 49), reportID: 0x55) == nil, "length over 48")
        let short = Array(reply(0x10, payload: [1, 0, 50, 0], declared: 20).prefix(12))
        expect(parseLarkReply(short, reportID: 0x55) == nil, "length past the end")
    }

    test("link report") {
        let links = larkLinks([0x01, 0x00, 0x57, 0x00])
        expectEqual(links?.map(\.linked), [true, false])
        expectEqual(links?.map(\.battery), [87, 0])
        expectEqual(larkLinks([0x02, 0x01, 0x40, 0xFF])?.map(\.linked), [false, true], "only 01 is linked")
        expectEqual(larkLinks([0x02, 0x01, 0x40, 0xFF])?.map(\.battery), [0, 100], "clamped, and 0 when not linked")
        expectEqual(larkLinks([0, 0, 0, 0])?.map(\.linked), [false, false], "both off is still a report")
        expect(larkLinks([1, 0, 50]) == nil)
    }

    test("info lines wait for both values and keep only the end of the serial") {
        expect(infoLine("lark mic 1", version: "V2.1.0.32", serial: "") == nil)
        expect(infoLine("lark mic 1", version: "", serial: "ABCD1234") == nil)
        expectEqual(infoLine("lark mic 1", version: "V2.1.0.32", serial: "ABCD1234"),
                    "lark mic 1 V2.1.0.32, serial ending 1234")
        expectEqual(infoLine("lark receiver", version: "V2.0.0.32", serial: "12"), "lark receiver V2.0.0.32, serial ending 12")
    }
}
