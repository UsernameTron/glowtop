# Changelog

Full notes for each release are on the [releases page](https://github.com/UsernameTron/glowtop/releases).

## 1.3.0 (2026-12-22)

- Built and measured on a Mac Studio (M5 Max, 5K display, macOS 27): cores named by the chip's own tiers, a wide layout for large displays, Graphics memory and Fans tiles, memory and per-device disk and network detail, and process memory by footprint.
- On macOS 27, processor power is an estimate marked `~`, because the energy counters no longer move there. See [`docs/release-notes-v1.3.0.md`](docs/release-notes-v1.3.0.md).

## 1.2.0 — 2026-09-21

- The dashboard opens in **Simple mode**: plain labels, a one-word verdict per reading, a one-sentence status bar and hover explanations. `View › Use Technical Labels` restores the engineering view.
- Includes the fixes from 1.1.1 to 1.1.3. See [`docs/release-notes-v1.2.0.md`](docs/release-notes-v1.2.0.md).

## 1.1.x — 2026-09

- 120 fps charts on Core Animation, five new pages (Performance, Power & Freq, Connections, Installed Apps, Disk Space), confirmed write actions, Developer ID signing and notarization.
