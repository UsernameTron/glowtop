#!/bin/bash
# Hardware reconnaissance: one read-only run that answers every open hardware question a new
# reference machine raises (SPEC.md §2.9, §5.1.4, §5.3.5, §5.4.5, §5.6.8, §5.7.2, §5.9.1, §5.11).
#
# No sudo, no root, no write outside this repository. It starts and stops only its own load
# generators (`yes`, the same generator `glowtop-probe --load` uses) and writes two files:
#
#   docs/measurements/<date>-recon.md            the report
#   docs/measurements/<date>-recon-channels.txt  every IOReport channel (group, subgroup, name, unit)
#
# Neither file carries the serial number, hardware UUID, computer or host name, an IP or MAC
# address, the home directory or the path of this checkout. They are read before anything is
# written and again at the end, and removed by exact value. Both files are built under
# build/, which git ignores, and reach docs/ only after the check has passed: a run that
# stops early, or one where an identifier survived, leaves nothing in docs/. An earlier
# report of the same day is never overwritten: the new one takes the time in its name.
#
#   scripts/hardware-recon.sh                  # a few minutes, most of it the two release builds
#   scripts/hardware-recon.sh --skip-app-build # probes only; skips the full-app build check
#   scripts/hardware-recon.sh --with-tests     # also runs the unit suite
#
#   env: GLOWTOP_SDK (path of an installed SDK to build with, in place of the default one)
set -u
cd "$(dirname "$0")/.." || exit 1

SKIP_APP_BUILD=0
WITH_TESTS=0
INVOKED_WITH=${*:+ $*}
for argument in "$@"; do
    case "$argument" in
        --skip-app-build) SKIP_APP_BUILD=1 ;;
        --with-tests) WITH_TESTS=1 ;;
        *) echo "usage: $0 [--skip-app-build] [--with-tests]" >&2; exit 2 ;;
    esac
done

[ "$(uname -s)" = Darwin ] || { echo "hardware-recon: this reads Mac hardware; run it on the Mac" >&2; exit 1; }
[ "$(id -u)" -ne 0 ] || { echo "hardware-recon: run as yourself, not root" >&2; exit 1; }

# An installed SDK can be selected without changing a system setting, as scripts/test-local.sh
# already allows. The reason it exists: the macOS 27 SDK that comes with the Command Line
# Tools alone cannot load SwiftUIMacros, so it cannot build the app, while an older installed
# SDK or full Xcode can (README, "Build from source").
CLT_SDKS=/Library/Developer/CommandLineTools/SDKs
SDK_ARGS=()
SDK_NOTE="built with the default SDK"
if [ -n "${GLOWTOP_SDK:-}" ]; then
    [ -d "$GLOWTOP_SDK" ] || { echo "recon: GLOWTOP_SDK is not a folder: $GLOWTOP_SDK" >&2; exit 2; }
    SDK_ARGS=(--sdk "$GLOWTOP_SDK")
    SDK_NOTE="built with GLOWTOP_SDK=$GLOWTOP_SDK"
fi

# After a failed build: when the log names the one cause this project has met on a new macOS,
# say so and print the command that selects each other SDK installed here. Terminal only.
sdk_advice() {
    local log=$1 default sdk printed=0
    grep -q 'SwiftUIMacros' "$log" 2>/dev/null || return 0
    if [ -n "${GLOWTOP_SDK:-}" ]; then
        echo "recon: the build log names SwiftUIMacros even with GLOWTOP_SDK set. Full Xcode is the standard setup." >&2
        return 0
    fi
    echo "recon: the build log names SwiftUIMacros, which the default SDK here cannot load." >&2
    echo "recon: install full Xcode, or run again with an older SDK that is already installed:" >&2
    default=$(cd "$(xcrun --show-sdk-path 2>/dev/null)" 2>/dev/null && pwd -P)
    for sdk in "$CLT_SDKS"/MacOSX[0-9]*.sdk; do
        [ -d "$sdk" ] && [ ! -L "$sdk" ] || continue
        [ "$(cd "$sdk" 2>/dev/null && pwd -P)" = "$default" ] && continue
        echo "recon:   GLOWTOP_SDK=$sdk scripts/hardware-recon.sh$INVOKED_WITH" >&2
        printed=1
    done
    [ "$printed" -eq 1 ] || echo "recon:   (no other SDK is installed with the Command Line Tools)" >&2
}

