# Roomier Summary and memory instrument — local verification

Date: 2026-10-22. Scope: the approved 360-point memory card and Summary readability plan.

## Delivered behavior

- Memory remains first, at 360 points, with a larger fixed-capacity allocation history and reserved text/graphic bands.
- Allocated is a 32-point value beside physical capacity. A raw-byte capacity bar includes compressed memory within allocation; invalid compositions suppress the bar and zero remains zero.
- Compressed, Reclaimable and Swap use 26-point values and 13-point labels. Process names/values use 13/14 points with a 300–340-point comparison panel.
- Summary uses its own spacing and typography profile. Compact defaults remain in use by Performance and Power & Freq.
- Below 1120 points of content width, busiest processes move below gauges and CPU. All twelve rows remain, at 20-point pitch, with measured numeric columns.
- The document height follows wrapped headings/footers and responsive rows; scrolling remains top-pinned.
- Repeated capacity updates and unchanged memory geometry skip layer writes. Tile-row measurements are cached by width and visible text. Full-name tooltips retain their hover delay during steady sampling.
- Provider schedules, timestamp gaps, OS-pressure health, process ranking/navigation, and optional swap semantics remain unchanged.

## Automated verification

- Full local Core suite: 469 tests in 49 suites passed, including three new raw-capacity/compression/freshness cases.
- Native suite: 152 assertions plus the overall result passed. The checks include 7 memory states × 3 pane widths × 2 label modes × 3 themes, text measurements, disjoint regions/glow bounds, numeric process columns, responsive height, keyboard controls, accessibility, existing PID navigation, and memory-sort filter reset.
- New capacity checks cover nine combinations: real allocation, real zero, missing/zero capacity, allocation beyond capacity, compression beyond allocation, stale, warming and unavailable.
- One thousand identical live memory updates produce no additional allocation or capacity draws. Timing is recorded in the native log; this is a component cache check, not an end-to-end system benchmark.
- Debug and release builds use Swift warnings as errors. Existing linker warnings refer to absent Command Line Tools search paths; no new Swift warnings are accepted.
- Specification reference check and whitespace/diff check passed.

Commands, from the repository root:

```sh
swift build --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk -Xswiftc -warnings-as-errors
swift build -c release --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk -Xswiftc -warnings-as-errors
GLOWTOP_SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk scripts/test-local.sh -Xswiftc -warnings-as-errors
GLOWTOP_SELFCHECK=1 .build/release/GlowTopApp
scripts/check-spec-refs.sh
git diff --check
```

Logs: `.build/roomier-build.log`, `.build/roomier-release.log`, `.build/roomier-tests.log`, `.build/roomier-native.log`, and `.build/roomier-native-final.log`.

## Native render evidence

The AppKit/QuartzCore renderer exported 144 PNGs under `.build/roomier-summary-screenshots/`: 18 full-minute baseline renders and 126 state variants. Pane widths are 840, 1172 and 1660 points, covering minimum/default/wide layout conditions. Both label modes and all three themes are represented.

Inspected examples include the minimum Neon warning, default Classic Green critical, wide Amber stale, minimum Amber unknown, default Neon warming, and wide Classic Green unavailable states. Baseline screenshots verify genuine flat history across the full minute. These fixture renders omit native button subviews; native control behavior is checked separately.

The review bundle is `.build/GlowTopMemoryReview.app`, signed locally for review. Installation, pushing and publication are outside this delivery.

## Live review

The refreshed release bundle was opened through native UI controls. Tab and Return opened
Memory Details; the live text exposed current allocation, source age, compression inclusion,
reclaimable limits and the successful swap reading. Accessibility exposed the new numeric
capacity description and relative process comparisons.

The user switched to Performance during the next keyboard check, so further UI actions
yielded to the user. Window-size/theme/state coverage above comes from native fixture renders
and layout checks, rather than claiming every combination was driven in the live window.
