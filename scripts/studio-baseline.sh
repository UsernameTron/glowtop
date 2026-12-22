#!/bin/bash
# Re-baseline on a reference machine: one run that takes the readings SPEC.md §14.12's last
# phase asks for and writes them down. It judges nothing. Every number goes into the report
# beside the gate it belongs to (SPEC.md §13.7), and the rulings are the maintainer's.
#
# No sudo, no root, no write outside this repository. It starts and stops only processes it
# launched itself, by pid. It needs a logged-in desktop session, because the gates are about
# a window on a display.
#
#   scripts/studio-baseline.sh            # about 90 minutes, unattended after the first one
#   scripts/studio-baseline.sh --quick    # builds, tests, self-check, harness; skips the
#                                         # two 30-minute runs (gates 3, 7 and 10)
#
#   env: SCREEN (display index, default 0), ROUNDS (harness rounds, default 3),
#        WORKING_SIZE (WxH for the second harness arm; default is the size the window opens at),
#        GLOWTOP_SDK (path of an installed SDK to build with, in place of the default one)
#
# What it writes:
#   docs/measurements/<date>-baseline.md   the report, safe to commit
#   build/baseline-<stamp>/                raw logs, not committed (build/ is ignored)
#
# The report is written under build/ and moved into docs/ only at the end, after it has been
# checked for this Mac's identifiers. A run that stops early leaves nothing in docs/. An
# earlier report of the same day is never overwritten: the new one takes the time in its name.
#
# The report carries no serial number, hardware UUID, computer or host name, address, home
# directory or the path of this checkout. It is built from named values; those identifiers
# are read before anything is measured and again at the end, removed by exact value as
# scripts/hardware-recon.sh does, and the report stays under build/ if one survives. The
# process probe's line, which names running programs, is not copied into it.
#
# While it runs it holds a `caffeinate -d -i` assertion, so the display does not sleep and
# the screen does not lock under a window that is being measured (lessons log, 2026-09-04).
# The assertion belongs to this script and ends with it. No power setting is changed.
#
# Leave the Mac alone while it runs. Ambient load is recorded, not controlled (§13.7.1).
set -u
cd "$(dirname "$0")/.." || exit 1

QUICK=0
INVOKED_WITH=${*:+ $*}
for argument in "$@"; do
    case "$argument" in
        --quick) QUICK=1 ;;
        *) echo "usage: $0 [--quick]" >&2; exit 2 ;;
    esac
done

[ "$(uname -s)" = Darwin ] || { echo "baseline: this measures a Mac; run it on the Mac" >&2; exit 1; }
[ "$(id -u)" -ne 0 ] || { echo "baseline: run as yourself, not root" >&2; exit 1; }

# An installed SDK can be selected without changing a system setting, as scripts/test-local.sh
# already allows. The reason it exists: the macOS 27 SDK that comes with the Command Line
# Tools alone cannot load SwiftUIMacros, so it cannot build the app, while an older installed
# SDK or full Xcode can (README, "Build from source").
CLT_SDKS=/Library/Developer/CommandLineTools/SDKs
SDK_ARGS=()
SDK_NOTE="built with the default SDK"
if [ -n "${GLOWTOP_SDK:-}" ]; then
    [ -d "$GLOWTOP_SDK" ] || { echo "baseline: GLOWTOP_SDK is not a folder: $GLOWTOP_SDK" >&2; exit 2; }
    SDK_ARGS=(--sdk "$GLOWTOP_SDK")
    SDK_NOTE="built with GLOWTOP_SDK=$GLOWTOP_SDK"
fi

# After a failed build: when the log names the one cause this project has met on a new macOS,
# say so and print the command that selects each other SDK installed here. Terminal only.
sdk_advice() {
    local log=$1 default sdk printed=0
    grep -q 'SwiftUIMacros' "$log" 2>/dev/null || return 0
    if [ -n "${GLOWTOP_SDK:-}" ]; then
        echo "baseline: the build log names SwiftUIMacros even with GLOWTOP_SDK set. Full Xcode is the standard setup." >&2
        return 0
    fi
    echo "baseline: the build log names SwiftUIMacros, which the default SDK here cannot load." >&2
    echo "baseline: install full Xcode, or run again with an older SDK that is already installed:" >&2
    default=$(cd "$(xcrun --show-sdk-path 2>/dev/null)" 2>/dev/null && pwd -P)
    for sdk in "$CLT_SDKS"/MacOSX[0-9]*.sdk; do
        [ -d "$sdk" ] && [ ! -L "$sdk" ] || continue
        [ "$(cd "$sdk" 2>/dev/null && pwd -P)" = "$default" ] && continue
        echo "baseline:   GLOWTOP_SDK=$sdk scripts/studio-baseline.sh$INVOKED_WITH" >&2
        printed=1
    done
    [ "$printed" -eq 1 ] || echo "baseline:   (no other SDK is installed with the Command Line Tools)" >&2
}

