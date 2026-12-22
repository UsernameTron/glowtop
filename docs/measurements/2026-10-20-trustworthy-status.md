# Trustworthy status implementation validation

Local implementation and explicitly authorized local installation only. No publication,
induced memory pressure, privileged measurement, monitored-process termination, or cache
clearing. The separate validation app was closed and relaunched to load the local fix.

## Sources and interpretation

- Memory health reads `kern.memorystatus_vm_pressure_level`. Apple's
  [XNU handler](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_memorystatus_notify.c)
  converts internal VM levels to dispatch flags before returning the sysctl. The installed
  SDK's `dispatch/source.h` defines normal `0x01`, warning `0x02`, critical `0x04`.
  Unknown values and failed reads remain unknown/unavailable. This does not reconstruct
  Activity Monitor's pressure graph. Apple separately describes
  [allocation and memory pressure](https://support.apple.com/guide/activity-monitor/view-memory-usage-actmntr1004/mac).
- Allocation uses `host_statistics64`, physical memory uses `hw.memsize`, and swap uses
  `vm.swapusage`. These are supporting quantities, not alternate health verdicts.
- Neural Engine power uses private IOReport's exact `Energy Model / ANE` channel.
  Reported energy deltas in J/mJ/uJ/nJ are converted to joules and divided by actual elapsed
  seconds. No 8 W ceiling, percentage utilization, activity bands, workload identification,
  or available-capacity claim remains. Device/OS support can change. Private IOReport
  failures do not provide a permission diagnostic; the app does not invent one.
- Process energy score retains `100 × process energy increase / largest readable increase`
  for the complete update. Filtering does not renormalize it. No battery-percentage or watts
  interpretation applies.
- Normal intervals: memory/CPU 100 ms, disk/network 250 ms, GPU/frequency 500 ms,
  process/energy/thermal 1 s. Occlusion multiplies those intervals by ten.
  Staleness uses `max(2 s, 2 × effective interval)`; delta validity uses
  `max(5 s, 2 × effective interval)`. Reused samples retain their measurement timestamp.
  Failures, wake and cadence changes rebaseline delta sources.
- Memory and cooling guidance follows current OS states. Activity descriptions use a
  timestamped ten-second window and neutral colors. No desktop alerts or automatic actions
  were introduced. Numerical histories retain gaps and describe recent samples; the
  separate pressure strip uses an actual elapsed-minute window.

## Live observations

On 2026-10-20, the local memory probe returned pressure `1` for three observations.
Independent read-only `sysctl` returned `1`, physical memory `51,539,607,552` bytes,
and swap used about 527.69 MiB. `vm_stat` reported 16,384-byte pages and corresponding
active/wired/compressed page counts. Sequential observations naturally differ slightly.
The app's resident allocation was about 31.3 billion bytes while pressure was normal.
No warning or critical state was induced; those paths are fixtures.
The final live recheck still returned pressure `1`, physical memory `51,539,607,552` bytes,
and about 519.69 MiB of swap. `vm_stat` again reported 16,384-byte pages. Summary,
Performance and System Info used the same comfortable-memory interpretation.

The energy probe reported an ANE energy delta of `0 mJ` over approximately
1.007–1.009 seconds, producing a genuine `0 W` reading. Zero was distinct from the initial
warming state. This confirms plumbing and zero handling on this Mac, not ANE accuracy.
Live Details also exposed positive readings: `15 mJ / 0.995 s` displayed as `15.1 mW`,
and `1 mJ / 1.001 s` displayed as `1.0 mW`. These show the conversion and distinction
from zero, not independent measurement of the hardware's power.
The existing September CPU/GPU powermetrics capture does not calibrate active ANE power
or DRAM power; no new privileged comparison was attempted.

## Reproducible validation

The compatible installed SDK is `/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`.
The default SDK's `SwiftUIMacros` plugin is missing. Initially the full suite could not
compile because the installed Command Line Tools cannot resolve `XCTest`. This blocker
is resolved: all 448 test cases now use Apple's installed Swift Testing runtime, retaining
the original case names, coverage, tolerances and fixtures. The serialized parent suite
preserves assumptions around environment flags and live sampling. No substitute XCTest
framework, downloaded dependency or system-wide toolchain change was introduced.
`scripts/test-local.sh` explicitly loads the installed `libTestingMacros.dylib`, which
Command Line Tools ships in a subdirectory its default discovery does not search.

```sh
cd /Users/cpconnor/projects/glowtop
swift build --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk -Xswiftc -warnings-as-errors
swift build -c release --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk -Xswiftc -warnings-as-errors
GLOWTOP_SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk scripts/test-local.sh -Xswiftc -warnings-as-errors
GLOWTOP_DISABLE_PRIVATE=1 GLOWTOP_SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk scripts/test-local.sh --filter PrivateAPITests
scripts/check-spec-refs.sh
```

`scripts/check-interpretations.swift` is a supplementary executable linked to the actual
Debug Core object. It exercises deterministic simulated counters, timestamps and OS states.
It does not replace the full suite, hardware validation, or an accuracy certification. Its header
contains the compile/run command. Pane self-checks additionally inspect actual AppKit
accessibility children, controls, values, stable identity, refresh rate, scrolling geometry,
historical colors and chart gaps.

## Results

- Debug and Release builds passed with the 26.5 SDK and Swift warnings treated as errors.
  The linker still warns about two absent Command Line Tools library/framework search paths.
- The **full 448-case Core suite passed** using Apple Swift Testing (47 suites, zero
  failures; one explicit private-API-disabled conditional skip). A separate fresh-process
  `GLOWTOP_DISABLE_PRIVATE=1` run passed all four Private API cases, including that skipped
  path. Case-name comparison against the pre-migration manifest confirmed all 448 cases
  remain present. Two old expectations were corrected for §4.11: cadence changes explicitly
  rebaseline and recover, and numeric history retains warming gaps before valid 0–1 samples.
- All **122 supplementary simulated interpretation checks** passed. They cover pressure
  transitions/recovery, allocation independent of health, missing/stale/unknown/denied data,
  timestamped history, source failures/rebaselining, occlusion cadence, power units/zero/tiny
  values, and relative energy-score ties/filtering.
- All **96 native/render/menu assertions** passed (83 pane assertions), including actual
  AppKit accessibility groups/values,
  stable identity, one-second value coalescing, scroll/resize geometry, native Details
  buttons activated with Space and Return, pressure-history colors, and energy-score text.
  New regressions verify that keyboard focus reveals an offscreen Details button, that
  long Details text reaches its final paragraph, and that updates preserve reading position.
  The additional final `PASS` line is a summary, not another assertion.
- Specification-reference validation and `git diff --check` passed.
- Rendered Simple, Technical, Performance, Power & Freq, Memory Details and Neural Engine
  Details views were inspected. The dark theme and existing accent palette remain.
  Pane exports omit the shell banner and native Details buttons; popover exports show
  their scrollable viewport, not all text at once.
  Live Summary, Performance and Power & Freq accessibility trees exposed current values,
  units and states; the overall status continued updating after navigation.
- A live startup check uncovered invalid layer geometry during an early tiny layout.
  The finite/nonempty geometry guards and tiny-to-normal layout regressions now pass;
  the review app subsequently launched and navigated successfully.

## Live keyboard and accessibility follow-through

Restarting the desktop host recovered its native UI automation service. The remaining
checks ran against a separate `.build/GlowTopValidation.app`, not the installed user app.

- Simple and Technical Summary exposed readable values and units for the gauges and cards.
  Memory retained its OS-pressure headline and neutral allocation quantities.
- Tab and Shift–Tab reached the real Memory and Neural Engine Details buttons. Space and
  Return opened their selectable text, and Escape returned focus to the opening button.
  Sampling and the overall status clock continued while the popovers were open.
- Neural Engine Details exposed the exact IOReport channel, original energy units, actual
  interval, power, sample age and limitations. Command–Down reached the final paragraph;
  the text remained scrolled there through live updates. An earlier check used the wrong
  macOS end-of-document shortcut; the native text sizing did not require a change.
- Resizing from 1440 × 900 to about 1143 × 729 uncovered a real focus-visibility defect:
  Tab could focus the clipped Neural Engine Details button without revealing it. The new
  native regression failed before the fix and passed after adding `scrollToVisible` on
  accepted focus. Live Tab then moved the scrollbar and visibly revealed the button.
  Return opened its popover, Escape restored focus, and resizing back retained focus and
  valid card geometry.
- Performance exposed per-core values, recent processor history and the same memory state.
  Power & Freq exposed frequency/power values and its recorded-sample count. System Info's
  memory headline agreed with Summary and Performance.
- Both process label modes showed **Energy score**, without `%`. Command–F search and Tab
  into the filtered table worked. Filtering to the validation app preserved the full-update
  scale: the single row displayed scores below 100, with explanatory scale text and help.
  No process actions were invoked.

**Remaining limits:** No validation blocker remains for the requested builds, full suite,
native accessibility-tree inspection or live keyboard checks. This was not a VoiceOver
speech/user-navigation trial. The implementation validation did not change system settings;
the later VoiceOver attempt and local installation are recorded below.
Active Neural Engine power remains uncalibrated, and unavailable/denied/stale/pressure
transition paths were simulated where they could not be safely produced on this Mac.

Build logs, fixture logs, live probe JSON and rendered PNGs are local artifacts under
`.build/`. Neither passing fixtures nor screenshots certify private telemetry accuracy.

## Operator follow-through and local installation

Connor subsequently requested a VoiceOver speech/navigation trial. VoiceOver was temporarily
enabled, with speech unmuted and its existing caption-panel preference enabled. The desktop
tools did not capture spoken output or establish VoiceOver cursor navigation. Connor then
stopped the trial and requested moving on; VoiceOver was confirmed off. No speech-navigation
pass is claimed, and no further VoiceOver tests were run.

On 2026-10-20 Connor explicitly authorized installing the updated build locally. The Release
configuration was rebuilt with the compatible 26.5 SDK, assembled with the existing icon and
Info.plist, ad-hoc signed, and installed at `~/Applications/GlowTop.app`. The prior installation
was preserved under `.build/local-install-37rasxbu/Previous-GlowTop.app`. The installed signature
verified, its executable checksum matched the staged bundle, and the app launched with live
readings and the new Summary status, memory headline and Neural Engine power. Installation
record: `.build/local-install-37rasxbu/install-record.json`. No notarization submission,
publication, version change, tag, or remote write occurred.
