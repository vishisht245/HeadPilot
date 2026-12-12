<p align="center">
  <img src="docs/icon.png" width="128" alt="HeadPilot icon">
</p>

<h1 align="center">HeadPilot</h1>

<p align="center">
  <b>Hands-free head-tracking mouse &amp; gesture control for macOS.</b><br>
  Works with Sony WF/WH-1000XM5 &amp; XM6, ULT WEAR, LinkBuds, Google Pixel Buds Pro, and other Android Head Tracker HID &amp; macOS Spatial headsets.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B-0A84FF?style=for-the-badge&logo=apple&logoColor=white" alt="macOS 15+">
  <img src="https://img.shields.io/badge/Head_Tracking-Android_HID_%26_Spatial-111322?style=for-the-badge" alt="Android HID & Spatial">
  <img src="https://img.shields.io/badge/license-MIT-2EA043?style=for-the-badge" alt="MIT License">
</p>

## Overview

**HeadPilot** turns head-tracking IMU sensors in your wireless headphones into a responsive 120 Hz macOS cursor, scroll engine, and shortcut controller. Everything runs locally on your Mac with zero cameras, zero dongles, zero accounts, and zero telemetry.

On first launch, an interactive 5-step **Guided Tour** configures permissions, previews your headset in 3D, calibrates nod depth, and lets you test single clicks, `2×` double-clicks, and right-clicks live.

### Supported Headphones

| Device / Protocol | Transport | Status |
|---|---|---|
| Sony WF-1000XM5, WH-1000XM5, ULT WEAR | Android Head Tracker HID (`0x0020:0x00E1`) | Verified |
| Sony WF/WH-1000XM6, LinkBuds, Pixel Buds Pro / Pro 2 | Android Head Tracker HID (`0x0020:0x00E1`) | Protocol compatible |
| Any TWS / Over-Ear implementing Android Head Tracker HID | Android Head Tracker HID (`0x0020:0x00E1`) | Bridge compatible |
| macOS Spatial Audio Motion headsets | macOS `CMHeadphoneMotionManager` (Auto) | Automatic fallback |

## Features & Default Controls

### Head Pointer & Gestures *(all remappable in Settings)*

| Input | Default Action | Notes |
|---|---|---|
| Turn head | Move cursor | Smooth relative velocity mapping across all displays |
| Hover (rest ~0.8s) | Single left click | Fires only on clickable controls & items (buttons, links, tabs, Dock, Finder icons & labels), never plain text |
| Nod down | Left click | Restores the cursor to its settled pre-nod anchor so clicks stay on target |
| Hold 2.0s → Nod down | `2×` Double click | After Hover single-click selects a file, folder, or control, the `2×` badge arms your next downward nod to double-click |
| Nod up (`≥ 7°` chin flick) | Right click | Clean upward flick opens context menus without disturbing normal downward nods |
| Tilt head right / left | Next track / Previous track | Controlled directly via OS media keys (without hijacking Now Playing) |
| Shake head | Pause / resume tracking | Remappable to pause, recenter, click, or disable |