SCREEN=${SCREEN:-0}
ROUNDS=${ROUNDS:-3}
DAY=$(date +%Y-%m-%d)
STAMP=$(date +%Y%m%d-%H%M%S)
RAW=build/baseline-$STAMP
REPORT=$RAW/report.md
FINAL=docs/measurements/$DAY-baseline.md
[ -e "$FINAL" ] && FINAL=docs/measurements/$DAY-baseline-$(date +%H%M%S).md
APP=.build/release/GlowTopApp
PROBE=.build/release/glowtop-probe
APP_PID=""
PROBE_PID=""
WATCHDOG_PID=""
HARNESS_PID=""
AWAKE_PID=""
NAP_PID=""

cleanup() {
    # Only processes this script started, by pid.
    local pid
    for pid in "$APP_PID" "$PROBE_PID" "$WATCHDOG_PID" "$HARNESS_PID" "$AWAKE_PID" "$NAP_PID"; do
        [ -n "$pid" ] && kill "$pid" 2>/dev/null
    done
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# A sleep the INT and TERM traps can cut short. bash runs a trap only when the foreground
# command returns, so a plain `sleep 1800` held a stop request for half an hour.
nap() {
    sleep "$1" &
    NAP_PID=$!
    wait "$NAP_PID" 2>/dev/null
    NAP_PID=""
}

# --- this Mac's identifiers, before anything is written ---------------------------------------
# The serial number and the hardware UUID must be readable, or no report could be checked
# for them. Addresses and names are read now and again at the end, because they can change
# in ninety minutes.

SERIAL=$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | sed -n 's/.*"IOPlatformSerialNumber" = "\(.*\)"/\1/p')
HARDWARE_UUID=$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | sed -n 's/.*"IOPlatformUUID" = "\(.*\)"/\1/p')
if [ -z "$SERIAL" ] || [ -z "$HARDWARE_UUID" ]; then
    echo "baseline: FAIL. Could not read this Mac's serial number and hardware UUID, so a report could not be checked for them. Nothing was measured." >&2
    exit 1
fi

identifiers() {
    printf '%s\n' "$SERIAL" "$HARDWARE_UUID"
    scutil --get ComputerName 2>/dev/null
    scutil --get LocalHostName 2>/dev/null
    hostname 2>/dev/null
    hostname -s 2>/dev/null
    ifconfig 2>/dev/null | awk '$1 == "ether" { print $2 } $1 == "inet" { print $2 } $1 == "inet6" { sub(/%.*/, "", $2); print $2 }' \
        | grep -v -E '^(127\.0\.0\.1|::1|fe80::1)$'
    printf '%s\n' "$HOME" "/Users/$(id -un)" "$PWD" "$(pwd -P)"
}
IDENTIFIERS_AT_START=$(identifiers)

mkdir -p "$RAW"
: > "$REPORT"

say() { printf '%s\n' "$*" >> "$REPORT"; }
heading() { say ""; say "## $1"; say ""; }
row() { say "| $1 | $2 |"; }
progress() { echo "baseline: $*" >&2; }

# CPU seconds and resident size for one pid, as the harness reads them: never `ps -o %cpu`.
cpu() {
    ps -o time= -p "$1" | awk -F: '{ if (NF == 3) s += $1 * 3600 + $2 * 60 + $3; else s += $1 * 60 + $2 }
                                   END { printf "%.2f", s }'
}
rss_mb() { ps -o rss= -p "$1" 2>/dev/null | awk '{ printf "%.1f", $1 / 1024 }'; }
median() { sort -n | awk '{ a[NR] = $1 } END { if (NR) print a[int((NR + 1) / 2)] }'; }

