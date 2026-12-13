<p align="center">
  <img src="docs/icon.png" width="116" alt="HeadPilot icon">
</p>

<h1 align="center">HeadPilot</h1>

<p align="center">
  <b>Turn your wireless headphones into a 120 Hz hands-free macOS mouse, scroller, and shortcut controller.</b><br>
  Unlock built-in head-tracking IMU sensors in <b>Sony WF-1000XM5, WH-1000XM5, XM6, ULT WEAR, LinkBuds, Google Pixel Buds Pro</b>, and <b>Apple Spatial</b> headsets — with zero camera, zero dongles, and 100% local processing.
</p>

<p align="center">
  <a href="https://github.com/vishisht245/HeadPilot/releases/latest/download/HeadPilot.zip"><img src="https://img.shields.io/badge/Download-HeadPilot.zip-0A84FF?style=for-the-badge&logo=apple&logoColor=white" alt="Download HeadPilot"></a>
  <a href="https://github.com/vishisht245/HeadPilot/releases/latest"><img src="https://img.shields.io/github/v/release/vishisht245/HeadPilot?style=for-the-badge&label=Release" alt="Latest release"></a>
  <a href="https://github.com/vishisht245/HeadPilot/actions/workflows/ci.yml"><img src="https://github.com/vishisht245/HeadPilot/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-111322?style=for-the-badge" alt="macOS 15+">
  <img src="https://img.shields.io/badge/license-MIT-2EA043?style=for-the-badge" alt="MIT License">
</p>

<p align="center">
  <img src="docs/screenshots/welcome.png" width="840" alt="HeadPilot Guided Tour with 3D Sony WF-1000XM5 visualization">
</p>

---

## Why HeadPilot?

Most modern wireless headphones already pack a low-latency 3-axis gyroscope/IMU inside the earcups or earbuds. Instead of leaving it unused on Mac, **HeadPilot** turns subtle head motion into a silky-smooth native macOS cursor and gesture workflow:

- **Works beyond AirPods:** Full support for **Android Head Tracker HID (`0x0020:0x00E1`)** headsets (Sony WF/WH-1000XM5 & XM6, ULT WEAR, LinkBuds, Pixel Buds Pro) alongside automatic fallback to macOS Spatial Motion.
- **No webcam or battery-draining tracking:** Uses existing Bluetooth IMU packets, pauses the 120 Hz loop when idle, and runs purely in memory on your Mac.
- **Built for real work (not a toy):**
  - **Resting stays calm:** Smart Hover only triggers on real buttons, links, tabs, Dock icons, and Finder items — never on text you are reading.
  - **Deliberate `2×` double-click** — Rest on a file to select it after about 0.8 seconds. Keep still for **2.0 seconds total**, then nod down when the indigo **`2×`** badge appears.
  - **Crisp right-click:** Flick your chin up (`≥ 7°`) to open context menus cleanly, without false triggers from downward nod rebound.
  - **Hands-off reading scroll:** Switch to **Continuous Slow** Scroll Mode (`⌃⌥S`), tilt your gaze slightly down or up (`> 5°`), and cruise comfortably through articles, PDFs, or code.

---

## Supported Headphones

| Headset / Protocol | Motion Transport | Status |
|---|---|---|
| Sony **WF-1000XM5**, **WH-1000XM5**, **ULT WEAR** | Android Head Tracker HID (`0x0020:0x00E1`) | Verified |
| Sony **WF/WH-1000XM6**, **LinkBuds**, **Google Pixel Buds Pro / Pro 2** | Android Head Tracker HID (`0x0020:0x00E1`) | Protocol compatible |
| Any TWS / Over-Ear with `#AndroidHeadTracker#` HID service | Android Head Tracker HID (`0x0020:0x00E1`) | Bridge compatible |
| macOS Spatial Audio Motion headphones | macOS `CMHeadphoneMotionManager` (Auto) | Automatic fallback |

---

## Guided Tour & Smart Controls

On first launch, a 5-step Guided Tour verifies permissions, previews your connected headset in live 3D (`WF-XM5`, `WH-XM5`, `WH-XM4`), tunes nod amplitude to your natural movement, and lets you test clicks, `2×` double-click, and chin-up right-click inside a safe practice sandbox.

<p align="center">
  <img src="docs/screenshots/tryit.png" width="420" alt="Interactive click, 2x hold-nod, and right-click calibration sandbox">
  <img src="docs/screenshots/done.png" width="420" alt="HeadPilot gesture and shortcut cheat sheet">
</p>

### Head Pointer & Gestures

Open the [offline gesture guide](docs/gestures.html) locally or choose **Gesture Guide** in the HeadPilot menu. It includes motion previews, searchable controls and conflict rules.

