# Build and release — GlowTop

## What this is

A local-only macOS desktop app, version 1.3.0 (released 2026-12-22). **No servers, no network calls from the app, no cloud resources.** CI builds and tests every pull request and every push to `main` on a GitHub-hosted macOS runner (`.github/workflows/ci.yml`). The only credential is the maintainer's notarization keychain profile, used at release time. This document exists so a second person can build, verify, and reason about the app without reading all of `SPEC.md`.

## Environment

| Item | Value |
|---|---|
| OS | macOS 14 or later (1.3.0 verified on macOS 27.2 on a Mac Studio, M5 Max; 1.2.0 on macOS 26.6) |
| Arch | Apple Silicon (`arm64`) |
| Toolchain | Xcode 27.0 / Swift 6.4; Command Line Tools Swift 6.4 also verified with the installed macOS 26.5 SDK. The local default 27 SDK cannot load `SwiftUIMacros`. `Package.swift` declares `swift-tools-version: 5.10` |
| Build system | SwiftPM (`Package.swift`) — no `.xcodeproj` in version control |
| Dependencies | None (first-party frameworks only) |
| Privileges | Unprivileged user. The app needs no root and never calls `powermetrics`; one measurement script does (see Measurement scripts) |
| Sandbox | Off, by design — the sandbox blocks `proc_listallpids` and process termination |

## Build

```bash
swift build              # must complete with zero warnings
swift build -c release   # release artifact
scripts/test-local.sh    # complete Core suite using the installed Apple Swift Testing runtime
```

`GLOWTOP_SDK=/path/to/MacOSX.sdk scripts/test-local.sh` selects an installed SDK for tests.
`scripts/hardware-recon.sh`, `scripts/studio-baseline.sh` and `scripts/package-app.sh` read the same variable for their builds.
Use `swift build --sdk /path/to/MacOSX.sdk` for the corresponding build. No global
`xcode-select` change is needed. See the [local validation record](measurements/2026-10-20-trustworthy-status.md).

## Verify a build

```bash
swift run glowtop-probe cpu | head -5            # per-core utilization, JSON lines
top -l 2 -n 0 | grep 'CPU usage' | tail -1       # cross-check: within +/-10 pts
sysctl -n hw.logicalcpu                          # must equal perCore array length
swift run GlowTopApp                             # window opens; FPS overlay (⇧⌘F) reads >= 95 % of the display's refresh (60 or 120 Hz)
ps -o rss,comm -p "$(pgrep -x GlowTopApp)"       # <= 215040 KB RSS (210 MB; 133120 KB, 130 MB, on the second reference machine; SPEC §13.1)
scripts/overhead-harness.sh 3 baseline 1440x900  # CPU gate: app <= 35 % of one core, 25 % on the second reference machine (SPEC §13.1); needs `swift build -c release`; never `ps -o %cpu`
GLOWTOP_SELFCHECK=1 swift run GlowTopApp         # ends `selfcheck: PASS`; structural pane and native accessibility checks (gate 12, SPEC §13.7)
```

Every metric provider ships a `glowtop-probe` subcommand precisely so its numbers can be checked against a system tool (`top`, `ps`, `vm_stat`, `netstat`, `sysctl`) rather than trusted.

## Measurement scripts

- `scripts/overhead-harness.sh` — the gated CPU and RSS instrument (SPEC §13.1): interleaved arms, CPU-time deltas over a fixed window, median and spread.
  `SCREEN=<index>` picks the display. A reading whose window did not take the size its arm names is marked `VOID` and the run exits 2. The summary ends with the frame rate, the display's own rate and gate 8's pass line.
- `scripts/studio-baseline.sh`: every gate reading on one Mac in one run (SPEC §13.1.14). No `sudo`. About 90 minutes, or `--quick` to skip the two 30-minute runs. Writes `docs/measurements/<date>-baseline.md`, from which the Mac's serial number, names, addresses and home directory are removed; read it once before committing. It records and does not judge.
- `scripts/pane-cost.sh` — diagnostic: CPU cost of one named page, minimized or visible. Drives the app through System Events, so the terminal needs Accessibility permission.
- `scripts/rss-profile.sh` — diagnostic: RSS, footprint and `vmmap` after a walk across several pages. Same Accessibility requirement.
- `scripts/power-baseline.sh` — package-power baseline from `powermetrics`. **Needs `sudo`; run it yourself, never from an automated session.** `--parse FILE` and `--selftest` (on `scripts/fixtures/power-baseline.log`) need no root.
- `scripts/png-diff.swift` — pixel-by-pixel PNG comparison, gate 12's render-parity instrument.
- `scripts/check-spec-refs.sh` — gate 13: every `§` citation resolves to a heading in `SPEC.md`.

## Install

End users install the notarized DMG from the GitHub releases page (see `README.md`). From source: `scripts/package-app.sh` builds `GlowTop.app` and copies it to `~/Applications`, replacing any copy already there. Ad-hoc signed by default; with `GLOWTOP_SIGN_IDENTITY` set to a Developer ID Application identity it signs with the hardened runtime, and `scripts/package-app.sh --notarize` notarizes and staples the app through the keychain profile named by `GLOWTOP_NOTARY_PROFILE` (default `glowtop-notary`) (SPEC §14.11). `scripts/make-dmg.sh` then builds `build/GlowTop-<version>.dmg` and its `.sha256` from the result.

## Operational limits

- Private APIs (IOReport, and IOKit's IOHIDEventSystem thermal sensors) can change between macOS releases. Providers wrap them so failure returns `.unavailable` and the tile renders `—`. A macOS upgrade degrading the GPU/NPU/Thermals tiles is expected behavior, not a crash.
- Write actions against the OS (process kill, launch-agent disable, service stop) require a confirmation dialog and append to `~/Library/Logs/GlowTop/actions.log`.
- The app writes nothing to disk except `~/Library/Logs/GlowTop/` (created lazily) and its `UserDefaults` domain (`com.glowtop.GlowTop`).

## Rollback / uninstall

1. Roll back: quit GlowTop and install an earlier release: its DMG from the releases page, or from source check out that release's tag and run `scripts/package-app.sh`. `v1.3.0` is the latest release; `v1.2.0` is the one before it.
2. Uninstall: delete `GlowTop.app` from `/Applications` (or `~/Applications` for a source install).
3. Optional: `rm -rf ~/Library/Logs/GlowTop` and `defaults delete com.glowtop.GlowTop` — the only two things the app leaves behind.