launch() {  # launch <log> [VAR=value]...
    local log=$1; shift
    env GLOWTOP_LOG_FPS=1 "$@" "$APP" > "$log" 2>&1 &
    APP_PID=$!
}
stop_app() {
    [ -n "$APP_PID" ] && { kill "$APP_PID" 2>/dev/null; wait "$APP_PID" 2>/dev/null; }
    APP_PID=""
    nap 3
}
alive() { [ -n "$APP_PID" ] && kill -0 "$APP_PID" 2>/dev/null; }

# Whether the session is locked. A locked screen shows no window, whatever the app draws.
screen_state() {
    if ioreg -n Root -d1 2>/dev/null | grep -q '"CGSSessionScreenIsLocked" = Yes'; then
        echo "locked"
    else
        echo "not locked"
    fi
}

# What the app itself said about being seen: `occluded=` at launch, how many frame-rate
# lines it printed, and how many of those said the window was not visible.
seen() {  # seen <log>
    local log=$1 occluded lines hidden
    occluded=$(grep -m1 'window on screen' "$log" | sed -n 's/.* occluded=\([a-z]*\).*/\1/p')
    lines=$(grep -c '^fps' "$log")
    hidden=$(grep -c '^fps.*visible no$' "$log")
    echo "occluded=${occluded:-not reported} at launch; $lines frame-rate lines, $hidden of them not visible; screen $(screen_state) at the end"
}

# Keep the display awake for as long as this script lives. A process-scoped assertion that
# ends with the script; nothing is written to any power setting.
if command -v caffeinate > /dev/null 2>&1; then
    caffeinate -d -i -w $$ > /dev/null 2>&1 &
    AWAKE_PID=$!
fi

say "# Baseline, $DAY"
say ""
say "Written by \`scripts/studio-baseline.sh\`. Readings only: no gate is ruled on here."

# --- the machine ------------------------------------------------------------------------------

heading "Machine"
say "| | |"
say "|---|---|"
row "Model" "$(sysctl -n hw.model 2>/dev/null)"
row "Chip" "$(sysctl -n machdep.cpu.brand_string 2>/dev/null)"
row "Logical cores" "$(sysctl -n hw.logicalcpu 2>/dev/null)"
row "Memory" "$(sysctl -n hw.memsize 2>/dev/null | awk '{ printf "%.0f GB", $1 / 1073741824 }')"
row "macOS" "$(sw_vers -productVersion) ($(sw_vers -buildVersion))"
row "Swift" "$(swift --version 2>&1 | head -1)"
row "SDK" "default $(xcrun --show-sdk-version 2>/dev/null); $SDK_NOTE"
row "Power" "$(pmset -g batt 2>/dev/null | head -1)"
row "Commit" "$(git rev-parse --short HEAD 2>/dev/null) on $(git rev-parse --abbrev-ref HEAD 2>/dev/null)$([ -n "$(git status --porcelain --untracked-files=no 2>/dev/null)" ] && echo ', with uncommitted changes to tracked files')"
row "Screen at the start" "$(screen_state)"
row "Display kept awake" "$([ -n "$AWAKE_PID" ] && echo 'yes, by a caffeinate assertion this run holds' || echo 'no: caffeinate was not found')"

# --- gate 1: build ----------------------------------------------------------------------------

heading "Gate 1: build"
progress "building (debug, warnings as errors)"
if swift build ${SDK_ARGS[@]+"${SDK_ARGS[@]}"} -Xswiftc -warnings-as-errors > "$RAW/build-debug.log" 2>&1; then
    say "Debug build with warnings as errors: clean."
else
    say "Debug build with warnings as errors: **FAILED**. Last lines:"
    say ""; say '```'; tail -15 "$RAW/build-debug.log" >> "$REPORT"; say '```'
fi
progress "building (release)"
if swift build -c release ${SDK_ARGS[@]+"${SDK_ARGS[@]}"} > "$RAW/build-release.log" 2>&1; then
    say "Release build: done."
else
    echo "baseline: release build failed, so nothing can be measured. See $RAW/build-release.log. No report was written to docs/." >&2
    grep -E 'error:' "$RAW/build-release.log" | sort -u | head -n 10 >&2
    sdk_advice "$RAW/build-release.log"
    exit 1
fi

# --- gate 4: tests, with no skips -------------------------------------------------------------

