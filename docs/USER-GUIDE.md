# GlowTop User Guide

GlowTop is a live dashboard for your Mac. It shows, in real time, how hard the
processor is working, how much memory is in use, what the disk and network are
doing, how warm the chip is, and which apps are responsible. Think of it as the
instrument cluster in a car: a glance tells you whether everything is fine, and
when it is not, it tells you where to look.

This guide uses everyday language. If you want the engineering detail behind any
screen, it lives in `SPEC.md`.

---

## 1. Getting started

**What you need.** A Mac with an Apple chip (M1 or newer) running macOS 14 or
later. GlowTop does not run on Intel Macs.

**Installing.** Open the downloaded `GlowTop-<version>.dmg`, then drag
`GlowTop.app` onto the `Applications` link in the same window. Eject the disk
image and open GlowTop from your Applications folder.

**If macOS asks before opening it.** An official release is signed and checked
by Apple, so macOS will not block it. The first time you open it, macOS may ask
once whether you want to open an app downloaded from the internet; click `Open`.
A copy that somebody else built and sent to you is different: macOS blocks it
the first time. Try to open it once, dismiss the warning, then go to System
Settings → Privacy & Security and click `Open Anyway`. (On macOS 14,
right-clicking the app and choosing `Open` also works.) You only have to do
this once. A copy you built yourself opens normally on the Mac that built it.

**Permissions.** GlowTop never asks for Full Disk Access and shows no permission
prompt in normal use. The one exception is described in the Disk Space section:
sizing a protected folder may trigger a single macOS question, and answering
"Don't Allow" is perfectly safe.

**Quitting.** Closing the window quits the app. There is no background mode and
no menu-bar icon.

---

## 2. The window at a glance

The window is always dark. That is by design: the bright neon marks are built to
be read against a near-black background, and there is no light mode.

The first time GlowTop opens, it sizes its window to the screen it opens on: larger on a
large external display, the standard size on a laptop's own screen. After that it
remembers the size and place you left it.

**Left side: the sidebar.** A list of pages. Click one, or press its keyboard
shortcut, to show it on the right.

| Page | Shortcut | What it is for |
|---|---|---|
| Summary | ⌘1 | The main dashboard. Start here. |
| Performance | ⌘2 | Every processor core, one by one, plus history |
| Processes | ⌘3 | Everything running, sortable and searchable |
| System Info | ⌘4 | Facts about this Mac |
| Startup apps | ⌘5 | What launches automatically when you log in |
| Users | ⌘6 | Accounts on this Mac and who is logged in |
| Services | ⌘7 | Background jobs configured on this Mac |
| Power & Freq | ⌘8 | Chip speed and power draw in detail |
| Connections | ⌘9 | Which programs have network connections open |
| Installed Apps | ⌘0 | Your apps, sorted by how much disk they take |
| Disk Space | ⌘D | A map of what is filling your disk |
| Colors | – | Change the dashboard's color scheme |

Two sidebar rows, `Benchmarks` and `Settings`, are greyed out. They are
placeholders and do nothing; hover over one and it says `Not in this version`.

The `PRO` label in the sidebar is only a section heading carried over from the
layout GlowTop is modeled on. Every page is included; there is no paid tier.

**Bottom strip: the status bar.** Always visible. Reads something like:

```
Readings are current · 1138 processes · Generation 4218        14:32:07
```

In Simple mode the left side describes what current readings support, such as
`Memory pressure is high.` The banner offers the next step. Missing readings
remain explicit, including when a known problem also needs attention. Processor
activity alone does not establish a problem or identify the app responsible.

In Technical mode the same strip reads like this:

- **Readings are current** means the monitored sources are providing current data. If a few
  readings are unavailable on your Mac, this changes to `2 providers unavailable`
  in yellow. Hover over it to see which ones and why. A reading your version of macOS
  does not provide at all, such as the Neural Engine on macOS 27, is listed there but not
  counted, so the line can still read current.
- **1138 processes** is how many programs are running right now, including the
  hundreds macOS runs for you in the background.
- **Generation 4218** is a counter that ticks up ten times a second. If it ever
  stops moving, the dashboard has frozen and its numbers are stale. It is the
  quickest honesty check on the whole screen.
