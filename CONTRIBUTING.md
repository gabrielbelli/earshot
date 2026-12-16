# Contributing

Earshot is small on purpose. Help that keeps it small is the most welcome kind.

## Test your headset

This helps most, because I only own one model.

1. Install Earshot and turn the headset on.
2. Check the battery, then try a setting or two from the menu.
3. Open a [device report](https://github.com/gabrielbelli/earshot/issues/new?template=device-report.yml) with your model, its USB ID and Earshot's log:

```bash
/usr/bin/log show --last 10m --predicate 'subsystem == "com.gabrielbelli.Earshot"'
```

Use the full path `/usr/bin/log`: in zsh, the default macOS shell, `log` is a built-in command.

The log contains the names of your audio devices, such as "Alex's AirPods". Check it before you post it, and replace any name you do not want to share.

Earshot only looks for the USB IDs in `productIDs`, in `Sources/Headset.swift`. To try another model, add its ID there and run `./build.sh`.

## Adding a headset

Any brand is welcome. Earshot is built around one headset today: the USB IDs and status report are in `Sources/Headset.swift`, the settings in `Sources/Controls.swift`. A second model is the right time to split those into one file per model, so open an issue first and we can agree on the shape.

Useful sources for a new headset: [HeadsetControl](https://github.com/Sapd/HeadsetControl) covers many brands, and a USB capture of the vendor's own app shows the rest.

## Bugs, ideas and opinions

Open an issue. Short is fine. "This confused me" is a useful report.

## Pull requests

- `./build.sh` must build with no warnings. It treats warnings as errors.
- `./scripts/test.sh` must pass. It needs no hardware: the routing decisions, the USB report formats and the settings table are tested with invented devices. The CoreAudio listener code that feeds the routing decisions (`Switcher`) is not run by the tests, so check a change to it by hand on hardware. Add a test when you change one of them.
- One change per pull request.
- A new feature needs a reason someone would notice it. Removing things is welcome too.
- For anything about USB bytes, say where they came from, such as a capture, HeadsetControl or Arctis Sound Manager, and update [docs/protocol.md](docs/protocol.md).

By contributing you agree your work is released under the [BSD 2-Clause licence](LICENSE).