**Quick nod or chin hold?** Dip and return in one motion to click. A sustained dip cancels pending clicks and the 2× badge through the return to neutral. Settle for 0.2 seconds before another gesture. Use `⌃⌥C` to reset your posture if needed. Start and drop a drag with `⌃⌥D`. Hover and nods stay off during a drag.

| Input | Default Action | Smart Behavior |
|---|---|---|
| Turn head | Move cursor (120 Hz) | Relative velocity mapping across multiple monitors; precision damping `< 14°/s` |
| Hover (~0.8s) | Single left click | Targets clickable UI, links, Dock & Finder items (`TargetKind`), ignoring body text |
| Nod down | Left click | Restores cursor to settled pre-nod anchor (`CursorHistory`) so clicks stay on target |
| Hold 2.0s → Nod down | `2×` Double click | Charges an indigo `2×` badge on Finder/list items after hover select so next nod opens |
| Nod up (`≥ 7°` chin flick) | Right click | Clean upward-impulse guard rejects downward-nod overshoot |
| Tilt head right / left | Next / Previous track | Fires OS media keys cleanly without hijacking Now Playing focus |
| Shake head | Pause / resume tracking | Deliberate 4-swing check prevents accidental triggers while glancing |

**Tuning clicks** — In Settings › Clicks & Gestures, set Nod to Left click to use the chin-up and `2×` shortcuts. The minimum hold time counts from when the pointer settles. With hover enabled, HeadPilot allows at least 0.9 seconds after the hover action before showing `2×`. The menu shows the total hold time.

The `2×` badge requires a confirmed target such as a Finder item or list row, even if you allow hover clicks anywhere. If motion drops out or you use a hold-key shortcut, move the pointer again to start a fresh hover.

### Smart Controls

Use **Test gestures safely** in pointer mode to try your bindings with live headphone motion. Each prompt checks for missed or multiple actions. The hover step uses a virtual target. Desktop actions resume when the panel closes. While dragging, the menu bar shows **Drop ⌃⌥D** and head clicks stay disabled.

- **Fine aiming** in Pointer adjusts smoothing with speed, estimates tremor and drift in memory, and gently steers inside small controls identified by Accessibility. Each adjustment has its own switch.
- **Personal calibration** samples 30 seconds of resting, turning and nodding. Use the keyboard or mouse to review, apply or cancel the suggestions. The quality panel shows sample frequency, timing variation and gaps.
- **App profiles** follow the front app. Browse and Media replace tilt bindings. Precision slows movement and disables magnetic assistance. Reading and Focus turn off hover and the 2× badge. Optional edge scrolling works in Reading.
- **Radial menu** opens with `⌃⌥M`. Look left, up or right for 0.45 seconds to choose, or down to cancel. The optional three-second rest trigger replaces hover and the 2× badge.
- **Double nod** replaces the 2× badge and waits up to 0.58 seconds before sending a single click. Other options include longer hover timing during drift, idle pause and modifier tools for precision (`⇧`) and clutch (`⌃⇧`).
- **macOS Shortcuts** run by name. Enter a trusted shortcut in Smart Controls and map Run macOS Shortcut in Clicks & Gestures.

### Scroll Mode (`⌃⌥S`) & Hold-Key Shortcuts

| Shortcut / Mode | Action | Notes |
|---|---|---|
| **`⌃⌥S`** | Toggle **Scroll Mode** | Defaults to **Continuous Slow** (gaze down/up `> 5°` to cruise smoothly); optional **Move with head** |
| **`⌘⇧` + Turn head** | Previous / Next track | Dedicated hold-key track skip without interrupting cursor aim |
| **`⌥` + Look up / down** | Volume Up / Down | Smooth continuous volume adjustment |
| **`⌃` + Turn head** | Switch macOS Spaces | Rapid hands-free Space switching |
| **`⌘⌥` + Look up / down** | Zoom In / Zoom Out | Quick `⌘+` / `⌘-` in browsers, editors, and PDFs |
| **`⌃⌥T` · `⌃⌥C` · `⌃⌥D` · `⌃⌥R`** | Global shortcuts | Pause/resume · Recenter & zero posture · Start/drop drag · Right-click |

---

## Install & Build