- **Sampling stalled** means the readings are stale. Press ⌘R to request a fresh reading.
- The clock on the right is just the time.

---

### Simple and Technical

GlowTop opens in **Simple mode**. A banner at the top explains what the current readings
support and offers a next step when needed. Busy hardware is ordinary activity, not a fault.
Missing or stale readings limit what GlowTop can conclude. The banner continues updating
when you change pages.

`View › Use Technical Labels` retains engineering labels and supporting measurements.
Both modes use the same memory-pressure interpretation and honest Neural Engine power.
GlowTop remembers your choice. **Details** buttons, on the Memory card and on six of the
small tiles, explain the source, sample age, quantities and limitations without hiding
them behind a hover gesture.

| Simple | Technical |
|---|---|
| PROCESSOR | CPU OVERVIEW |
| BUSIEST APPS | TOP CPU PROCESSES |
| MEMORY | MEMORY (Summary) · MEMORY ALLOCATION (Performance) |
| POWER DRAW · GRAPHICS · NEURAL ENGINE · TEMPERATURE | ENERGY · GPU 0 · NEURAL ENGINE · THERMALS |
| GRAPHICS MEMORY · FANS | GPU MEMORY · COOLING |
| Energy score | Energy score |

---

## 3. Reading the Summary page

Memory leads the Summary page, followed by the processor and busiest-app cards and then
the eight smaller tiles. Larger type and more spacing keep labels separate from readings
and charts. Shorter windows scroll; narrower windows place the busiest-app list beneath
the processor row. In a wide window, as on a 5K or 6K display, the eight tiles sit in two
rows of four instead of three rows, and a window taller than the page gives the tile
charts the extra height. All twelve process rows remain available. Card text and accessible values describe
the same measurements. Color identifies hardware as well as status, so
always read the label: a busy CPU or graphics processor does not by itself need attention.

VoiceOver can navigate metric groups, values, freshness and chart summaries on Summary,
Performance and Power & Freq. Use Tab or Shift–Tab to reach a Details button; it scrolls
into view in a shorter window. Space or Return opens its selectable text, Command–Down
reaches the end, and Escape closes it and returns focus to the button. Values update
without repeated spoken announcements.

### 3.1 MEMORY (first row, full width)

Start with the health headline. A short guidance line appears when needed; **Details**
contains the full explanation, source and age:

- **Memory is comfortable:** no action is needed for memory.
- **Memory is under pressure:** macOS is working harder to make room. If the Mac feels slow,
  closing an unused app or browser tab may help.
- **Memory pressure is high:** closing unused work may help; save your work before quitting.
- **Unavailable or stale:** GlowTop cannot give a current memory verdict.

Four separate quantities explain the current allocation:

| Reading | Meaning |
|---|---|
| **Allocated / physical** | Resident memory compared with the RAM installed in the Mac. High allocation alone is not a problem. |
| **Compressed** | Physical memory holding compressed pages. This is already included in Allocated, not extra memory to add to it. |
| **Reclaimable** | Inactive and speculative pages that macOS may reuse. This is not a promise of free capacity. |
| **Swap** | Space used on disk for swapped memory. It can remain after pressure recovers. **Unavailable** means the read failed; **0 B** means the read succeeded and found none. While the Mac is actively moving memory to or from disk, the label also shows how fast, e.g. `Swap · 12.4 MB/s`. |

**Allocated** is the largest figure, with the Mac's physical RAM beside it. The capacity
bar underneath compares allocation with installed RAM; its brighter portion is compressed
memory already included in allocation. The remaining track is not a promise of free memory.
Missing or invalid capacity hides the bar, while a genuine zero leaves an empty track.

The memory accent identifies quantities and comfortable history; it does not indicate
high pressure. Read the health headline for the current assessment.

**Allocation · last 60 seconds** shows allocated memory as a glowing line against physical
RAM capacity, from zero at the bottom to installed RAM at the top. The scale stays fixed,
so small changes are not exaggerated. Flat readings remain flat; missing samples stay gaps.
Stale history dims and loses its live endpoint. Compressed memory is already included in
allocation; reclaimable memory is not guaranteed free capacity.

