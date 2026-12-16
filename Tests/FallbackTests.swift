// Where a role goes when nothing in its list is ready.

import CoreAudio
import Foundation

private let dongle: AudioObjectID = 10
private let builtIn = FallbackCandidate(id: 40, builtIn: true)
private let usb = FallbackCandidate(id: 50)
private let loopback = FallbackCandidate(id: 70, virtualOrAggregate: true)
private let previous: AudioObjectID = 30
private let named: AudioObjectID = 60

private func target(_ fallback: Fallback, current: AudioObjectID = dongle, silent: Bool,
                    previous: AudioObjectID? = nil, named: AudioObjectID? = nil,
                    live: [FallbackCandidate] = [usb, builtIn]) -> AudioObjectID? {
    Routing.fallbackTarget(fallback, current: current, silent: silent ? [current] : [],
                           previous: previous, named: named, live: live)
}

func runFallbackTests() {
    test("Don't switch still leaves a silent dongle") {
        expectEqual(target(.none, silent: true, previous: previous), previous)
        expectEqual(target(.none, silent: true), builtIn.id, "built-in first")
        expectEqual(target(.none, silent: true, live: [usb]), usb.id)
    }

    test("Don't switch keeps an ordinary device") {
        expect(target(.none, current: 41, silent: false, previous: previous) == nil)
    }

    test("Last used") {
        expectEqual(target(.previous, current: 41, silent: false, previous: previous), previous)
        expect(target(.previous, current: 41, silent: false) == nil, "nothing to go back to: stay")
        expectEqual(target(.previous, silent: true), builtIn.id, "a silent dongle is still left")
    }

    test("a named device, or Last used when it is missing") {
        let device = Fallback.device(uid: "u", name: "n")
        expectEqual(target(device, current: 41, silent: false, previous: previous, named: named), named)
        expectEqual(target(device, current: 41, silent: false, previous: previous), previous)
        expect(target(device, current: 41, silent: false) == nil)
    }

    test("no write when the target is already in use") {
        expect(target(.previous, current: previous, silent: false, previous: previous) == nil)
    }

    test("escape never picks a virtual or aggregate device") {
        expectEqual(Routing.escape([loopback, usb]), usb.id)
        expect(Routing.escape([loopback]) == nil)
        expect(Routing.escape([]) == nil)
        expectEqual(Routing.escape([loopback, usb, builtIn]), builtIn.id)
        expect(target(.none, silent: true, live: [loopback]) == nil, "nowhere live: stay")
    }

    test("a silent Last used or named device is never the target") {
        let silentHeadset: AudioObjectID = 20
        let device = Fallback.device(uid: "u", name: "n")
        // Last used is another silent device: leave for a live one instead.
        expectEqual(Routing.fallbackTarget(.previous, current: dongle, silent: [dongle, silentHeadset],
                                           previous: silentHeadset, named: nil, live: [usb, builtIn]), builtIn.id)
        expectEqual(Routing.fallbackTarget(.none, current: dongle, silent: [dongle, silentHeadset],
                                           previous: silentHeadset, named: nil, live: [usb, builtIn]), builtIn.id)
        expectEqual(Routing.fallbackTarget(device, current: dongle, silent: [dongle, silentHeadset],
                                           previous: nil, named: silentHeadset, live: [usb]), usb.id)
        // Last used is the silent device in use: still leave it.
        expectEqual(Routing.fallbackTarget(.previous, current: dongle, silent: [dongle],
                                           previous: dongle, named: nil, live: [usb, builtIn]), builtIn.id)
        expectEqual(Routing.fallbackTarget(device, current: dongle, silent: [dongle],
                                           previous: dongle, named: dongle, live: [usb]), usb.id)
        // On an ordinary device, a silent Last used is not a reason to move.
        expect(Routing.fallbackTarget(.previous, current: 41, silent: [silentHeadset],
                                      previous: silentHeadset, named: nil, live: [usb, builtIn]) == nil)
    }
}