### Option 1: Download App Release
1. Download [`HeadPilot.zip`](https://github.com/vishisht245/HeadPilot/releases/latest/download/HeadPilot.zip) and drag **`HeadPilot.app`** into `/Applications`.
2. Right-click → **Open** on first launch if Gatekeeper asks (open-source ad-hoc/self-signed builds).
3. To use **Android Head Tracker HID** headsets (Sony WF/WH-1000XM5, ULT WEAR, Pixel Buds Pro), place [`sony-head-tracker-macos`](https://github.com/NicholasSlattery/sony-head-tracker) inside `/Applications/HeadPilot.app/Contents/Resources/sony-head-tracker-macos` (or `bin/sony-head-tracker-macos` when building from source).

### Option 2: Build from Source (`macOS 15+`)

```bash
git clone https://github.com/vishisht245/HeadPilot.git
cd HeadPilot

# Optional for Sony / Pixel / Android Head Tracker HID headsets:
# Place or build sony-head-tracker-macos at bin/sony-head-tracker-macos (gitignored)

# Build HeadPilot.app and install to /Applications
make install

# Or run directly from build/HeadPilot.app
make run
```

With Xcode installed, you can also run the full test suite and universal release builder:

```bash
make test      # runs HeadPilotCoreTests & HeadPilotAppTests
make app       # universal arm64 + x86_64 signed bundle via SwiftPM
make icon      # regenerates Resources/AppIcon.icns and docs/icon.png
```

---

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

For protocol notes on Android Head Tracker HID (`0x0020:0x00E1`), OpenTrack packet decoding, and coordinate normalization, see [docs/HEAD_TRACKING_PROTOCOL.md](docs/HEAD_TRACKING_PROTOCOL.md).

---

## FAQ

<details>
<summary><b>Does Sony WF-1000XM5 / WH-1000XM5 head tracking actually work on macOS?</b></summary>

Yes. Even though macOS `CMHeadphoneMotionManager` is restricted to Apple spatial audio silicon, Sony WF/WH-1000XM5 (and newer Android Spatial headsets like ULT WEAR & Pixel Buds Pro) expose standard Bluetooth Android Head Tracker HID reports (`0x0020:0x00E1`). HeadPilot activates and reads that stream locally through `sony-head-tracker-macos` on an exclusive loopback UDP port.
</details>

<details>
<summary><b>Why aren't my headphones streaming motion even when Bluetooth shows Connected?</b></summary>

Bluetooth headsets generally send head-tracking reports only to the device currently holding audio focus. Open **Control Center › Sound** (or keep *Route Mac sound output to headphones* enabled in Settings) so your headphones are your Mac's active output rather than still playing from your phone.
</details>

<details>
<summary><b>How do I grant or refresh macOS Permissions after a local rebuild?</b></summary>

Under **System Settings › Privacy & Security**, approve **Accessibility** (pointer/click/scroll synthesis) and **Input Monitoring** (Bluetooth HID sensor stream). Local builds embed a stable designated requirement (`io.github.vishisht245.HeadPilot`) so rebuilds usually keep your permission. If macOS gets stuck on an older signature, remove HeadPilot (`−`) in Accessibility and add it back.
</details>

<details>
<summary><b>Does HeadPilot send telemetry, use the camera, or hijack Spotify buttons?</b></summary>

No camera, no cloud, zero analytics. And headphone tap/button hijacking is **off by default** so your earbuds keep controlling Spotify/Apple Music directly while HeadPilot uses head tilts or `⌘⇧` + head turn for media skips.
</details>

---

## Contributing & Troubleshooting

Bug reports, headset compatibility notes, and PRs are welcome (see [CONTRIBUTING.md](CONTRIBUTING.md)). Open **Settings › Shortcuts & General › Diagnostics** and click **Copy diagnostics** to inspect Bluetooth state, HID bridge status, audio focus, and live packet rate.

## Credits & Acknowledgments

HeadPilot builds directly on open-source work by generous authors and contributors:

- **[Muhammad Afham (`m-afham`)](https://github.com/m-afham)** & **[`AirCursor`](https://github.com/m-afham/AirCursor)** contributors (including [`Su`](https://github.com/m-afham/AirCursor/pull/1) for the self-AX hit-testing fix) — pioneered the original macOS head-tracking pointer architecture, relative velocity smoothing, Smart Hover Click (`ClickableProbe`), nod-calibration Guided Tour, and Ed25519 self-updater (MIT License).
- **[Nicholas Slattery (`NicholasSlattery`)](https://github.com/NicholasSlattery)** & **[`sony-head-tracker`](https://github.com/NicholasSlattery/sony-head-tracker)** — reverse-engineered and open-sourced the Bluetooth Android Head Tracker HID (`0x0020:0x00E1`) protocol and macOS OpenTrack bridge enabling Sony WF/WH-1000XM5 and third-party spatial headsets on macOS (MIT License).

## License

[MIT](LICENSE) © [Vishisht Goutam](https://github.com/vishisht245) and HeadPilot contributors, incorporating MIT-licensed code from [`AirCursor`](https://github.com/m-afham/AirCursor) and [`sony-head-tracker`](https://github.com/NicholasSlattery/sony-head-tracker).

<sub>WF-1000XM5, WH-1000XM5, WF/WH-1000XM6, ULT WEAR, and LinkBuds are trademarks of Sony Corporation. Pixel Buds is a trademark of Google LLC. macOS and AirPods are trademarks of Apple Inc. HeadPilot is an independent open-source project.</sub>