**Largest processes** lists the three biggest readable individual processes by memory
footprint, the same figure Activity Monitor's Memory column uses. GlowTop's own Processes
page still sorts its Memory column by memory in RAM, so the two lists can order a
compressed app differently. Footprint includes memory that
has been compressed or moved to swap, so an app keeps its place in the list when macOS
pushes it out of RAM. The caption under the list names the figure in use. Details lists the
top five. Restricted processes may be missing, and several processes can belong to
one app. Their readings do not sum to system allocation and do not prove which process caused
pressure. Stale rows say **Last reading**. **View processes** opens the full Processes page
with Memory sorted largest first and any previous search cleared.
The glowing bars compare each process with the largest of these three readings. They are
relative comparisons, not shares of installed RAM, and must not be added together.

**Pressure · last 60 s** shows the OS state at each measured time, from **−60 s** to
**Now**. Missing readings remain gaps; a newly opened app has only the history collected so
far. The state is not calculated from allocation or swap size.

Detailed stacked allocation history is on **Performance (⌘2)**, with a legend for its bands. GlowTop's
allocated quantity is active + wired + compressor pages, not a reconstruction of Activity
Monitor's “Memory Used”. **Details** explains the formula, age, and source.

### 3.2 The four vertical meters (second row, left)

Four thin columns of 40 small bars that light up from the bottom, like a level
meter on a stereo.

| Meter | Color | What it shows | Reading it |
|---|---|---|---|
| CPU | green | How busy the processor is overall | Higher activity means more work; it does not establish a problem. |
| SPEED | red | Processor speed when available | `Auto` means macOS manages speed. Power & Freq shows supported clock measurements. |
| TEMP | orange | The hottest readable sensor on the chip | A temperature alone does not establish a fault. The cooling assessment uses macOS thermal pressure. |
| GRAPHICS | blue | How busy the graphics processor is | Ordinary apps can use graphics. Activity does not identify a workload or establish a problem. |

(In Technical mode these read `CPU`, `CLOCK`, `TEMP` and `GPU`.)

### 3.3 PROCESSOR (second row, center)

(Technical: CPU OVERVIEW.) The big green number is total processor use.
Directly under it is a row of tiny horizontal bars, one per core, each tagged with a
letter for its kind of core. On a Mac with fast and efficient cores that is `F` and `E`
(`P` and `E` in Technical mode). A chip with super and performance cores and no efficient
ones, as in the 2026 Mac Studio, shows `S` and `P`, and the dimmer letters mark the slower
of the two kinds. This row reveals work the total can hide: a total of
7% looks calm, but if one bar is fully lit, a single program has pinned one
core. The total hides that. The row shows it. The bars are grouped the way the chip
groups its cores, with a wider gap between groups. If GlowTop cannot tell which bar
belongs to which kind of core, it shows the bars with no letters instead of guessing.

Below the bars is a chart of recent samples, newest at the right edge,
scrolling left continuously:

Numeric histories cover about a minute during normal foreground sampling and can span
longer after the app samples less often in the background. Failed readings leave gaps.
The separate memory-pressure strip always shows the latest elapsed minute.

- **Green line, shaded underneath** – total processor use (0–100%, left axis).
- **Orange line** – chip temperature (right axis, in °C).
- **Red line** – the share of processor time spent inside macOS itself rather
  than in your apps. If the red line is close to the green line, the system is
  doing the work (disk indexing, backups, a driver). If there is a big gap, an
  app is doing it.

The footer names how many cores the chip has, for example `10 fast cores · 4
efficient cores` or `6 super cores · 12 performance cores`.

### 3.4 BUSIEST APPS (second row, right)

(Technical: TOP CPU PROCESSES.) The twelve programs using the most processor right now, refreshed once a
second. Columns are the process number (PID), its name, its processor use, its
graphics use, and its memory. Rows update once a second into fixed slots, so their text
stays separate when the ranking changes or the window is resized.

- To inspect or quit one of these programs, press ⌘3 and find it on the
  Processes page.
- A `—` in the GPU column means macOS would not let GlowTop inspect that
  particular program. It is not a zero.

### 3.5 The eight small tiles (bottom rows)

