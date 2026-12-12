# Android Head Tracker HID & Motion Protocol Notes

## How macOS Spatial Motion vs. Android Head Tracker HID Differ

macOS's native `CMHeadphoneMotionManager` only exposes headsets with Apple spatial-motion silicon. Third-party Bluetooth headphones (Sony WF/WH-1000XM5, XM6, ULT WEAR, LinkBuds, Google Pixel Buds Pro, etc.) expose their 3-axis IMU sensors over the open **Android Spatial Audio Head Tracker HID** profile over Bluetooth ACL.

## Android Head Tracker HID Discovery (`sony-head-tracker-macos`)

Compatible headsets expose HID usage page/usage with `#AndroidHeadTracker#`:

1. **HID Collection:**
   - Usage Page: `0x0020` (Sensor)
   - Usage: `0x00E1` (Custom / Android Head Tracker)
2. **Feature Activation:**
   - Power State `0x0851` -> Full Power (`1`)
   - Reporting State `0x0841` -> All Events (`1`)
   - Report Interval `0x030E` -> 10–20 ms
3. **Localhost UDP Stream:**
   - Rotation Vector `0x0544` is decoded to Euler degrees and published by the bundled `sony-head-tracker-macos` bridge to an ephemeral loopback port (`127.0.0.1:<port>`) bound exclusively by `SonyHeadphoneMotionService`.
4. **Canonical Coordinate Frame:**
   `OpenTrackPacket.decode` normalizes OpenTrack UDP packets into `HeadPilotCore`'s canonical frame (`+yaw` = turn left, `+pitch` = look up, `+roll` = tilt right) by negating yaw and roll so pointer math, 3D visualization, and tilt controls stay identical across hardware.

## Why Playback Button Hijacking Is Off by Default

`StemControlService` intercepts headphone play/pause/skip presses by claiming macOS **Now Playing** via `MPRemoteCommandCenter` + `MPNowPlayingInfoCenter`. While claimed, macOS routes media events to HeadPilot instead of Spotify, Apple Music, or browsers. Because most users control playback with head tilts (`Next` / `Previous`) or `⌘⇧` hold-key shortcuts, **Intercept headphone tap / button presses as clicks** defaults to `false` in **Settings › Clicks & Gestures**.

## Troubleshooting

- **Cursor does not move when wearing headphones:**
  1. Check the menu bar status line (or **Settings › Setup / Diagnostics**).
  2. Set **Control Center › Sound** output to your headphones so Bluetooth audio/HID stays active on this Mac instead of another paired phone.
  3. Confirm **HeadPilot** (`io.github.vishisht245.HeadPilot`) is enabled under **System Settings › Privacy & Security › Accessibility** and **Input Monitoring**.
- **Idle CPU / battery:**
  HeadPilot's 120 Hz frame loop runs strictly while tracking is enabled and IMU packets are arriving.
- **Bridge log:**
  Bridge discovery and reconnection logs are written privately (`0600`, symlink-safe) to `~/Library/Logs/HeadPilot/sony-head-tracker.log`.