heading "Gate 4: unit suite, no skips"
progress "running the unit suite"
scripts/test-local.sh > "$RAW/tests.log" 2>&1
TEST_STATUS=$?
say '```'
grep -E 'Test run with|recorded an issue|error:' "$RAW/tests.log" | tail -12 >> "$REPORT"
say "(exit $TEST_STATUS)"
say '```'

# --- gate 12: the native self-check -----------------------------------------------------------

heading "Gate 12: native self-check"
progress "running the native self-check"
GLOWTOP_SELFCHECK=1 .build/debug/GlowTopApp > "$RAW/selfcheck.log" 2>&1
SELFCHECK_STATUS=$?
SELFCHECK_SUMMARY=$(grep '^selfcheck: ' "$RAW/selfcheck.log" | tail -1)
say '```'
say "PASS lines: $(grep -c ' PASS$' "$RAW/selfcheck.log")"
say "Lines with FAIL anywhere in them: $(grep -c ' FAIL' "$RAW/selfcheck.log")"
grep ' FAIL' "$RAW/selfcheck.log" | head -20 >> "$REPORT"
say "${SELFCHECK_SUMMARY:-No summary line: the self-check did not run to its end.}"
say "(exit $SELFCHECK_STATUS)"
say '```'

# --- every probe ------------------------------------------------------------------------------

heading "Probes"
say "Three samples from each \`glowtop-probe\` subcommand; the last is shown. A reading that"
say "is unavailable says why, and that is a result, not a failure of this run."
say ""
for name in topology cpu memory disk network process gpu npu energy thermal frequency fans gpumem devices; do
    # --count lets the probe end by itself, which is what flushes its output. The watchdog
    # is for a probe that never answers; its own output is detached so nothing waits on it.
    "$PROBE" "$name" --count 3 > "$RAW/probe-$name.jsonl" 2>&1 &
    PROBE_PID=$!
    ( sleep 30; kill "$PROBE_PID" 2>/dev/null ) > /dev/null 2>&1 &
    WATCHDOG_PID=$!
    wait "$PROBE_PID" 2>/dev/null
    probe_status=$?
    kill "$WATCHDOG_PID" 2>/dev/null
    wait "$WATCHDOG_PID" 2>/dev/null
    PROBE_PID=""
    WATCHDOG_PID=""
    say "**$name** (exit $probe_status)"
    say ""; say '```'
    if [ "$name" = process ]; then
        # The line names every busy program on the Mac. It stays in the raw log.
        say "$(wc -l < "$RAW/probe-$name.jsonl" | tr -d ' ') lines, $(tail -1 "$RAW/probe-$name.jsonl" | wc -c | tr -d ' ') bytes in the last; not copied here"
    else
        # The address field is blanked by name here, whatever it holds.
        tail -1 "$RAW/probe-$name.jsonl" \
            | sed -E 's/"primaryAddress":"[^"]*"/"primaryAddress":"[redacted]"/g' \
            | cut -c1-900 >> "$REPORT"
    fi
    say '```'; say ""
done

# --- the window this Mac opens with -----------------------------------------------------------

heading "Window"
progress "reading the window GlowTop opens with"
launch "$RAW/window.log"
GEOM=""
for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    GEOM=$(grep -m1 'window on screen' "$RAW/window.log")
    [ -n "$GEOM" ] && break
    alive || break
    nap 1
done
stop_app
OPENED=$(printf '%s\n' "$GEOM" | sed -n 's/.* frame=\([0-9]*x[0-9]*\).*/\1/p')
WORKING=${WORKING_SIZE:-$OPENED}
REFRESH=$(printf '%s\n' "$GEOM" | sed -n 's/.*refresh=\([0-9]*\).*/\1/p')
if [ -n "$REFRESH" ]; then
    PASS_LINE="$(awk -v r="$REFRESH" 'BEGIN { printf "%.1f fps", r * 0.95 }') (95 % of the display's rate)"
else
    PASS_LINE="not known: the display's rate was not reported"
fi
say "| | |"
say "|---|---|"
row "Opens at" "${OPENED:-not reported} points (a saved frame if there is one, else SPEC §3.1's first-launch size)"
row "Second harness arm" "${WORKING:-none}"
row "Display refresh" "${REFRESH:-not reported} Hz"
row "Gate 8 pass line" "$PASS_LINE"
say ""
say '```'
say "${GEOM:-The app printed no geometry line within 20 seconds.}"
say '```'

