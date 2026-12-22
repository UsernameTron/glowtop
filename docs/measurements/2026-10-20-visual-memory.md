# Visual memory card — local verification

## Delivered

The 280-point Summary memory card now has a timestamped allocation trace with a fixed
physical-RAM scale, 2-point memory-accent stroke, subtle gradient and theme glow capped
at 6 points. Its header retains the full OS-pressure verdict. A short guidance line
replaces the paragraph; full explanations remain in Details and accessible help.

Three process rows retain numeric resident values and gain relative glowing bars.
All-zero readings produce empty bars; RSS is explicitly not additive. Four quantities
remain separate, and the pressure timeline has its own labelled footer/endpoints.

The presentation model carries raw resident bytes, physical capacity and timestamped
allocation observations. Chart positioning/glow are opt-in. Invalid observations and
intervals over two seconds split strokes/fills; stale history dims and has no live
endpoint. Repeated identical updates skip allocation drawing. Existing sampling and
navigation are preserved. Detailed stacked history remains in Performance.

Native pixel checks also caught an ambiguous UInt64-to-Double conversion. Explicit
numeric conversions now preserve both allocation and swap-overlay byte magnitudes;
the unit suite includes a nonzero swap-overlay regression.

## Results

- **466 tests in 49 suites passed**, including elapsed-time positioning at both sample
  cadences, partial startup history, gaps, fixed capacity, raw RSS ranking/ties,
  zero process bars, swap availability and byte magnitudes.
- **149 native assertions passed** on the final Release executable. Geometry/text
  checks cover three detail widths × two label modes × three themes × seven pressure/
  availability states. Eighteen pixel checks confirm that the known 20 GB fixture
  plots at the correct height on its 48 GB axis. Reapplying identical input leaves
  the allocation draw count unchanged. Gap, glow-bound and stale-endpoint checks pass.
- Debug and Release builds pass with Swift warnings treated as errors. The two
  previously recorded missing Command Line Tools linker search paths still warn.
- Specification-reference and whitespace checks pass.

```sh
cd /Users/cpconnor/projects/glowtop
swift build --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk -Xswiftc -warnings-as-errors
swift build -c release --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk -Xswiftc -warnings-as-errors
GLOWTOP_SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk scripts/test-local.sh -Xswiftc -warnings-as-errors
GLOWTOP_SELFCHECK=1 GLOWTOP_SELFCHECK_PNG_SUMMARY_DIRECTORY="$PWD/.build/visual-memory-screenshots" .build/GlowTopMemoryReview.app/Contents/MacOS/GlowTopApp
scripts/check-spec-refs.sh
git diff --check
```

Logs: `.build/visual-memory-{build,release,tests,native}.log`.

## Visual and interaction evidence

Eighteen native pane exports are in `.build/visual-memory-screenshots/`, covering
840/1172/1660-point detail widths, Simple/Technical labels and Neon/Classic Green/
Amber Retro themes. The width coverage conservatively matches minimum/default/wide
windows. Inspected exports show separated header, chart/glow, process bars, figures
and pressure footer; no memory clipping or overlaps were visible. The deliberately
flat fixture stays flat and its leading unobserved interval remains empty.

The separately identified, ad-hoc-signed `.build/GlowTopMemoryReview.app` contains the
final Release executable. Live keyboard Tab/Return opened Memory Details and then
Processes in descending Memory order with an empty search. The native accessibility
tree exposed health, numeric chart scale, quantities and process comparisons.

The computer-use tool timed out while returning from Processes to Summary and then
also timed out on global window inventory. A two-second native process sample showed
the review app servicing its event loop, with roughly 123 MB physical footprint;
this did not indicate an app deadlock. Consequently the final visual artifact is a
native pane render, not a newly captured whole-window screenshot. Layer exports omit
native buttons; their keyboard operation and reserved geometry were checked separately.
The installed app was not replaced and nothing was published.
