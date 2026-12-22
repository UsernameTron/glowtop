GlowTop is a native macOS system monitor for Apple Silicon: a live dashboard of CPU, memory, disk, network, energy, GPU and thermals, plus pages for processes, startup items, services, connections, installed apps and disk usage. New here? Start with the [user guide](https://github.com/UsernameTron/glowtop/blob/main/docs/USER-GUIDE.md).

**The DMG is signed with a Developer ID, notarized by Apple and stapled.** macOS may still show its standard "downloaded from the Internet" confirmation on first open.

## New in 1.3: desktop Macs and large displays

1.3 was built and measured on a second machine, a Mac Studio with an M5 Max on a 5K display, running macOS 27. Everything that had quietly assumed a MacBook was found and fixed.

- **Cores are named by what the chip calls them.** A chip with super and performance cores and no efficiency cores is labelled that way in every caption, page and spoken label, and the per-core strip is drawn in its clusters, fastest first. Before, every core label on such a chip would have been wrong.
- **A layout for a large display.** From a wide window the Summary page puts its eight tiles in two rows of four and gives spare height to the charts. A first launch sizes the window to the screen it opens on. Smaller windows look as they did.
- **Two new tiles: Graphics memory and Fans.** What the GPU holds against the limit macOS allows it, and each fan's speed and share of its range. A Mac with no fans is not counted as a problem.
- **Memory in more depth.** Paging and swap rates and the compressor's ratio, as supporting figures. Processes are measured by their memory footprint, the figure Activity Monitor uses, in the Processes page, the Summary page and the Services page alike.
- **Disks and network in detail.** Each tile's Details lists every drive and every interface with its own rate, and the network footer names the interface and its link speed.
- **Power where macOS 27 stops counting.** On macOS 27 the energy counters GlowTop used to read do not move. The processor's power is now estimated from the power manager's own samples and shown with a leading `~` (`~2.1 W`), spoken as "about". Graphics power comes from the one counter that still moves. The Neural Engine shows no reading rather than a false 0 W, and the status line does not treat that as a fault. Macs whose counters still move show the counted figure with no mark, as before.
- **Plugged in, not on battery.** A Mac with no battery reports its power source and is not told about battery life.

## Fixed in 1.3

- A calibration constant (a fixed 51.8 °C) could be shown as the hottest sensor. It is now ignored, and the temperature follows the chip's die sensors.
- An empty SD card reader was counted as a drive.
- Interfaces macOS gives no name to each took a line of their own in Network Details. They now share one.
- Network rates stay right on a fast link: the byte counters macOS hands to apps are cut to 32 bits, and GlowTop now reads through a counter wrapping instead of re-warming.
- The Disks footer says `1 drive`, not `1 drives`.

## Measured on the Mac Studio

Every release check that a script can run was run on the new machine: 659 tests with none skipped, the app's own layout self-check, no network connections over ten minutes, and 30 minutes with no crash and 2.5 % memory growth. At the gated window size the app used 20 % of one core and 122 MB, against limits of 25 % and 130 MB set for that machine, and drew 59 frames a second on a 60 Hz display.

## What to know

- The GPU, Neural Engine, power, temperature, frequency, fan and graphics memory readings use private or undocumented Apple interfaces, read-only. If one is unavailable on your macOS release, its tile shows a dash instead of guessing. `GLOWTOP_DISABLE_PRIVATE=1` turns them all off.
- The processor power estimate on macOS 27 has not yet been checked against Apple's `powermetrics`. Treat it as close, not exact.
- GlowTop still makes no network connections and asks for no password or Full Disk Access.

## Requirements

macOS 14 or later, Apple Silicon. No Intel build.

## Verifying the download

```bash
shasum -a 256 -c GlowTop-1.3.0.dmg.sha256
```