# --- gates 8 and 9: the harness ---------------------------------------------------------------

heading "Gates 8 and 9: frame rate and overhead"
say "\`scripts/overhead-harness.sh\`, $ROUNDS rounds, arms rotated. 1440x900 is the size every"
say "earlier reading was taken at and the one gate 9 names. The second arm is the size this"
say "Mac opens at: recorded, not gated. A reading whose window was the wrong size, or was not"
say "visible, is marked VOID by the harness and carries no number."
say ""
ARMS=(baseline 1440x900)
[ -n "$WORKING" ] && [ "$WORKING" != 1440x900 ] && ARMS+=("$WORKING")
progress "running the overhead harness (${ARMS[*]}), about $(( ROUNDS * ${#ARMS[@]} * 90 / 60 )) minutes"
SCREEN=$SCREEN OUT="$RAW/harness" scripts/overhead-harness.sh "$ROUNDS" "${ARMS[@]}" > "$RAW/harness.log" 2>&1 &
HARNESS_PID=$!
wait "$HARNESS_PID" 2>/dev/null
HARNESS_STATUS=$?
HARNESS_PID=""
say '```'
grep '	VOID	' "$RAW/harness/readings.tsv" 2>/dev/null >> "$REPORT"
sed -n '/^summary/,$p' "$RAW/harness/readings.tsv" 2>/dev/null >> "$REPORT"
say "(harness exit $HARNESS_STATUS; 2 means at least one reading was VOID)"
say "(screen $(screen_state) when the harness ended)"
say '```'

if [ "$QUICK" -eq 1 ]; then
    heading "Gates 3, 7 and 10"
    say "Not run: \`--quick\`."
else
    # --- gates 7 and 10: one 30-minute run ---------------------------------------------------

    heading "Gates 7 and 10: no network, and 30 minutes stable"
    progress "30-minute stability run (gates 7 and 10)"
    launch "$RAW/stability.log" GLOWTOP_SCREEN="$SCREEN" GLOWTOP_WINDOW_SIZE=1440x900
    nap 30
    R0=$(rss_mb "$APP_PID"); C0=$(cpu "$APP_PID")
    # Gate 7 reads a live process once a minute for ten minutes. With the process gone or
    # lsof missing there is no reading, and an empty listing is not written down as zero.
    LSOF_MAX=0
    LSOF_READINGS=0
    : > "$RAW/lsof.txt"
    for minute in 1 2 3 4 5 6 7 8 9 10; do
        nap 57
        if command -v lsof > /dev/null 2>&1 && alive; then
            lsof_rows=$(lsof -nP -i -a -p "$APP_PID" 2>/dev/null | tee -a "$RAW/lsof.txt" | awk 'NR > 1' | wc -l | tr -d ' ')
            [ "$lsof_rows" -gt "$LSOF_MAX" ] && LSOF_MAX=$lsof_rows
            LSOF_READINGS=$((LSOF_READINGS + 1))
        fi
    done
    if ! command -v lsof > /dev/null 2>&1; then
        GATE7="not measured: lsof was not found"
    elif [ "$LSOF_READINGS" -lt 10 ]; then
        GATE7="not measured in full: $LSOF_READINGS of 10 readings before the process ended (most rows in one reading: $LSOF_MAX)"
    else
        GATE7="$LSOF_MAX at most, across 10 readings a minute apart (the gate is 0; the rows, if any, are in the raw log, not here)"
    fi
    nap 1200
    if alive; then
        R1=$(rss_mb "$APP_PID"); C1=$(cpu "$APP_PID")
        SURVIVED="yes"
    else
        R1=""; C1=""; SURVIVED="**no: the process ended before 30 minutes**"
    fi
    STABILITY_SEEN=$(seen "$RAW/stability.log")
    STABILITY_FPS=$(grep '^fps' "$RAW/stability.log" | awk '{ print $2 }' | median)
    stop_app
    say "| | |"
    say "|---|---|"
    row "Gate 7: network rows from \`lsof -nP -i\`" "$GATE7"
    row "Gate 10: alive at 30 minutes" "$SURVIVED"
    row "Resident size at 30 s" "${R0:-?} MB"
    row "Resident size at 30 min" "${R1:-?} MB"
    row "Growth" "$(awk -v a="${R0:-0}" -v b="${R1:-0}" 'BEGIN { if (a > 0 && b > 0) printf "%.1f %%", (b - a) / a * 100; else print "not measured" }') (the gate is under 10 %)"
    row "CPU over the run" "$(awk -v a="${C0:-0}" -v b="${C1:-0}" 'BEGIN { if (b > a) printf "%.1f %% of one core", (b - a) / 1770 * 100; else print "not measured" }')"
    row "Frame rate, median" "${STABILITY_FPS:-not reported} fps"
    row "Was the window visible" "$STABILITY_SEEN"

    # --- gate 3: 30 minutes with every private reader off -----------------------------------

    heading "Gate 3: private-API blackout"
    progress "30-minute blackout run (gate 3)"
    launch "$RAW/blackout.log" GLOWTOP_DISABLE_PRIVATE=1 GLOWTOP_SCREEN="$SCREEN" GLOWTOP_WINDOW_SIZE=1440x900
    nap 1800
    if alive; then SURVIVED="yes"; else SURVIVED="**no: the process ended before 30 minutes**"; fi
    BLACKOUT_FPS=$(grep '^fps' "$RAW/blackout.log" | awk '{ print $2 }' | median)
    BLACKOUT_SEEN=$(seen "$RAW/blackout.log")
    stop_app
    say "| | |"
    say "|---|---|"
    row "Alive at 30 minutes with \`GLOWTOP_DISABLE_PRIVATE=1\`" "$SURVIVED"
    row "Frame rate, median" "${BLACKOUT_FPS:-not reported} fps"
    row "Was the window visible" "$BLACKOUT_SEEN"
    say ""
    say "Not checked by this script, and part of the gate: that the public tiles show correct"
    say "numbers and the private ones show the unavailable mark. That needs a person looking at"
    say "the window during the run, or \`GLOWTOP_DISABLE_PRIVATE=1 $PROBE energy\` and its"
    say "neighbours each answering unavailable."
