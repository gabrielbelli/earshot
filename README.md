<p align="center"><img src="docs/icon.png" width="128" alt="Earshot icon"></p>

# Earshot

Battery, settings and audio switching for your headset, in the Mac menu bar. It was built for the SteelSeries Arctis Nova 7P and replaces SteelSeries GG there with one small app. Other headsets, from any brand, are welcome.

<p align="center"><img src="docs/screenshots/panel.png" width="720" alt="The Earshot panel with the headset's settings, and the Settings window with the microphone list"></p>

## Install

```bash
brew install gabrielbelli/tap/earshot
```

Then open Earshot from Applications and turn on Open at login in Settings. Click the icon for the headset's settings, the Lark and device switching. Right-click it for the menu. The icon stays in the menu bar. It shows the battery of each headset or Lark transmitter that is on, and off when a receiver is plugged in but the device itself is not. Needs macOS 14 or later, Apple Silicon or Intel.

Earshot is not notarised. The Homebrew cask clears the quarantine flag so macOS opens it.

## What it does

- Shows the battery of the headset and of each linked Lark transmitter, together when more than one is on. A device you are actually using is shown first. The number turns red at 15% or lower, except while the headset charges. Off means a receiver is plugged in and the device is not.
- Shows when the headset's mic is muted.
- Mutes every microphone at once, and gives each one its own level back afterwards. See [Mute](#mute).
- Switches the microphone, sound output and alert sounds down a priority list for each one. See [Audio switching](#audio-switching).
- Reads and changes the headset's settings: mic volume, volume limiter, idle power-off, mute light, EQ preset, whether Bluetooth comes on with the headset, and game audio during Bluetooth calls. It sends a setting only when you pick one, so changes made in the phone app stay.
- Shows a Hollyland Lark M2 while its receiver is plugged in: link, battery, firmware and serial for each transmitter. A linked transmitter's battery is on the menu bar icon, including while the headset is off. The report has no noise-suppression byte, so that stays out.
- Shows your devices and their batteries on a [Stream Deck](#stream-deck) (beta), and switches and mutes from there.

It talks to the dongle over USB. No driver, no background service, no account, no network. The only permission it can need is Accessibility, and only to mute through Vorssaint.

## Audio switching

Each role (microphone, sound output, alert sounds) has its own list, edited in Settings, or in the menu under Audio switching. The first ready device in the list gets the role. A Lark counts while a transmitter is linked, and only for the microphone. A headset counts while it is on. Any other device counts while it is connected.

Alert sounds follow sound output until you give them their own list. Each role can be turned off under Switch automatically.

When no listed device is ready, a role goes to the device used before, to a device you choose, or stays where it is. A listed Lark receiver with no transmitter linked, or a listed headset that is off, gives silence, so Earshot moves the role off it, even with Don’t switch.

A device you pick by hand stays until a listed device becomes ready or stops being ready. A hand pick also ends when you change a setting under Audio switching, or when the headset turns on or off or a Lark transmitter links or unlinks, if a listed device is ready for that role. Battery changes do not count. When a device you picked goes away, the first ready device in the list takes over again.

macOS also moves the defaults by itself, and CoreAudio does not say who made a change. While a listed device is ready, Earshot puts these moves back:

- Onto a device that connected in the last few seconds.
- The microphone, onto AirPods or another Bluetooth device below the ready device in the list. macOS does this at any time, for example when an app starts to record. To use that microphone, pick it in Earshot's panel or on a Stream Deck key, or move it up the list.
- Onto a listed device that is not ready.

It treats any other move as a hand pick. Earshot's log records each decision.

## Mute

Mute all, in the panel and the menu, mutes every microphone that has a mute or volume control, and any that connects while it is on. A microphone that could not be muted is named as still live. An iPhone used through Continuity has no control and stays live; Earshot says so while it is the microphone in use.

If you use [Vorssaint](https://github.com/vorssaint/vorssaint-utils), Earshot can use its Mic Mute instead, so both always agree. Choose it in Settings, General. Earshot reads the shortcut from Vorssaint and presses it, which needs the Accessibility permission. From a Stream Deck key, Stream Deck presses it and needs the permission instead.

## Stream Deck

<p align="center"><img src="docs/screenshots/streamdeck.png" width="640" alt="Stream Deck keys: output and microphone, live and muted"></p>

The plugin is in beta. It comes with Earshot and is not in the Elgato Marketplace yet. Install it from Earshot's Settings, Stream Deck. It needs Stream Deck 7.1 or later. After an Earshot update, install it again to update it.

| Key | What it does |
| --- | --- |
| Output and microphone | Shows both, with their batteries. A press opens a picker on the other keys, or mutes, with the picker on a hold |
| Mute all microphones | Red when every microphone is muted, yellow when one is still live |
| Set device | Switches a role to one device |
| Toggle devices | Switches a role between two devices |

The picker needs the 15-key Stream Deck. The other keys work on any model.

## Device icons

Each device has a picture, in the panel, the menu bar and on the Stream Deck keys. Change it in Settings, Device Icons, or import your own PNG, JPEG or SVG. A file name that ends in `Template` follows the text colour.

## Headsets

| Headset | USB ID | Status |
| --- | --- | --- |
| Arctis Nova 7P Gen 2 | `1038:2298` | Tested |
| Arctis Nova 7P, firmware from 2026 | `1038:22a7` | Should work, untested |
| Arctis Nova 7P, original firmware | `1038:220a` | Should work, untested. Battery in 25% steps |
| Arctis Nova 7, 7X, 7 Gen 2 | various | Not supported yet. Close relatives with different settings |

Your headset's USB ID is under System Information, USB. If you own one of these, or a wireless headset from another brand, a [device report](https://github.com/gabrielbelli/earshot/issues/new?template=device-report.yml) helps more than anything else.

## Receivers

| Receiver | USB ID | Status |
| --- | --- | --- |
| Hollyland Lark M2, USB-C | `3547:0007` | Tested. Link, battery, firmware, serial |

## Other platforms

Earshot is Mac only. Elsewhere:

- Windows: [SteelSeries GG](https://steelseries.com/gg).
- Linux: [Arctis Sound Manager](https://github.com/loteran/Arctis-Sound-Manager), or [HeadsetControl](https://github.com/Sapd/HeadsetControl) on the command line. HeadsetControl also runs on Windows and macOS.
- iPhone and Android: SteelSeries Arctis Companion for [iOS](https://apps.apple.com/us/app/-/id6502297763) and [Android](https://play.google.com/store/apps/details?id=com.steelseries.arctiscompanion).

## Uninstall

```bash
brew uninstall earshot
```

Settings are in `~/Library/Preferences/com.gabrielbelli.Earshot.plist`. Pictures you imported are in `~/Library/Application Support/Earshot`. Remove the Stream Deck plugin in Stream Deck.

## Build from source

```bash
./build.sh
./scripts/test.sh
```

The first command makes `build/Earshot.app`, the second runs the tests. Both need the Xcode command line tools and nothing else.

## Help

Device reports, bug reports, opinions and pull requests are all welcome. See [CONTRIBUTING.md](CONTRIBUTING.md). The USB protocol is in [docs/protocol.md](docs/protocol.md). Changes in each release are in [CHANGELOG.md](CHANGELOG.md).

## Credits

[HeadsetControl](https://github.com/Sapd/HeadsetControl) and [Arctis Sound Manager](https://github.com/loteran/Arctis-Sound-Manager) worked out the USB protocol. Earshot reuses what they documented and none of their code.

Earshot is not affiliated with SteelSeries. Arctis and SteelSeries are their trademarks.

## Licence

[BSD 2-Clause](LICENSE).