| Tile | Headline | Chart | Footer | Notes |
|---|---|---|---|---|
| DISKS (green) | Read and write speed, e.g. `R 12.4 · W 3.1 MB/s` | Solid line reads, dashed line writes | `R reading · W writing · 4 drives` | Includes every drive attached, not just the boot disk. |
| NETWORK (blue) | Data coming in and going out, e.g. `↓ 148.2 · ↑ 22.6 KB/s` | Solid line received, dashed line sent | The active network interface and its address | Units scale automatically from bytes to megabytes. |
| POWER DRAW (yellow) | Power the chip is drawing right now, in watts | Recent samples | `Plugged in` or `Running on battery` | Available chip channels only; not whole-Mac power. Higher power alone is not a health warning. On macOS 27 the processor's share is an estimate, so the number is shown with a leading `~` (for example `~19.7 W`) and Details say so (see Package Power under Power & Frequency). |
| GRAPHICS (blue) | Graphics processor use | Recent samples | Chip name and graphics core count | |
| NEURAL ENGINE (red accent) | Power in watts or milliwatts | No chart on Summary | Power from energy readings | Private IOReport energy counters divided by elapsed time. Low power alone is not a fault. This excludes AI work on the CPU/GPU and cannot identify an app or workload. Details explain availability and limits. |
| TEMPERATURE (orange) | Hottest sensor | Up to four sensors, brightest is hottest | macOS thermal-pressure description | Pressure, rather than a fixed temperature cutoff, informs guidance. High temperature does not prove a particular throttling rate. Public thermal pressure can remain available when raw sensors are unavailable. |
| GRAPHICS MEMORY (blue) | Memory the graphics processor is holding, e.g. `36 GB` | The last minute, drawn as a share of the limit, so the space above the line is the room left | `75.0% of 48 GB limit` | The limit is what macOS advises, not a wall. A large AI model or game that needs more can still load; the Mac then makes room by compressing and swapping other memory, and the Memory card says whether that is happening. No verdict is given: how much is a lot depends on what you are running. The footer can read past 100% when the graphics processor is holding more than the limit. |
| FANS (orange) | Speed of the fastest fan, e.g. `1320 rpm` | The last minute, against the fans' own top speed | `2 fans · 16.0% of range` | Fans speed up to carry heat away and slow down afterwards. A fast fan is the Mac doing its job, not a fault. A Mac with no fans shows a dash here, which is normal for that Mac. GlowTop only reads fan speed and never changes it. Percent of range is where a fan sits between its own slowest and fastest speed, so a fan idling at its slowest reads `0.0%` while the chart, which counts from zero, still shows a line. |

The DISKS, NETWORK, POWER DRAW, NEURAL ENGINE, GRAPHICS MEMORY and FANS tiles each have a
**Details** button. DISKS lists every drive with its own read and write speed, and says
whether it is internal or external. NETWORK lists every connection (Ethernet, Wi-Fi and
others) with its link speed. POWER DRAW splits the total between processor, graphics and
Neural Engine. A Details button is greyed out for the first second, until there is
something to show. When macOS names the active connection, the NETWORK footer reads like
`Ethernet (en0) · 10 Gb/s · 192.168.1.42`. The middle figure is the link speed: the most
the connection can carry, in bits per second, not how much is moving now.

### 3.6 The three "not a number" states

A dashboard that fakes a value is worse than one that says nothing. GlowTop
uses three distinct looks, and it is worth learning them:

| You see | It means | What to do |
|---|---|---|
| `···` (three grey dots), empty meter | **Warming up.** The reading needs two measurements and only has one so far. | Wait a second. It appears right after launch, after ⌘R, and after un-pausing. |
| `—` (a dash), with unavailable text | **No usable reading.** The reason may be unsupported telemetry, an unreadable channel or an explicit permission error. | Read Details for the known reason. An unspecified failure is not proof of a permission problem. |
| Everything dimmed to a third of its brightness | **Stale.** The reading missed its freshness window: two seconds, or twice the expected interval when sampling is reduced behind another window. | Press ⌘R. If it keeps happening, quit and reopen GlowTop. |

---

## 4. The other pages

### Performance (⌘2)