fi

# --- what is still a person's job -------------------------------------------------------------

heading "Still to do by hand"
say "- SPEC §13.6's cross-check table: each probe beside the system tool named for it."
say "- \`$PROBE devices\` beside \`netstat -ib\` while a large transfer runs. The kernel hands"
say "  GlowTop byte counters cut to 32 bits (SPEC §5.4.3), so this is the one check that the"
say "  rate stays right as a counter passes 4 GB."
say "- Look at the Summary pane at the size it opens with. Gate 12 asserts its geometry; it"
say "  does not look at it."
say "- Optional, under \`sudo\`, by the maintainer only: \`scripts/power-baseline.sh\`."

# --- no identifier in the report --------------------------------------------------------------
# The same rule as scripts/hardware-recon.sh: removed by exact value, longest first, and then
# checked. The report is built from named values, so this should find nothing to remove. It
# reaches docs/ only if the check passes.

SECRET_LIST=()
while IFS= read -r secret; do SECRET_LIST+=("$secret"); done < <(
    { printf '%s\n' "$IDENTIFIERS_AT_START"; identifiers; } \
        | awk 'length($0) >= 4' | sort -u | awk '{ print length($0) "\t" $0 }' | sort -rn | cut -f2-
)
if [ "${#SECRET_LIST[@]}" -eq 0 ]; then
    echo "baseline: FAIL. Could not list this Mac's identifiers, so the report could not be checked. It is in $RAW, not in docs/." >&2
    exit 1
fi
while IFS= read -r line || [ -n "$line" ]; do
    for secret in "${SECRET_LIST[@]}"; do line=${line//"$secret"/[redacted]}; done
    printf '%s\n' "$line"
done < "$REPORT" | sed -E 's/"primaryAddress":"[^"]*"/"primaryAddress":"[redacted]"/g' > "$REPORT.clean"
mv "$REPORT.clean" "$REPORT"
for secret in "${SECRET_LIST[@]}"; do
    if grep -qF -- "$secret" "$REPORT"; then
        mv "$REPORT" "$RAW/report-with-identifier.md"
        echo "baseline: FAIL. An identifier survived, so the report stays in $RAW and was not written to docs/." >&2
        exit 1
    fi
done

mkdir -p docs/measurements
mv "$REPORT" "$FINAL"
echo "baseline: wrote $FINAL"
echo "baseline: raw logs are in $RAW (not committed)"
echo "baseline: identifiers checked, none present. Read the report once before you commit it."
