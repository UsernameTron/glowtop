# Memory-first Summary verification — 2026-10-20

## Delivered locally

Summary starts with a 280-point memory card in a 908-point scrolling document.
Health, explanation, largest visible processes, four quantities, and the 60-second
pressure strip occupy separate measured bands. Process names alone may truncate;
their resident values retain space. View processes clears both filters and opens
descending Memory order. Existing PID navigation remains covered.

Performance retains allocation history, its four-color legend and separate dashed
swap key. Its CPU and memory cards have 180- and 240-point minimum heights, with
top-pinned scrolling. Growing Summary headlines relayout in the same transaction;
process rows retain PID identity and snap to separate slots on reorder.

Failed swap reads are optional throughout the model, Details, System Info,
serialization, and history. Unavailable is distinct from a measured zero. Memory
health continues to come from OS pressure, with explicit availability states.

## Automated evidence

```sh
cd /Users/cpconnor/projects/glowtop
swift build --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk -Xswiftc -warnings-as-errors
swift build -c release --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk -Xswiftc -warnings-as-errors
GLOWTOP_SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk scripts/test-local.sh -Xswiftc -warnings-as-errors
GLOWTOP_SELFCHECK=1 GLOWTOP_SELFCHECK_PNG_SUMMARY_DIRECTORY="$PWD/.build/memory-first-screenshots" GLOWTOP_SELFCHECK_PNG_PERF_DIRECTORY="$PWD/.build/memory-first-screenshots" .build/GlowTopMemoryReview.app/Contents/MacOS/GlowTopApp
scripts/check-spec-refs.sh
git diff --check
```

- Full Core suite: **458 tests in 48 suites passed**. Includes optional/zero swap,
  encoding, history gaps, process ranking/PID ties, and process freshness states.
- Final Release native self-check: **117 assertions passed**, plus overall PASS.
  Includes memory-first accessibility order, keyboard-capable controls, focus
  visibility, scroll geometry, filters/sort/PID navigation, pressure and chart gaps,
  long explanations/names, growing rate labels, and process reorder/resize slots.
- Geometry fixtures cover 840, 1172, and 1660-point detail widths in both modes;
  Summary exercises seven health/availability states at each width.
- Debug and Release builds pass with Swift warnings treated as errors. Two existing
  linker warnings remain for absent Command Line Tools Developer library/framework
  search paths. This is not a completely warning-free toolchain run.
- Specification references and whitespace checks pass.

Logs are `.build/memory-first-{build,release,tests,native}.log`.

## Native visual and interaction evidence

All twelve Summary/Performance layer exports in `.build/memory-first-screenshots/`
were inspected in Simple and Technical modes. No text/chart intersections or memory
clipping were visible. Layer exports omit native buttons; the live review app verifies
their placement separately. The narrow quick-gauge labels retain existing ellipsizing.

Live screenshots cover both modes at 1100 × 728 outer-window pixels (1100 × 700
content plus title bar), 1440 × 900, and the available wide desktop size, 1732 × 967.
Files use `live-{min,default,wide}-{simple,technical}.jpg`. Memory Details and View
processes remain separate and readable. Scrolling reaches every lower Summary card.
The minimum-size Performance view also keeps its labels, chart and legend separate.
Keyboard Tab/Return opened Memory Details and then the descending-memory process
list. Accessibility labels/order were inspected through AppKit and the native tree;
a complete spoken VoiceOver session was not performed.

The final Release executable is in `.build/GlowTopMemoryReview.app`, with a separate
`com.glowtop.MemoryReview` identifier and local ad-hoc signature. It is left open on
Summary in Simple mode. The installed app was not replaced; nothing was published.

## Visual alignment follow-up

The first version was too muted beside the existing neon dashboard. Summary now uses
the theme's memory accent for live quantities and resident values, uppercase quantity
and process labels, a bright neutral healthy headline, and a subdued memory accent
for comfortable pressure history. Missing readings remain neutral and warning/critical
states retain their established colors. Contiguous same-state pressure samples are
merged into solid spans, removing fractional-edge barcode artifacts without filling
unknown intervals or sampler stalls.

The follow-up Release build and **118 native assertions** passed. The new pressure
regression checks merged spans, preserved unknown/stale gaps, and warning/critical
colors. Existing six width/mode layout checks still pass for all seven availability
states. The Core model did not change; its prior 458-test result above remains the
latest unit-suite run. New logs are `.build/memory-style-{release,native}.log`; native
exports are in `.build/memory-style-screenshots/`. The narrow Simple and default
Technical exports were independently inspected, and the refreshed local app was
visually checked with its native buttons. The two existing linker-path warnings remain.