### Smart Assist *(toggleable in Menu Bar › Smart Assist & Settings)*
- **Nod negation:** Damps sharp vertical nod onset and freezes brief post-click rebound so single and double clicks land accurately.
- **Hover ~0.8s → Hold 2s `2×` double-click:** Keeps plain reading text completely untouched, fires Hover Single-Click first (~0.8s), then charges `2×` over clickable items/files so a downward nod at 2s+ double-clicks cleanly.
- **Crisp upward right-click guard:** Requires a clean upward chin flick (`≥ 7°` with minimal downward pre-dip) so rebound after downward nods never misfires.
- **Precision aim:** Smoothly attenuates micro-movements (`< 14°/s`) and slows slightly over interactive controls while keeping wide head turns fast.
- **Pause while typing:** Freezes cursor drift automatically while you type (ignoring HeadPilot's own shortcuts).

### Scroll Mode (`⌃⌥S`)
Press **`⌃⌥S`** (or toggle **Scroll Mode** in the menu bar) to switch between Pointer Mode and Scroll Mode:
- **Continuous slow *(default)*:** Look slightly down or up (`~5°` past your neutral posture) and hold comfortably to glide smoothly without repetitive nodding. Return upright to stop, or press `⌃⌥C` to re-zero posture.
- **Move with head:** Direct velocity scrolling that moves only while your head turns or nods.

### Hold-Key Shortcut Modes
Hold modifier keys while turning or looking with your head to control apps hands-free:

| Hold | Head Motion | Action |
|---|---|---|
| **`⌘⇧`** | Turn left / right | Previous / next track |
| **`⌥`** | Look up / down | Volume up / down |
| **`⌃`** | Turn left / right | Previous / next Space |
| **`⌘⌥`** | Look up / down | Zoom in (`⌘+`) / zoom out (`⌘-`) |

### Global Shortcuts

| Shortcut | Action |
|---|---|
| `⌃⌥T` | Pause / resume head tracking |
| `⌃⌥S` | Toggle Scroll Mode |
| `⌃⌥C` | Recenter cursor and recalibrate neutral tilt/scroll pose |
| `⌃⌥D` | Start / drop drag |
| `⌃⌥R` | Right-click at cursor |
| `⌘,` | Open Settings |

## Architecture

```
Android Head Tracker HID (BT HID)      macOS Spatial Motion (CoreMotion)
              │                                       │
              ▼                                       ▼
    sony-head-tracker-macos                HeadphoneMotionService
  (exclusive localhost UDP port)                      │
              └───────────────┬───────────────────────┘
                              ▼
                  HeadphoneMotionCoordinator
                              │  MotionSample (canonical yaw, pitch, roll)
                              ▼
                        HeadPilotCore
           - MotionDifferentiator (deg/s)
           - GestureDetector (nod down/up, shake, tilt)
           - SmartAssist (nod negation, 2x arming, precision aim)
           - HoldKeyDetector & ContinuousScrollTracker
           - PointerMapper + PointerSmoother (120 Hz)
           - DwellDetector (Accessibility TargetKind hit-test)
                              │
                              ▼
                  EventSynthesizer (CGEvent)
```

For protocol notes on Android Head Tracker HID discovery and coordinate normalization, see [docs/HEAD_TRACKING_PROTOCOL.md](docs/HEAD_TRACKING_PROTOCOL.md).

## Build & Install

To enable Sony / Pixel / Android Head Tracker HID devices, place [`sony-head-tracker-macos`](https://github.com/NicholasSlattery/sony-head-tracker) at `bin/sony-head-tracker-macos` (`bin/` binaries are gitignored).

```bash
git clone https://github.com/vishisht245/HeadPilot.git
cd HeadPilot

# Build HeadPilot.app and install to /Applications
make install

# Or build and run from build/HeadPilot.app
make run
```

With Xcode installed, you can also run the full test suite or universal release build:

```bash
make test      # runs HeadPilotCoreTests & HeadPilotAppTests
make app       # universal arm64 + x86_64 signed bundle via SwiftPM
make icon      # regenerates Resources/AppIcon.icns and docs/icon.png
```

## Permissions

On first launch, **HeadPilot** opens the Guided Tour to walk through one-time macOS permissions under **System Settings › Privacy & Security**:
1. **Accessibility** — Required to synthesize cursor movement, single/double/right clicks, scrolling, and keyboard shortcuts.
2. **Bluetooth / Input Monitoring** — Required when reading the Bluetooth HID sensor stream for Android Head Tracker headsets.
3. **Motion** *(optional)* — Only used if manually switching to macOS Spatial Motion.

Local `Makefile` and script builds apply a stable designated requirement (`identifier "io.github.vishisht245.HeadPilot"`) so local rebuilds normally preserve your existing Accessibility permission.

## Contributing & Troubleshooting

Bug reports and PRs are welcome (see [CONTRIBUTING.md](CONTRIBUTING.md)). Open **Settings › Shortcuts & General › Diagnostics** and click **Copy diagnostics** to inspect Bluetooth connection, HID bridge, audio focus, and sample health.

## Credits & Acknowledgments

HeadPilot builds directly on open-source work by generous authors and contributors:

- **[Muhammad Afham (`m-afham`)](https://github.com/m-afham)** & **[`AirCursor`](https://github.com/m-afham/AirCursor)** contributors (including [`Su`](https://github.com/m-afham/AirCursor/pull/1) for the self-AX hit-testing fix) — pioneered the original macOS head-tracking pointer architecture, relative velocity smoothing, Smart Hover Click (`ClickableProbe`), nod-calibration Guided Tour, and Ed25519 self-updater (MIT License).
- **[Nicholas Slattery (`NicholasSlattery`)](https://github.com/NicholasSlattery)** & **[`sony-head-tracker`](https://github.com/NicholasSlattery/sony-head-tracker)** — reverse-engineered and open-sourced the Bluetooth Android Head Tracker HID (`0x0020:0x00E1`) protocol and macOS OpenTrack bridge enabling Sony WF/WH-1000XM5 and third-party spatial headsets on macOS (MIT License).

## License

[MIT](LICENSE) © [Vishisht Goutam](https://github.com/vishisht245) and HeadPilot contributors, incorporating MIT-licensed code from [`AirCursor`](https://github.com/m-afham/AirCursor) and [`sony-head-tracker`](https://github.com/NicholasSlattery/sony-head-tracker).

<sub>WF-1000XM5, WH-1000XM5, WF/WH-1000XM6, ULT WEAR, and LinkBuds are trademarks of Sony Corporation. Pixel Buds is a trademark of Google LLC. macOS is a trademark of Apple Inc. HeadPilot is an independent open-source project.</sub>
