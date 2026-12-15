<p align="center"><img src="docs/icon.png" width="128" alt="Earshot icon"></p>

# Earshot

Battery, settings and audio switching for your headset, in the Mac menu bar. It was built for the SteelSeries Arctis Nova 7P and replaces SteelSeries GG there with one small app. Other headsets, from any brand, are welcome.

<p align="center"><img src="docs/screenshots/menu.png" width="720" alt="Earshot's menu"></p>

## Install

```bash
brew install gabrielbelli/tap/earshot
```

Then open Earshot from Applications and turn on Open at Login in its menu. The icon stays in the menu bar. It shows the battery of each headset or Lark transmitter that is on, and off when a receiver is plugged in but the device itself is not. Needs macOS 14 or later, Apple Silicon or Intel.

Earshot is not notarised. The Homebrew cask clears the quarantine flag so macOS opens it.

## What it does

- Shows the battery of the headset and of each linked Lark transmitter, together when more than one is on. A device you are actually using is shown first. The number turns red at 15%. Off means a receiver is plugged in and the device is not.
- Shows when the mic is muted.
- Switches the microphone, sound output and alert sounds down a priority list for each one. You edit the order in the menu. A Lark counts while a transmitter is linked, a headset while it is on, and any other device while it is connected. Alert sounds follow sound output until you give them their own order. When nothing in a list is available, that role can go back to the last device, a device you choose, or stay put. Each role can be turned off.
- Reads and changes the headset's settings: mic volume, volume limiter, idle power-off, mute light, EQ preset, Bluetooth, and game audio during Bluetooth calls. It sends a setting only when you pick one, so changes made in the phone app stay.
- Shows a Hollyland Lark M2 while its receiver is plugged in: link, battery, firmware and serial for each transmitter. A linked transmitter's battery is on the menu bar icon, including while the headset is off. The report has no noise-suppression byte, so that stays out.

It talks to the dongle over USB. No driver, no background service, no account, no network, no permission prompts.

<p align="center"><img src="docs/screenshots/settings.png" width="720" alt="Headset settings"></p>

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

Settings are in `~/Library/Preferences/com.gabrielbelli.Earshot.plist`.

## Build from source

```bash
./build.sh
```

That makes `build/Earshot.app`. It needs the Xcode command line tools and nothing else.

## Help

Device reports, bug reports, opinions and pull requests are all welcome. See [CONTRIBUTING.md](CONTRIBUTING.md). The USB protocol is in [docs/protocol.md](docs/protocol.md).

## Credits

[HeadsetControl](https://github.com/Sapd/HeadsetControl) and [Arctis Sound Manager](https://github.com/loteran/Arctis-Sound-Manager) worked out the USB protocol. Earshot reuses what they documented and none of their code.

Earshot is not affiliated with SteelSeries. Arctis and SteelSeries are their trademarks.

## Licence

[BSD 2-Clause](LICENSE).
