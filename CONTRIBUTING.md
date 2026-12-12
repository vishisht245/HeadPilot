# Contributing to HeadPilot

Thanks for helping! Bug reports, headset compatibility notes, gesture-tuning data, and pull requests are welcome.

## Getting set up

```bash
git clone https://github.com/vishisht245/HeadPilot.git
cd HeadPilot
make run     # builds build/HeadPilot.app and launches it
make install # installs to /Applications/HeadPilot.app
make test    # runs unit & app tests (requires Xcode XCTest)
```

Requirements: macOS 15+, Command Line Tools or Xcode 16+, and head-tracking headphones (plus `bin/sony-head-tracker-macos` for Android Head Tracker HID devices).

macOS ties Accessibility permission to the app's code signature. Both `Makefile` and `scripts/build-app.sh` embed a stable designated requirement (`identifier "io.github.vishisht245.HeadPilot"`), and `scripts/build-app.sh` automatically uses an *Apple Development* / *Developer ID* certificate when available.

## Where things live

| Path | What |
|---|---|
| `Sources/HeadPilotCore` | Pure, unit-tested logic: pointer mapping, smoothing, gesture/dwell detection, Smart Assist, hold-key chords, settings |
| `Sources/HeadPilot/Services` | macOS integrations: Android HID bridge, CoreMotion, CGEvent, IOBluetooth, CoreAudio, MediaPlayer, hot keys, AX probe |
| `Sources/HeadPilot/AppController.swift` | Pipeline coordinator connecting motion streams → pointer/gestures/Smart Assist → synthetic input |
| `Sources/HeadPilot/Views` | SwiftUI & SceneKit UI: Settings, Guided Tour, 3D headset model, updater |
| `Sources/HeadPilot/HeadPilotApp.swift` | Native menu bar (`NSStatusItem` / `NSMenu`) controller & window host |
| `scripts/` | App bundling, icon vector renderer (`make-icon.swift`), release & signing helpers |

## Guidelines

- Put deterministic math and state machines in `HeadPilotCore` with unit tests in `Tests/HeadPilotCoreTests`.
- Keep HeadPilot local and private: no analytics, and no network calls outside the optional release checker in `Services/UpdateChecker.swift`.
- Run tests and `swift build` before opening a PR.
- To capture Guided Tour screenshots into a folder, run:
  `open build/HeadPilot.app --env HEADPILOT_SNAPSHOT_DIR=/tmp/shots`

## Reporting bugs

Include the output of **Settings › Shortcuts & General › Diagnostics › Copy diagnostics**. It captures Accessibility trust, active motion source, Bluetooth audio focus, and sample telemetry without exposing personal screen or input contents.