The same processor and memory data as Summary, but bigger and per core. The
top card shows every core as its own bar with its own percentage, grouped as
`Fast` and `Efficient` cores (`P` and `E` in Technical mode), or under the chip's own
names where it has other kinds, such as `Super` and `Performance`. Use it when Summary's tiny core strip
shows one bar lit and you want to know which core and how much. Below are recent
processor and memory-allocation histories. The cards keep readable minimum heights, so
short windows scroll instead of squeezing labels into the charts.

The memory chart labels **Wired, Active, Compressed, and Reclaimable** bands. Its separately
labelled dashed **Swap** overlay is not part of the physical-memory stack. The chart shows
recent samples; only the separate pressure strip is explicitly the last 60 seconds. A failed
swap read leaves a gap in that overlay while other readings remain visible.

### Processes (⌘3)

Everything running on the Mac, one row each, refreshed once a second.

- **Search** (⌘F) filters by name, path, or process number as you type. Esc
  clears it.
- **Click a column heading** to sort by it; click again to reverse. Default is
  busiest first. Rows keep their place while you scroll; the list never jumps
  back to the top on refresh.
- **Columns:** ID (the process number), Name, CPU use, Memory, Threads, User
  (who owns it), Energy score, Location (where the program lives). In Technical mode
  the other headings include PID, CPU % and Path; Energy score keeps the same name.
- **Memory** is the process's footprint, the figure Activity Monitor's Memory column
  shows. It counts memory macOS has compressed or moved to swap, so a large app that
  has been pushed out of RAM still shows its real size. Summary's process list, the
  Memory card and Services use the same figure. A dash means macOS has not reported a
  footprint for that process yet. The inspector also gives resident and virtual size.
- **Energy score:** 100 is the highest measured process this update; 50 is half that
  reported energy increase. This is not battery percentage or watts. Scores can sum above
  100 and can change when other processes change. Filtering does not reset the scale.
  A dash means no relative score can be calculated; a retained old score is labelled stale.
- **Double-click** a row, or press ⌘I, to open an inspector with the full path,
  how long it has run, its parent, and its lifetime totals.

**Quitting a program.** Select a row and press Delete (or right-click and
choose `Quit Process`). A confirmation sheet names the program, its process
number, its user, and how much it is using, and warns that unsaved work may be
lost.

- `Quit` asks the program to close politely. This is the default. If the
  program has not gone within five seconds, a second sheet offers `Force Quit`
  or `Leave it`.
- `Force Quit` terminates it immediately, no questions asked to the program.
  Use it only when `Quit` did not work.
- `Cancel` or Esc backs out. Nothing is recorded.

GlowTop will refuse to quit the two processes that *are* macOS (`kernel_task`
and `launchd`), and it adds an extra warning line to the sheet for any process
owned by the system. If you do not own a process, the sheet says `Not
permitted` and nothing happens.

Every quit GlowTop actually attempts, successful or not, is written to a log at
`~/Library/Logs/GlowTop/actions.log`. If you ever wonder "what happened to that
program", that file has the answer.

### System Info (⌘4)

A plain list of facts, grouped: hardware (model, chip, cores, memory, serial
number), software (macOS version, uptime, boot disk), memory and storage, and a
final group about GlowTop itself showing how much processor and memory GlowTop
is using so it can never quietly become the problem it is meant to spot.

The serial number and hardware ID are shown but deliberately not copied by a
single click; right-click one to copy it. The "Frame rate" row shows the last
reading taken on the Summary page and how long ago, because no frame rate
exists while a different page is showing.

### Startup apps (⌘5)

Things configured to launch automatically, read from the three folders macOS
uses for them. Columns show whether each is enabled, its name, type, the
program it runs, and its file path. Right-click any row for `Reveal in Finder`.

For entries in your own user folder, right-click also offers `Enable` and
`Disable`. Each shows a confirmation sheet first and is written to the same
actions log as quitting a process. System-wide entries are read-only; the
tooltip says why.

Not listed: apps you added under System Settings → General → Login Items.
macOS offers no reliable way to read that list, so rather than show a partial
one, GlowTop says so in the page footer.

### Users (⌘6)

Two lists. **Accounts** is every real user account on this Mac, with home
folder, shell, and whether it is an administrator. **Sessions** is who is
logged in right now and how: at the screen, in a Terminal window, or remotely
over the network. The Sessions list is the one worth a glance now and then: a
remote session you do not recognize is something you want to know about.

