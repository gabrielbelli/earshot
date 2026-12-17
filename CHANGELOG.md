# Changelog

All notable changes to Earshot are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [2.0.0] - 2026-12-17

A new panel and Settings window, mute for every microphone, a Stream Deck plugin, and the fix for a microphone that kept moving to AirPods.

### Added

- A click on the menu bar icon opens a panel with the headset, its battery and all its settings, the Lark with the battery of each transmitter, and a button for each sound output and microphone to switch. It also has Mute all. The panel and the Settings window use Liquid Glass on macOS 26 and later.
- A Settings window with every setting from the menu, with a sidebar. The headset and the Lark each have a page. Sound Output, Microphone and Sound Effects have their device list, with drag to reorder, and the fallback. General has Open at login and the microphone mute.
- Mute all microphones. Earshot mutes every microphone with a mute or volume control, mutes devices that connect while it is on, and puts each device's own values back when it ends. A microphone that stays live is named. Mute With chooses Earshot or Vorssaint's Mic Mute, with the shortcut set in Vorssaint.
- A Stream Deck plugin, in beta, installed from Settings. It is not in the Elgato Marketplace yet. Keys: the sound output and microphone with their batteries, which opens a picker for both on the other keys, or mutes on a tap; Mute all microphones; Set device; Toggle devices.
- A picture for each device, in the panel, the menu bar and on the Stream Deck keys. Each AirPods model has its own. Device Icons in Settings changes a picture or imports one.
- `earshot://` links: `panel`, `settings/headset` and the other pages, `mute/toggle`, `mute/on`, `mute/off`, and `pick?role=output&uid=…`. A device picked this way is kept like a device picked by hand.

### Fixed

- The microphone no longer stays on AirPods or another Bluetooth device that macOS picks by itself while a higher listed device, such as a linked Lark, is ready. macOS does this at any time, for example when an app starts to record, not only when the device connects. Earshot puts the role back.
- The headset's Bluetooth setting is now called "Bluetooth when turned on", which is what the command does. Before, Earshot compared it with whether Bluetooth is on now, so a change looked as if it had failed.
- Headset settings are read back 1.7 seconds after a change. The headset ignores commands for 1.5 seconds after it saves.

### Changed

- The menu opens with a right click or Control-click on the icon. A click opens the panel.
- To use a Bluetooth microphone that is lower in the list while a higher one is ready, pick it in Earshot. A pick in macOS cannot be told from a move by macOS, and is put back. Sound output and alert sounds still keep a pick made in macOS.
- Earshot logs a line starting with `anomaly:` when a role stays off its list's first ready device for 20 seconds, when a device it set does not stay, and when it stops putting a role back. Each case is logged once.

## [1.1.1] - 2026-12-16

### Fixed

- The microphone stays on the Lark while a transmitter is linked. In 1.1.0, macOS moved the microphone onto a pair of AirPods or another device when it connected. Earshot kept that move as if you had chosen it. Earshot now puts the role back when macOS moves it onto a device that has just connected, while a listed device is ready. If you had picked a device by hand, the role goes back to that device. The device the role is put back from is not recorded as Last used.
- A role no longer stays on a Lark receiver with no transmitter linked, or on a headset that is off. Both give silence, so Earshot moves away from them, also with Don’t switch. The role goes to the fallback device or to Last used when one is connected. If not, it goes to the built-in device, or to another connected device that is not virtual or an aggregate. If there is none, it stays.
- When a device you picked by hand is unplugged, the first ready device in the list takes the role again. Before, macOS's replacement stayed.
- A device listed for one role no longer counts as listed for the others when Earshot records Last used.
- The menu bar shows the device in use first again after a default device changes. Before, the order updated only at the next battery or link change.
- Menu actions made in the first two seconds after launch no longer switch devices before the headset and the Lark have reported.
- The menu bar no longer shows "off" for a Lark receiver that has not reported yet.
- Unplugging the headset dongle before its first report now updates the routing.
- The battery percentage is no longer red while the headset charges.
- The fallback menu shows a Lark as "Lark M2", and no longer marks a connected device as not connected when it is also in the list.
- List rows show the current name of a connected device, not the placeholder saved when the list was first edited.
- The main menu shows "None" for a role with no device, not "device 0".
- The About panel text is readable in dark mode.
- The log command in CONTRIBUTING.md and the device report form uses `/usr/bin/log`. In zsh, `log` is a built-in command.

### Changed

- A device you pick by hand stays until any listed device becomes ready or stops being ready. In 1.1.0, Earshot looked only at the first ready device of each role.
- CoreAudio does not say who made a change, so a pick of a device in its first few seconds after connecting is also put back while a higher listed device is ready.
- The fallback header reads "When no listed device is available", and its options use the same capitals as the submenu.
- A Lark with no transmitter linked shows "(not linked)" in the list, as in the Lark section.
- The headset settings show "Headset is off" while it is off, and "Not available" for a value that has not been read.
- The status line says "Battery 80%" on battery, and the last menu item is "Quit Earshot".
- The menu bar icon has a VoiceOver label that names each device and its battery.
- Firmware and serial of the Lark are read when the receiver is plugged in, when a transmitter links, when the menu opens, and while a value is missing. Before, they were read every five seconds.
- A failed USB write is logged once, not every second, with one line when writes work again. A failure to open the USB devices is logged.
- The headset settings, the Lark receiver and each linked transmitter are logged once each, without placeholder values. The log shows only the last four characters of a serial number.
- Earshot puts a role back at most three times in a row. The count starts again after 30 seconds without a correction, after a route, or when a device connects.
- The menu reads the list of audio devices once each time it opens, not once for each row.
- Earshot logs one line for each default change it keeps as a hand pick. Its own writes, including a move to the fallback, are not logged as hand picks.

### Development

- A test suite with no dependencies: `./scripts/test.sh`. It covers the routing decisions, the USB report formats, the settings table and the saved lists, with invented devices and settings kept in memory. CI runs it. The CoreAudio listener code that feeds the routing decisions (`Switcher`) is not run by the tests, and is checked by hand on hardware.
- `./build.sh` treats warnings as errors, checks the version argument, and replaces the app only after a successful build. `EARSHOT_BUILD_DIR` sets the output folder.

## [1.1.0] - 2026-12-15

### Added

- Hollyland Lark M2 USB-C receiver: link, battery, firmware and serial of each transmitter. A linked transmitter's battery is shown in the menu bar.
- Separate priority lists for the microphone, sound output and alert sounds. Alert sounds follow sound output until given their own list. The single list from 1.0.0 is split once.
- A fallback for each role when nothing in its list is available: don't switch, the device used before, or a chosen device.

## [1.0.0] - 2026-10-03

### Added

- First release. Battery, settings and audio switching for the SteelSeries Arctis Nova 7P in the macOS menu bar.

[2.0.0]: https://github.com/gabrielbelli/earshot/compare/v1.1.1...v2.0.0
[1.1.1]: https://github.com/gabrielbelli/earshot/compare/v1.1.0...v1.1.1
[1.1.0]: https://github.com/gabrielbelli/earshot/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/gabrielbelli/earshot/releases/tag/v1.0.0
