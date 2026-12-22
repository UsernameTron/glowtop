#!/bin/bash
# Overhead harness — the instrument behind SPEC.md §13.1.1 and §13.7.1.
#
# Interleaved arms, CPU-time deltas over a fixed window, median and spread per arm. Also
# reports the app's RSS in MB and its growth across the window — PERF-02 and gate 10 need
# that number and nothing measured it until 2026-08-25.
#
# Gate 9 is app-process scope (SPEC.md §13.1.10, ruled 2026-08-25): the `app` and `rss`
# columns are the gated ones. `ws` and `machine` are diagnostic — the compositor cost is
# documented, not gated (§13.1.9). Whole-machine is diagnostic for a second reason too: a
# sum of `ps` cputime loses processes that exit mid-window, and the measuring session is
# itself the load (§13.7.1).
#
#   scripts/overhead-harness.sh <rounds> <arm>...
#     arm = baseline | WxH   (window frame size; pinned to one screen at a fixed origin)
#   env: SETTLE (s after launch, default 20), WINDOW (s, default 60), OUT (dir),
#        SCREEN (index into the app's screen list, default 0)
#
#   scripts/overhead-harness.sh 5 baseline 900x400 450x200
#
# Changed 2026-12-22 for a second reference machine (SPEC.md §14.12), before any reading
# was taken on it. How the app, ws, machine and rss columns are computed is untouched, and
# a run with no new variable set does what it did before. Three additions:
#   1. SCREEN picks the display. It was fixed at 0.
#   2. A reading whose window did not take the size its arm asked for is refused: the row
#      says VOID, carries no number, is left out of every median, and the run exits 2. A
#      window the screen could not hold used to be measured and reported under the arm's
#      name.
#   3. The summary gains the frame rate beside the display's own rate and gate 8's pass
#      line of 95 % of it (SPEC.md §13.7.8). The per-reading fps column is as it was.
#   4. A reading whose window was not visible is refused the same way (VOID, exit 2): the
#      app said `occluded=true`, reported no frame in the window, or reported a frame as
#      `visible no`. A display that slept or a screen that locked used to be measured as a
#      window that cost almost nothing (lessons log, 2026-09-04).
#   5. Interrupting the run stops the app it launched, by pid. It used to be left running.
set -u
cd "$(dirname "$0")/.." || exit 1
APP=.build/release/GlowTopApp
ROUNDS=${1:-5}; shift
ARMS=("$@")
SETTLE=${SETTLE:-20}
WINDOW=${WINDOW:-60}
OUT=${OUT:-harness-$(date +%Y%m%d-%H%M%S)}
SCREEN=${SCREEN:-0}
VOIDS=0
CUR_PID=""
mkdir -p "$OUT"

# Only the app this script launched, by pid.
stop_current() { [ -n "$CUR_PID" ] && kill "$CUR_PID" 2>/dev/null; CUR_PID=""; }
trap stop_current EXIT
trap 'exit 130' INT TERM

void() {  # void <arm> <round> <reason>
    VOIDS=$((VOIDS + 1))
    printf '%s\tround=%d\tVOID\t%s\n' "$1" "$2" "$3" | tee -a "$OUT/readings.tsv"
}

# CPU seconds for one pid, or for every process ('all'). ps prints M:SS.cc or H:MM:SS.cc.
cpu() {
    if [ "$1" = all ]; then ps -axo time=; else ps -o time= -p "$1"; fi \
        | awk -F: '{ if (NF == 3) s += $1 * 3600 + $2 * 60 + $3; else s += $1 * 60 + $2 }
                   END { printf "%.2f", s }'
}

# Resident set size for one pid, in KB. PERF-02 and gate 10 both need it and nothing
# measured it before; `ps -o rss=` is the same number Activity Monitor's Memory column shows.
rss() { ps -o rss= -p "$1" 2>/dev/null | awk '{ print $1 + 0 }'; }

median() { sort -n | awk '{ a[NR] = $1 } END { if (NR) print a[int((NR + 1) / 2)] }'; }