Entirely read-only. Adding or removing users is System Settings' job.

### Services (⌘7)

Background jobs that are *configured* on this Mac, with a status dot: green
`Running` (GlowTop found the matching process), grey `Configured` (set up but
not currently running), or hollow `Unknown` (could not tell). Right-click for
`Reveal in Finder` or `Show Process`, which jumps to that job on the Processes
page.

For jobs in your own user folder, right-click also offers `Start` and `Stop`,
each with a confirmation sheet and a log entry.

The page footer explains, permanently, that this list is partial: macOS runs
far more background jobs than have a file on disk, and GlowTop only lists the
ones it can read reliably. A short honest list beats a long guessed one.

### Power & Freq (⌘8)

The chip in detail, in three stacked cards.

1. **Frequency Residency.** One column per group of cores (`P0`, `P1`, `E`, or `S`, `P0`,
   `P1` on a chip with super and performance cores). A column GlowTop cannot match to a
   kind of core carries the system's own name for it, such as `PCPU`.
   Each column is a stack of bands showing how much of each recent sample interval the
   cores spent at each speed step. Brighter means faster; the dim band at the
   bottom is time spent asleep. A thin line traces the average speed. The
   caption gives the live average in GHz.
2. **DVFS States.** The same information as a bar chart: one bar per speed
   step, height is its average share across valid samples. The footer gives the sample count.
   Mostly tall bars on the left
   means the chip has been idling; tall bars on the right mean sustained load.
3. **Package Power.** Sum of available reported channels, split into layers for
   processor, graphics, Neural Engine, and memory. This is not whole-Mac or battery
   power. A September 2026 `powermetrics` capture supported the processor/graphics
   conversion on one Mac. Neural Engine and memory power were not independently calibrated.
   On macOS 27 the energy counters GlowTop reads do not advance. There the processor
   figure is an estimate worked out from the power manager's own samples, which sort
   each reading into steps of 2 W, graphics comes from the one counter that still
   moves, and the Neural Engine and memory layers show no value. The estimate was
   checked against the graphics counter on one Mac Studio (within about 20 %) and has
   not been compared with `powermetrics`. An estimated figure is shown with a leading
   `~`, and the tile's Details mark it as an estimate.

### Connections (⌘9)

Every open network connection, one row each: the program, its process number,
protocol (TCP or UDP), the local address and port, the remote address and
port, and the connection state (`ESTABLISHED`, `LISTEN`, and so on). Sort and
search work exactly as on the Processes page.

Addresses are shown as numbers only. GlowTop never looks up names, because
that would itself be a network request, and GlowTop makes none. The footer
states how many programs it was allowed to inspect; connections belonging to
the others are not listed.

### Installed Apps (⌘0)

Every app in your Applications folders, sorted by disk size (largest first),
with version, identifier, who signed it, and whether it is built for Apple
silicon, Intel, or both. Measuring sizes means walking every file inside every
app, so the scan runs in the background with a progress count. `Rescan` starts
over; `Stop Scan` keeps what it has found so far.

### Disk Space (⌘D)

Two halves.

**Top: your volumes.** A bar per disk showing capacity, used, and free, read
instantly. If macOS is holding extra purgeable space (old snapshots, caches),
a note says how much more could be freed. This is why Finder's free-space
number and GlowTop's can differ; GlowTop shows the conservative one and names
the gap.

**Bottom: the map.** A treemap, where every folder is a rectangle sized by how
much disk it occupies. Bigger rectangle, more space. Nothing is measured until
you ask, because measuring means reading every file underneath, and that takes
real time. Press ⌘D a second time to start with your home folder, or click the
volume bar at the top to size the whole disk. Either way the page tells you
before it starts: `Sizing 32 items in ~ — this walks every file beneath
them.` Expect about a minute for a home folder; a whole disk takes several.

- Rectangles appear as each folder finishes. A progress count and a `Stop`
  button are always visible; stopping keeps what has been measured.
- **Click** a rectangle, or select it and press Return, to go inside it.
  **Delete** goes back up. Arrow keys move the selection. The breadcrumb trail
  above the map jumps straight to any parent.