# The serial number and the hardware UUID must be readable, or no report could be checked
# for them. Read before anything is written.
SERIAL=$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | sed -n 's/.*"IOPlatformSerialNumber" = "\(.*\)"/\1/p')
HARDWARE_UUID=$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | sed -n 's/.*"IOPlatformUUID" = "\(.*\)"/\1/p')
if [ -z "$SERIAL" ] || [ -z "$HARDWARE_UUID" ]; then
    echo "recon: FAIL. Could not read this Mac's serial number and hardware UUID, so a report could not be checked for them. Nothing was written." >&2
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

STAMP=$(date +%Y-%m-%d)
OUT_DIR=docs/measurements
SUFFIX=""
[ -e "$OUT_DIR/$STAMP-recon.md" ] && SUFFIX="-$(date +%H%M%S)"
FINAL_REPORT="$OUT_DIR/$STAMP-recon$SUFFIX.md"
FINAL_CHANNELS="$OUT_DIR/$STAMP-recon$SUFFIX-channels.txt"
# Scratch and both drafts live under build/, inside the repository and ignored by git.
SCRATCH=build/recon-$(date +%Y%m%d-%H%M%S)
REPORT="$SCRATCH/recon.md"
CHANNELS="$SCRATCH/recon-channels.txt"
PROBE=.build/release/glowtop-probe
LOAD_PIDS=""
RUN_PID=""
WATCH_PID=""

cleanup() {
    # Only processes this script started, by pid.
    for pid in $LOAD_PIDS $RUN_PID $WATCH_PID; do kill "$pid" 2>/dev/null; done
    # The scratch directory holds the unchecked drafts. It is this script's own, under build/.
    case "$SCRATCH" in build/recon-*) rm -rf "$SCRATCH" ;; esac
}
trap cleanup EXIT
trap 'exit 130' INT TERM

mkdir -p "$SCRATCH" || exit 1
: > "$REPORT"

say() { printf '%s\n' "$*" >> "$REPORT"; }
heading() { say ""; say "## $1"; say ""; }
fence() { say '```'; cat >> "$REPORT"; say '```'; }
progress() { echo "recon: $*" >&2; }

# One command's output in a code fence; a failure is recorded as a failure, not skipped.
capture() {
    local title=$1; shift
    say "**$title**"
    say ""
    { "$@" 2>&1 || echo "(exit $?)"; } | fence
    say ""
}

# Runs one command with a time limit, because a probe that never answers must not hang the
# run. The watchdog's output is detached so nothing waits on it.
run_limited() {
    local seconds=$1 pid watchdog status; shift
    "$@" &
    pid=$!
    RUN_PID=$pid
    ( sleep "$seconds"; kill "$pid" 2>/dev/null ) > /dev/null 2>&1 &
    watchdog=$!
    WATCH_PID=$watchdog
    wait "$pid" 2>/dev/null
    status=$?
    kill "$watchdog" 2>/dev/null
    wait "$watchdog" 2>/dev/null
    RUN_PID=""
    WATCH_PID=""
    return "$status"
}