reading() {
    local arm=$1 round=$2 pid="" log ws
    log="$OUT/$arm-r$round.log"
    ws=$(pgrep -x WindowServer)
    if [ "$arm" != baseline ]; then
        GLOWTOP_SCREEN=$SCREEN GLOWTOP_LOG_FPS=1 GLOWTOP_WINDOW_SIZE=$arm "$APP" > "$log" 2>&1 &
        pid=$!
        CUR_PID=$pid
        sleep "$SETTLE"
        # Refuse a window that is not the size the arm names. The app prints its frame
        # two seconds after launch, well inside the settle.
        local got
        got=$(grep -m1 'window on screen' "$log" | sed -n 's/.* frame=\([0-9]*x[0-9]*\).*/\1/p')
        if [ "$got" != "$arm" ]; then
            void "$arm" "$round" "geometry: asked $arm on screen $SCREEN, got ${got:-no geometry line}"
            kill "$pid"; wait "$pid" 2>/dev/null; CUR_PID=""
            sleep 5
            return
        fi
        if grep -m1 'window on screen' "$log" | grep -q 'occluded=true'; then
            void "$arm" "$round" "window not visible at launch (display asleep or screen locked?)"
            kill "$pid"; wait "$pid" 2>/dev/null; CUR_PID=""
            sleep 5
            return
        fi
    fi
    local a0=0 a1=0 w0 w1 m0 m1 geom="" fps="" r0=0 r1=0
    [ -n "$pid" ] && { a0=$(cpu "$pid"); r0=$(rss "$pid"); }
    w0=$(cpu "$ws"); m0=$(cpu all)
    sleep "$WINDOW"
    [ -n "$pid" ] && { a1=$(cpu "$pid"); r1=$(rss "$pid"); }
    w1=$(cpu "$ws"); m1=$(cpu all)
    if [ -n "$pid" ]; then
        geom=$(grep -m1 'window on screen' "$log")
        fps=$(grep '^fps' "$log" | tail -n "+$SETTLE" | awk '{ print $2 }' | median)
        local frames hidden
        frames=$(grep '^fps' "$log" | tail -n "+$SETTLE" | grep -c .)
        hidden=$(grep '^fps' "$log" | tail -n "+$SETTLE" | grep -c 'visible no$')
        kill "$pid"; wait "$pid" 2>/dev/null; CUR_PID=""
        # A window nobody could see drew nothing, and its cost is not this arm's cost.
        if [ "$frames" -eq 0 ] || [ "$hidden" -gt 0 ]; then
            void "$arm" "$round" "window not visible in the measurement window: $frames fps lines, $hidden of them not visible"
            sleep 5
            return
        fi
    fi
    awk -v arm="$arm" -v r="$round" -v a0="$a0" -v a1="$a1" -v w0="$w0" -v w1="$w1" \
        -v m0="$m0" -v m1="$m1" -v win="$WINDOW" -v fps="$fps" -v geom="$geom" \
        -v r0="$r0" -v r1="$r1" 'BEGIN {
        printf "%s\tround=%d\tapp=%.2f\tws=%.2f\tmachine=%.2f\trss=%.1f\trssgrow=%.1f\tfps=%s\t%s\n",
            arm, r, (a1 - a0) / win * 100, (w1 - w0) / win * 100, (m1 - m0) / win * 100,
            r1 / 1024, (r0 > 0 ? (r1 - r0) / r0 * 100 : 0), fps, geom
    }' | tee -a "$OUT/readings.tsv"
    sleep 5
}

echo "power: $(pmset -g batt | head -1)" | tee "$OUT/context.txt"
echo "macOS: $(sw_vers -productVersion)  arms: ${ARMS[*]}  rounds: $ROUNDS  settle: ${SETTLE}s  window: ${WINDOW}s  screen: $SCREEN" | tee -a "$OUT/context.txt"

n=${#ARMS[@]}
for ((round = 1; round <= ROUNDS; round++)); do
    # Rotate the start each round so no arm always runs first or last.
    for ((i = 0; i < n; i++)); do reading "${ARMS[$(( (i + round - 1) % n ))]}" "$round"; done
done

echo; echo "summary (median / spread = max - min):" | tee -a "$OUT/readings.tsv"
for arm in "${ARMS[@]}"; do
    for col in app ws machine rss rssgrow; do
        grep "^$arm	" "$OUT/readings.tsv" | tr '\t' '\n' | grep "^$col=" | cut -d= -f2 \
            | sort -n | awk -v arm="$arm" -v col="$col" '{ a[NR] = $1 }
              END { if (NR) printf "%s\t%s\tmedian=%.2f\tspread=%.2f\tn=%d\n",
                    arm, col, a[int((NR + 1) / 2)], a[NR] - a[1], NR }'
    done
done | tee -a "$OUT/readings.tsv"

# Frame rate, beside the display's own rate and gate 8's pass line. A separate pass so the
# loop above stays exactly as it was. `baseline` has no window and so no frame rate.
for arm in "${ARMS[@]}"; do
    [ "$arm" = baseline ] && continue
    rate=$(grep -h '^fps' "$OUT/$arm"-r*.log 2>/dev/null | awk '{ print $6 }' | median)
    grep "^$arm	" "$OUT/readings.tsv" | tr '\t' '\n' | grep '^fps=' | cut -d= -f2 | grep -v '^$' \
        | sort -n | awk -v arm="$arm" -v rate="$rate" '{ a[NR] = $1 }
          END { if (NR) printf "%s\tfps\tmedian=%.1f\tspread=%.1f\tn=%d\tdisplay=%s\tpass_line=%.1f\n",
                arm, a[int((NR + 1) / 2)], a[NR] - a[1], NR, rate, rate * 0.95 }'
done | tee -a "$OUT/readings.tsv"

if [ "$VOIDS" -gt 0 ]; then
    echo "VOID readings: $VOIDS. Their arms were not measured: wrong size, or a window nobody could see." | tee -a "$OUT/readings.tsv"
    exit 2
fi