- A **small grey rectangle with a dash** is a folder macOS would not let
  GlowTop read. It is drawn small on purpose rather than at a guessed size.
  Entering such a folder may trigger a one-time macOS permission question;
  choosing "Don't Allow" is safe and the folder simply stays locked.
- Sizes are **on-disk** sizes, which is the number that matters for "what
  would deleting this give back". A note under the map explains when on-disk
  and logical sizes differ a lot, which is common with cloud-synced folders,
  disk images, and duplicated files.

This page only looks. It cannot delete, move, or trash anything.

### Colors

Three ready-made schemes: `Neon` (the default), `Classic Green`, and
`Amber Retro`. Pick one from the `Colors` menu, or open the Colors page to
edit any of the 22 individual colors. Changes apply instantly to the live
dashboard. ⌘Z undoes an edit; `Reset to preset` puts everything back. If an
edit would make text too faint to read, the row shows a contrast warning.

---

## 5. Keyboard shortcuts worth memorizing

| Key | Does |
|---|---|
| **Space** | Pause the dashboard. Everything freezes so you can read a spike before it scrolls away. Press again to resume. The status bar reads `Paused` while frozen. (If a search box has the cursor, Space types a space instead.) Works on the Summary, Performance and Power & Freq pages. |
| ⌘R | Force a fresh reading right now. Works on the same three pages as Space. |
| ⌘1 … ⌘0, ⌘D | Switch pages (see the table in section 2) |
| ⌘F | Jump to the search box on the Processes, Connections and Installed Apps pages |
| Delete | Quit the selected process (with confirmation) |
| ⌘I | Inspect the selected process |
| Esc | Close any sheet or clear the search box |
| ⇧⌘F | Show or hide a tiny frame-rate counter in the corner (a developer aid; safe to ignore) |
| ⌘Q | Quit GlowTop |

---

## 6. What GlowTop will never do

- **It never connects to the internet.** No update checks, no analytics, no
  crash reports, nothing. The Connections page reads the list of connections;
  it does not make any.
- **It never asks for your password** or administrator rights.
- **It never changes a setting on your Mac.** The complete list of things it
  can do to the system is: quit a process, and enable, disable, start, or stop
  a background job in your own user folder. Every one of those shows a
  confirmation first and is written to `~/Library/Logs/GlowTop/actions.log`.
- **It never deletes a file.** The Disk Space page is a map, not a cleaner.
- **It never guesses.** A reading it cannot take shows `—`, not a made-up
  number.

---

## 7. Common questions

**A tile shows `—` and says "Unavailable on this Mac." Is something broken?**
No. Some readings (graphics, Neural Engine, energy, temperatures, clock speed)
come from parts of macOS that Apple does not document. When a macOS update
changes one, that tile goes dark instead of showing a wrong number. Everything
else keeps working.

**Why does the memory number differ from Activity Monitor?**
The allocation formulas differ. GlowTop sums active, wired, and compressed pages;
Details shows the formula and sources. Health uses the kernel's pressure state,
not that allocation total. GlowTop does not recreate Activity Monitor's pressure graph.

**Why does free disk space differ from Finder?**
Finder counts space macOS could free by throwing away snapshots and caches.
GlowTop shows the space that is free right now and notes how much more is
purgeable.

**My Mac feels slow. Where do I look?**
Start with Summary's status and next step. High memory pressure may improve if you
close an unused app or browser tab after saving work. For high cooling pressure,
pause demanding work and keep vents clear. The busiest-app list shows measured CPU
activity; it does not establish which app caused a slowdown. High allocation,
existing swap, or a short CPU spike alone does not establish a problem.

**The numbers are frozen.**
Check the status bar. If it says `Paused`, switch to the Summary page (⌘1) and
press Space. If it says `Sampling stalled`, press ⌘R there. If the Generation
counter is not moving and neither helps, quit and reopen GlowTop.

**Can I run it on an Intel Mac?**
No. GlowTop reads Apple-silicon-specific hardware and there is no Intel build.

**Where is the log of what GlowTop did?**
`~/Library/Logs/GlowTop/actions.log`. In Finder, choose Go → Go to Folder and
paste that path. One line per action, oldest first.