# N samples of one probe subcommand. `warming` and `unavailable` lines are kept: an
# unavailable reading with its reason is itself the answer.
probe() {
    local name=$1 count=$2 label status; shift 2
    label="glowtop-probe $name"
    [ $# -gt 0 ] && label="$label $*"
    say "**$label** (up to $count samples)"
    say ""
    run_limited 30 "$PROBE" "$name" "$@" --count "$count" > "$SCRATCH/probe.out" 2>&1
    status=$?
    { head -n $((count + 2)) "$SCRATCH/probe.out"; [ "$status" -eq 0 ] || echo "(exit $status)"; } | fence
    say ""
}

# --- header ---------------------------------------------------------------------------------

say "# Hardware recon, $STAMP"
say ""
say "Written by \`scripts/hardware-recon.sh\`. Read-only, no sudo. Identifiers removed (see the last section)."

# --- toolchain (is this Mac able to build at all?) --------------------------------------------

heading "Toolchain"
capture "sw_vers" sw_vers
capture "swift --version" swift --version
capture "xcode-select -p" xcode-select -p
capture "xcodebuild -version" xcodebuild -version
capture "SDK" xcrun --show-sdk-version
capture "SDK path" xcrun --show-sdk-path
capture "SDKs installed with the Command Line Tools" ls "$CLT_SDKS"
say "**Builds below**: $SDK_NOTE"
say ""

progress "building glowtop-probe (release)"
swift build -c release ${SDK_ARGS[@]+"${SDK_ARGS[@]}"} --product glowtop-probe > "$SCRATCH/build-probe.log" 2>&1
PROBE_BUILD=$?
say "**swift build -c release --product glowtop-probe**: exit $PROBE_BUILD, $(grep -c 'warning:' "$SCRATCH/build-probe.log") warning lines"
say ""
if [ "$PROBE_BUILD" -ne 0 ]; then
    grep -E 'error:|warning:' "$SCRATCH/build-probe.log" | head -n 40 | fence
    say ""
    say "The probe did not build, so no probe section follows. The sysctl and registry sections below still ran."
    sdk_advice "$SCRATCH/build-probe.log"
fi

if [ "$SKIP_APP_BUILD" -eq 0 ]; then
    progress "building the whole package (release); this is the slow step"
    swift build -c release ${SDK_ARGS[@]+"${SDK_ARGS[@]}"} > "$SCRATCH/build-all.log" 2>&1
    ALL_BUILD=$?
    say "**swift build -c release** (whole package, app included): exit $ALL_BUILD, $(grep -c 'warning:' "$SCRATCH/build-all.log") warning lines"
    say ""
    if [ "$ALL_BUILD" -ne 0 ] || grep -q 'warning:' "$SCRATCH/build-all.log"; then
        grep -E 'error:|warning:' "$SCRATCH/build-all.log" | sort -u | head -n 40 | fence
        say ""
    fi
    [ "$ALL_BUILD" -eq 0 ] || sdk_advice "$SCRATCH/build-all.log"
else
    say "**swift build -c release** (whole package): skipped by \`--skip-app-build\`"
    say ""
fi

if [ "$WITH_TESTS" -eq 1 ]; then
    progress "running the unit suite"
    scripts/test-local.sh > "$SCRATCH/test.log" 2>&1
    say "**scripts/test-local.sh**: exit $?"
    say ""
    { grep -E 'Test run|recorded an issue|failed|error:' "$SCRATCH/test.log" | tail -n 40; } | fence
    say ""
fi

# --- sysctl -----------------------------------------------------------------------------------

heading "sysctl"
{
    for key in hw.model hw.targettype machdep.cpu.brand_string hw.memsize hw.pagesize \
               hw.ncpu hw.logicalcpu hw.physicalcpu hw.activecpu hw.nperflevels \
               hw.cachelinesize hw.l1icachesize hw.l1dcachesize hw.l2cachesize \
               iogpu.wired_limit_mb iogpu.wired_lwm_mb vm.swapusage kern.osproductversion kern.osversion; do
        value=$(sysctl -n "$key" 2>/dev/null) && echo "$key: $value" || echo "$key: (not present)"
    done
    sysctl hw 2>/dev/null | grep -E '^hw\.perflevel[0-9]+\.'
} | fence

# --- device tree: which kernel index is which cluster ---------------------------------------

heading "Device tree: cpus"
say "One line per property that names a core's index or cluster. \`glowtop-probe topology\` below reads the same nodes."
say ""
{ ioreg -p IODeviceTree -r -n cpus -l -w0 2>&1 \
    | grep -E '\+-o |"(name|logical-cpu-id|cpu-id|cluster-type|logical-cluster-id|cluster-id|cluster-core-id|die-id|die-cluster-id)"' \
    || echo "(no cpus node or no matching properties)"; } | fence

heading "Device tree: pmgr voltage-states"
say "Key name, byte length, then the raw bytes. §5.9.1's table decoding is built from these."
say ""
{ ioreg -p IODeviceTree -r -n pmgr -l -w0 2>&1 | grep -E '"voltage-states[^"]*"' \
    | sed -E 's/^[ |]*//' \
    | awk -F' = ' '{ hex = $2; gsub(/[<>]/, "", hex); printf "%s: %d bytes: %s\n", $1, length(hex) / 2, hex }' \
    || true; } > "$SCRATCH/voltage.txt"
if [ -s "$SCRATCH/voltage.txt" ]; then fence < "$SCRATCH/voltage.txt"; else echo "(no voltage-states keys under IODeviceTree pmgr)" | fence; fi

heading "IOAccelerator PerformanceStatistics"
{ ioreg -r -c IOAccelerator -l -w0 2>&1 | grep -E '\+-o |"(PerformanceStatistics|gpu-core-count|model|IOClass)"' \
    || echo "(no IOAccelerator service)"; } | fence

heading "AppleSMC"
{ ioreg -r -c AppleSMC -w0 2>&1 | grep -E '\+-o ' || echo "(no AppleSMC service)"; } | fence

# --- power source and memory, as the system tools report them ------------------------------

heading "Power source and memory"
capture "pmset -g batt" pmset -g batt
capture "vm_stat" vm_stat

# --- displays ---------------------------------------------------------------------------------

heading "Displays"
{ system_profiler SPDisplaysDataType 2>/dev/null \
    | grep -E 'Chipset Model|Total Number of Cores|Metal Support|Display Type|Resolution|UI Looks like|Refresh Rate|Main Display|Mirror|Connection Type' \
    || echo "(system_profiler returned nothing)"; } | fence

# --- probes -----------------------------------------------------------------------------------

if [ "$PROBE_BUILD" -eq 0 ]; then
    heading "Probes"
    probe topology 1
    probe cpu 3
    probe gpu 3
    probe energy 3
    probe thermal 2
    probe frequency 3
    probe fans 3
    say "**glowtop-probe gpumem --keys**"
    say ""
    { run_limited 30 "$PROBE" gpumem --keys 2>&1 || echo "(exit $?)"; } | fence
    say ""
    probe gpumem 3
    probe devices 3
    probe memory 2

    progress "dumping IOReport channels"
    if "$PROBE" channels > "$SCRATCH/channels.jsonl" 2> "$SCRATCH/channels.err"; then
        sort -u "$SCRATCH/channels.jsonl" > "$CHANNELS"
        heading "IOReport channels"
        say "$(wc -l < "$CHANNELS" | tr -d ' ') distinct channels, all of them in \`$FINAL_CHANNELS\`. Channels per group:"
        say ""
        { sed -n 's/.*"group":"\([^"]*\)".*/\1/p' "$CHANNELS" | sort | uniq -c | sort -rn; } | fence
        say ""
        say "Channels in the groups GlowTop reads (\`Energy Model\`, \`CPU Stats\`, \`GPU Stats\`):"
        say ""
        { grep -E '"group":"(Energy Model|CPU Stats|GPU Stats)"' "$CHANNELS" || echo "(none)"; } | fence
    else
        heading "IOReport channels"
        { cat "$SCRATCH/channels.jsonl" "$SCRATCH/channels.err"; echo "(channels dump failed)"; } | fence
    fi

    # --- which kernel index is which tier, measured ---------------------------------------
    #
    # `yes` at default priority goes to the fastest cores; under `taskpolicy -b` (background
    # QoS) macOS keeps it off them. The per-index mean over 3 s says which indices each tier
    # owns, independently of what the device tree claims.

    percore_mean() {
        sed -n 's/.*"perCore":\[\([^]]*\)\].*/\1/p' "$1" | awk -F, '
            { for (i = 1; i <= NF; i++) s[i] += $i; if (NF > n) n = NF; rows++ }
            END {
                if (!rows) { print "no samples"; exit }
                for (i = 1; i <= n; i++) printf "%s%3.0f", (i > 1 ? " " : ""), 100 * s[i] / rows
                print ""
            }'
    }

    # Found on the PATH: it is in /usr/sbin, not /usr/bin, and a wrong path made every
    # background generator fail without a word, so the arm read as an idle Mac.
    TASKPOLICY=$(command -v taskpolicy 2>/dev/null || true)

    load_arm() {
        local name=$1 count=$2 mode=$3 started=0 running=0
        LOAD_PIDS=""
        while [ "$started" -lt "$count" ]; do
            if [ "$mode" = background ]; then
                [ -n "$TASKPOLICY" ] || break
                "$TASKPOLICY" -b /usr/bin/yes > /dev/null 2>&1 &
            else
                /usr/bin/yes > /dev/null 2>&1 &
            fi
            LOAD_PIDS="$LOAD_PIDS $!"
            started=$((started + 1))
        done
        sleep 1
        # A generator that is not running a second later never started.
        for pid in $LOAD_PIDS; do kill -0 "$pid" 2>/dev/null && running=$((running + 1)); done
        echo "$running" > "$SCRATCH/load-$name.count"
        run_limited 30 "$PROBE" cpu --count 30 > "$SCRATCH/cpu-$name.jsonl" 2>/dev/null
        for pid in $LOAD_PIDS; do kill "$pid" 2>/dev/null; done
        for pid in $LOAD_PIDS; do wait "$pid" 2>/dev/null; done
        LOAD_PIDS=""
        sleep 2
    }

    progress "measuring which core indices each tier owns (about 20 s)"
    FAST=$(sysctl -n hw.perflevel0.logicalcpu 2>/dev/null || echo 4)
    load_arm idle 0 default
    load_arm default "$FAST" default
    load_arm background "$FAST" background

    heading "Core index to tier, measured"
    say "Mean utilization per kernel index (percent, index 0 first) over 3 s. \`default\` runs $FAST busy loops at default priority; \`background\` runs $FAST under \`taskpolicy -b\`."
    say ""
    # One arm's row, or the plain statement that its load never ran. An arm with no load is
    # not printed as a reading of that load.
    arm_row() {
        local name=$1 wanted=$2 running
        running=$(cat "$SCRATCH/load-$name.count" 2>/dev/null || echo 0)
        if [ "$running" -lt "$wanted" ]; then
            echo "(load generators did not start: $running of $wanted running)"
        else
            percore_mean "$SCRATCH/cpu-$name.jsonl"
        fi
    }
    {
        printf 'index      '; i=0; total=$(sysctl -n hw.logicalcpu); while [ "$i" -lt "$total" ]; do printf '%3d ' "$i"; i=$((i + 1)); done; echo
        printf 'idle       '; percore_mean "$SCRATCH/cpu-idle.jsonl"
        printf 'default    '; arm_row default "$FAST"
        printf 'background '; arm_row background "$FAST"
    } | fence
    [ -n "$TASKPOLICY" ] || { say ""; say "\`taskpolicy\` was not found on the PATH, so the background arm was not run."; }

    # --- the raw power sources, at rest and under load ------------------------------------
    #
    # SPEC §5.6.3: on macOS 27 the `CPU Energy` counter stands still for whole seconds. This
    # prints what it does second by second, beside the power-management histograms, so the
    # length of a stall, the size of the catch-up and the histogram's mean over the same
    # seconds can be read off one run. Probe samples of the same seconds follow, so what
    # the provider made of them is on the same page.

    power_arm() {
        local name=$1 count=$2 loops=$3 started=0
        LOAD_PIDS=""
        while [ "$started" -lt "$loops" ]; do
            /usr/bin/yes > /dev/null 2>&1 &
            LOAD_PIDS="$LOAD_PIDS $!"
            started=$((started + 1))
        done
        [ "$loops" -eq 0 ] || sleep 2
        run_limited $((count + 30)) "$PROBE" power-sources --count "$count" > "$SCRATCH/power-$name.jsonl" 2>&1
        echo $? > "$SCRATCH/power-$name.status"
        run_limited 40 "$PROBE" energy --count 12 > "$SCRATCH/energy-$name.jsonl" 2>&1
        for pid in $LOAD_PIDS; do kill "$pid" 2>/dev/null; done
        for pid in $LOAD_PIDS; do wait "$pid" 2>/dev/null; done
        LOAD_PIDS=""
        sleep 2
    }

    power_rows() {
        local name=$1 status
        status=$(cat "$SCRATCH/power-$name.status" 2>/dev/null || echo 1)
        { cat "$SCRATCH/power-$name.jsonl"; [ "$status" -eq 0 ] || echo "(exit $status)"; } | fence
        say ""
        say "\`glowtop-probe energy\` straight after, same conditions:"
        say ""
        { cat "$SCRATCH/energy-$name.jsonl"; } | fence
        say ""
    }

    progress "reading the raw power sources at rest and under load (about 2 minutes)"
    power_arm rest 25 0
    power_arm load 25 "$FAST"

    heading "Power sources, raw"
    say "\`glowtop-probe power-sources\`: the \`Energy Model\` deltas and the power-management histograms, one line a second. A \`CPU Energy\` of 0 is a second in which the counter did not move."
    say ""
    say "**At rest** (25 samples)"
    say ""
    power_rows rest
    say "**Under load**: $FAST busy loops at default priority (25 samples)"
    say ""
    power_rows load
fi

# --- redaction --------------------------------------------------------------------------------

heading "Redaction"
say "Removed by exact value: serial number, hardware UUID, computer name, local host name, host name, every address \`ifconfig\` reports (IPv4, IPv6, MAC), the home directory path and the path of this checkout. The script then searches both files for each value and deletes them if one is found."

# What was read at the start and what is read now: an address can change during a run.
# Longest first, so a value that contains another is removed whole. Held in memory only.
SECRET_LIST=()
while IFS= read -r secret; do SECRET_LIST+=("$secret"); done < <(
    { printf '%s\n' "$IDENTIFIERS_AT_START"; identifiers; } \
        | awk 'length($0) >= 4' | sort -u | awk '{ print length($0) "\t" $0 }' | sort -rn | cut -f2-
)
if [ "${#SECRET_LIST[@]}" -eq 0 ]; then
    echo "recon: FAIL. Could not list this Mac's identifiers, so nothing could be checked. Nothing was written." >&2
    exit 1
fi

redact_file() {
    local file=$1 line secret
    [ -f "$file" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        for secret in "${SECRET_LIST[@]}"; do
            line=${line//"$secret"/[redacted]}
        done
        printf '%s\n' "$line"
    done < "$file" | sed -E 's/"primaryAddress":"[^"]*"/"primaryAddress":"[redacted]"/g' > "$file.clean"
    mv "$file.clean" "$file"
}

progress "removing identifiers"
redact_file "$REPORT"
redact_file "$CHANNELS"

LEAKED=0
for secret in "${SECRET_LIST[@]}"; do
    for file in "$REPORT" "$CHANNELS"; do
        [ -f "$file" ] || continue
        if grep -qF -- "$secret" "$file"; then LEAKED=1; fi
    done
done
if [ "$LEAKED" -ne 0 ]; then
    echo "recon: FAIL. An identifier survived redaction, so the output was deleted. Nothing was written." >&2
    exit 1
fi

# Checked: now, and only now, the two files go where they can be committed.
mkdir -p "$OUT_DIR"
mv "$REPORT" "$FINAL_REPORT"
echo "recon: wrote $FINAL_REPORT"
if [ -f "$CHANNELS" ]; then
    mv "$CHANNELS" "$FINAL_CHANNELS"
    echo "recon: wrote $FINAL_CHANNELS"
fi
echo "recon: identifiers checked, none present. Read the report once before you share it."
