import Foundation

/// The store→view projection for the Summary pane. SPEC.md §4.
///
/// One pure function of frames and history. Every number on the pane goes through `Format`
/// here, and **no formatting decision lives in `GlowTopApp`** — §4.9 opens by saying no two
/// panes format the same quantity differently, and the only way to hold that is for one file
/// to decide. It also means every §4.8 state and every §4.7 phrase is testable with no window.

/// §4.8's three appearances, plus live. Mirrors `MetricState`.
public enum CardState: Sendable, Equatable {
    case live
    /// Provider is alive; a delta needs two samples and only one exists. Headline `···`.
    case warming
    /// Cannot read this hardware on this machine. Headline `—`, plot area omitted entirely.
    case unavailable(reason: String)
    /// No sample in over 2 s. Holds the last value at 35 % opacity — dimming rather than
    /// blanking, because blanking destroys information and full strength is a lie.
    case stalled

    public init(_ state: MetricState) {
        switch state {
        case .live: self = .live
        case .warming: self = .warming
        case .unavailable(let reason): self = .unavailable(reason: reason)
        case .stalled: self = .stalled
        }
    }

    public var isUnavailable: Bool {
        if case .unavailable = self { return true }
        return false
    }
}

/// One segmented meter. §4.3.1, §4.3.2's strip, §4.5's horizontal bar.
public struct MeterModel: Sendable, Equatable {
    /// `nil` unless live. Never 0 for an unavailable metric: a zero-height lit run is
    /// indistinguishable from a real zero, which is §4.8's central failure.
    public let fraction: Double?
    public let label: String
    public let caption: String
    public let colorToken: String
    public let state: CardState

    public init(fraction: Double?, label: String, caption: String, colorToken: String, state: CardState) {
        self.fraction = fraction
        self.label = label
        self.caption = caption
        self.colorToken = colorToken
        self.state = state
    }
}

/// One card. §4.2's chrome plus whatever the card draws inside it.
public struct CardModel: Sendable, Equatable {
    public let title: String
    public let headline: String
    public let footer: String
    public let colorToken: String
    public let state: CardState
    public let series: [SeriesDescriptor]
    /// `nil` for charts on a fixed axis (§4.4's 0-100). Set for the auto-scaled byte-rate
    /// tiles so the view does not re-derive it.
    public let axis: ChartAxis?
    /// §4.4's right-hand axis, set to `.celsius` when and only when the temperature series is
    /// present -- both driven from one expression at the call site so a chart cannot end up
    /// with an axis and no line, or a line with no axis.
    public let rightAxis: ChartAxis?
    /// §4.11: shared plain-language assessment. Missing/stale states carry availability
    /// wording rather than a healthy judgement. Memory uses this in both modes.
    public let verdict: Verdict?
    /// Shared explanation; technical cards can expose the same interpretation.
    public let explanation: String
    /// §4.11: selectable text in a keyboard-accessible Details popover.
    public let details: String
    public let pressureHistory: [MemoryPressurePoint]
    public let pressureHistoryEndAt: ContinuousClock.Instant?

    public init(
        title: String, headline: String, footer: String, colorToken: String,
        state: CardState, series: [SeriesDescriptor] = [], axis: ChartAxis? = nil,
        rightAxis: ChartAxis? = nil, verdict: Verdict? = nil, explanation: String = "",
        details: String = "", pressureHistory: [MemoryPressurePoint] = [],
        pressureHistoryEndAt: ContinuousClock.Instant? = nil
    ) {
        self.details = details
        self.pressureHistory = pressureHistory
        self.pressureHistoryEndAt = pressureHistoryEndAt
        self.verdict = verdict
        self.explanation = explanation
        self.title = title
        self.headline = headline
        self.footer = footer
        self.colorToken = colorToken
        self.state = state
        self.series = series
        self.axis = axis
        self.rightAxis = rightAxis
    }
}

/// One row of §4.3.3's card, already formatted.
public struct ProcessRowModel: Sendable, Equatable {
    public let pid: Int32
    public let pidText: String
    public let name: String
    public let cpu: String
    public let gpu: String
    public let memory: String

    public init(pid: Int32, pidText: String, name: String, cpu: String, gpu: String, memory: String) {
        self.pid = pid
        self.pidText = pidText
        self.name = name
        self.cpu = cpu
        self.gpu = gpu
        self.memory = memory
    }
}

/// §4.7's status bar.
public struct StatusModel: Sendable, Equatable {
    /// The whole leading string, e.g. `Readings are current · 1138 processes · Generation 4218`.
    public let leading: String
    /// The health phrase alone, which is the part that carries a colour.
    public let phrase: String
    public let phraseToken: String
    /// One line per unavailable provider, naming it and its §5.0.5 reason.
    public let tooltip: String
    public let nextStep: String

    public init(leading: String, phrase: String, phraseToken: String, tooltip: String,
                nextStep: String = "") {
        self.nextStep = nextStep
        self.leading = leading
        self.phrase = phrase
        self.phraseToken = phraseToken
        self.tooltip = tooltip
    }
}

public struct SummaryModel: Sendable, Equatable {
    /// §4.3.1, in order: CPU, Clock, Temp, GPU.
    public let meters: [MeterModel]
    public let cpuOverview: CardModel
    /// §4.3.2's strip, one per logical core, in kernel index order.
    public let perCore: [MeterModel]
    /// §5.1.4: how those cores are captioned, grouped and ordered on this machine.
    public let coreLayout: CoreLayout
    public let processes: CardModel
    public let processRows: [ProcessRowModel]
    public let memory: CardModel
    public let memoryMeter: MeterModel
    /// The Summary memory card's values and process context, independent of chart history.
    public let memoryInsights: MemoryInsightsModel?
    /// §4.6's six, in order: Disks, Network, Energy, GPU 0, NPU 0, Thermals.
    public let tiles: [CardModel]
    public let status: StatusModel

    public init(
        meters: [MeterModel], cpuOverview: CardModel, perCore: [MeterModel],
        processes: CardModel, processRows: [ProcessRowModel], memory: CardModel,
        memoryMeter: MeterModel, tiles: [CardModel], status: StatusModel,
        memoryInsights: MemoryInsightsModel? = nil, coreLayout: CoreLayout? = nil
    ) {
        self.meters = meters
        self.cpuOverview = cpuOverview
        self.perCore = perCore
        self.coreLayout = coreLayout ?? CoreLayout(captions: perCore.map(\.caption))
        self.processes = processes
        self.processRows = processRows
        self.memory = memory
        self.memoryMeter = memoryMeter
        self.memoryInsights = memoryInsights
        self.tiles = tiles
        self.status = status
    }
}

// MARK: - Projection

extension SummaryModel {
    /// §4.4's right-hand axis gridlines, alongside `SummaryPaneView`'s own `cpuGridlines` for
    /// the left axis. Consumed only when `cpuOverview.rightAxis` is non-nil.
    public static let cpuRightGridlines: [Double] = [0, 55, 110]

    /// §4.5's timeline layers 3 and 4, named literally in §4.5 with no §7.2 token.
    public static let memoryCompressedToken = "specLiteral.memoryCompressed"
    public static let memoryCachedToken = "specLiteral.memoryCached"

    public static func project(
        _ frames: SummaryFrames, paused: Bool = false
    ) -> SummaryModel {
        let cpuState = CardState(frames.cpu.state)
        let cpu = frames.cpu.current
        let frequencyState = CardState(frames.frequency.state)
        let frequency = frames.frequency.current
        let thermalState = CardState(frames.thermal.state)
        let thermal = frames.thermal.current
        let gpuState = CardState(frames.gpu.state)
        let gpu = frames.gpu.current

        // §4.3.1's four meters. §5.9.3: Clock's label is `Auto` whenever a reading exists --
        // there is no user-selectable governor on this platform. §5.8.3's red-above-100°C
        // rule is a token swap here, not a colour override in the view (§7.1's boundary).
        let meters: [MeterModel] = [
            MeterModel(
                fraction: cpuState == .live ? cpu?.total : nil,
                label: cpuState == .live ? Format.percent(fraction: cpu?.total ?? 0) : placeholder(cpuState),
                caption: "CPU", colorToken: "accentCPU", state: cpuState
            ),
            MeterModel(
                fraction: frequencyState == .live ? frequency?.fraction : nil,
                label: frequencyState == .live ? "Auto" : placeholder(frequencyState),
                caption: "CLOCK", colorToken: "accentClock", state: frequencyState
            ),
            MeterModel(
                fraction: thermalState == .live ? thermal.map { ChartAxis.celsius.normalise($0.maxCelsius) } : nil,
                label: thermalState == .live ? Format.temperature(celsius: thermal?.maxCelsius ?? 0)
                    : placeholder(thermalState),
                caption: "TEMP",
                colorToken: "accentThermal",
                state: thermalState
            ),
            MeterModel(
                fraction: gpuState == .live ? gpu?.utilization : nil,
                label: gpuState == .live ? Format.percent(fraction: gpu?.utilization ?? 0) : placeholder(gpuState),
                caption: "GPU", colorToken: "accentGPU", state: gpuState
            ),
        ]

        // §4.3.2's two series plus §4.4's temperature series, which arrives only when the
        // thermal frame is live -- an unavailable series takes its line AND its right-hand
        // axis with it ("no flat line at zero, which would read as a real measurement of
        // zero"), so both are omitted together, driven from the same condition.
        var cpuSeries: [SeriesDescriptor] = cpuState == .live ? [
            SeriesDescriptor(
                values: frames.cpuTotal.map { $0 * 100 }, axis: .percent,
                colorToken: "accentCPU", lineWidth: 1.5,
                fill: .gradient(topOpacity: 0.22), capacity: 600
            ),
            SeriesDescriptor(
                values: frames.cpuSystem.map { $0 * 100 }, axis: .percent,
                colorToken: "accentKernel", lineWidth: 1.0, capacity: 600
            ),
        ] : []
        var cpuRightAxis: ChartAxis?
        if thermalState == .live, let hottest = frames.temperatureHistory.first, !hottest.isEmpty {
            cpuSeries.append(SeriesDescriptor(
                values: hottest, axis: .celsius, colorToken: "accentThermal",
                lineWidth: 1.5, capacity: 60
            ))
            cpuRightAxis = .celsius
        }

        let cpuOverview = CardModel(
            title: "CPU OVERVIEW",
            headline: cpuState == .live ? Format.percent(fraction: cpu?.total ?? 0) : placeholder(cpuState),
            footer: cpu.map { "\($0.logicalCount) logical processors · Speed Apple managed" } ?? "",
            colorToken: "accentCPU",
            state: cpuState,
            series: cpuSeries,
            axis: .percent,
            rightAxis: cpuRightAxis
        )

        // §5.1.4: captions come from the machine's own topology, never from an index
        // compared against a count.
        let coreLayout = CoreLayout(topology: topology(for: frames), coreCount: cpu?.perCore.count ?? 0,
                                    mode: .technical)
        let perCore: [MeterModel] = (cpu?.perCore ?? []).enumerated().map { index, value in
            MeterModel(
                fraction: cpuState == .live ? value : nil,
                label: cpuState == .live ? Format.percent(fraction: value) : placeholder(cpuState),
                caption: coreLayout.captions[index],
                colorToken: "accentCPU", state: cpuState
            )
        }

        let (processes, processRows) = projectProcesses(frames.processes)
        let (memoryCard, memoryMeter) = projectMemory(frames)
        let tiles = projectTiles(frames)
        let status = projectStatus(frames, paused: paused)

        return SummaryModel(
            meters: meters, cpuOverview: cpuOverview, perCore: perCore,
            processes: processes, processRows: processRows, memory: memoryCard,
            memoryMeter: memoryMeter, tiles: tiles, status: status,
            memoryInsights: MemoryInsightsModel.project(frames), coreLayout: coreLayout
        )
    }

    /// The topology that describes these frames' CPU sample: the machine's own when it
    /// accompanies the frames and counts the same cores, otherwise the pre-M04 reading of
    /// the sample's two counts (§5.1.4). A topology is never applied to a sample it does
    /// not describe.
    static func topology(for frames: SummaryFrames) -> HardwareTopology {
        let cpu = frames.cpu.current
        let count = cpu?.perCore.count ?? 0
        return frames.topology?.describing(coreCount: count)
            ?? HardwareTopology.legacy(logicalCores: count, performanceCores: cpu?.performanceCores ?? 0)
    }

    /// §4.8's headline column: `···` warming, `—` unavailable. Never `0`.
    static func placeholder(_ state: CardState) -> String {
        state == .warming ? "···" : Format.unknown
    }

    // MARK: Processes

    static func projectProcesses(
        _ frame: MetricStore.Frame<ProcessSample>
    ) -> (CardModel, [ProcessRowModel]) {
        let state = CardState(frame.state)
        let sample = frame.current

        // `totalCount`, never `inspectableCount`. About 40 % of PIDs refuse inspection
        // unprivileged (§5.5.1), so the inspectable figure is self-consistent, plausible, and
        // covers 60 % of the machine — the defect phase-02 already paid for once.
        let headline = sample.map { "\(Format.count($0.totalCount)) total" } ?? placeholder(state)

        // §5.5.6: the same figure the Processes pane's Memory column shows.
        let processMeasure = ProcessMemory.measure(sample?.rows ?? [])
        let rows = (sample?.rows.prefix(12) ?? []).map { row in
            ProcessRowModel(
                pid: row.pid,
                pidText: String(row.pid),
                name: row.name,
                cpu: row.cpuPercent.map { Format.percent(points: $0) } ?? Format.unknown,
                // §4.3.3's GPU column. Per-process GPU is phase-03.1's research item; until
                // there is a source it reads `—` rather than 0.0 %.
                gpu: row.gpuPercent.map { Format.percent(points: $0) } ?? Format.unknown,
                memory: ProcessMemory.text(row, measure: processMeasure)
            )
        }

        return (
            CardModel(title: "TOP CPU PROCESSES", headline: headline, footer: "",
                      colorToken: "accentCPU", state: state),
            Array(rows)
        )
    }

    // MARK: Memory

    static func projectMemory(_ frames: SummaryFrames) -> (CardModel, MeterModel) {
        let state = CardState(frames.memory.state)
        let sample = frames.memory.current
        let fraction = sample.flatMap { $0.total > 0 ? Double($0.resident) / Double($0.total) : nil }

        let interpretation = MemoryInterpretation(sample: sample, frameState: frames.memory.state)
        let headline = interpretation.headline
        let footer = state == .live ? sample.map {
            "Allocated \(Format.bytes($0.resident)) of \(Format.bytes($0.total)) · Compressed \(Format.bytes($0.compressed)) · Swap \($0.swapUsed.map(Format.bytes) ?? "Unavailable")"
        } ?? "" : interpretation.explanation

        // §4.5's four layers, emitted **cumulative**. Stacking is a property of the values,
        // not of the renderer: the renderer fills the band between adjacent paths without
        // knowing what stacking is. Raw values would overlap, so the visible ceiling would be
        // max(layer) rather than sum(layers) and the machine would look far emptier than it
        // is — while looking like a tidy chart.
        let history: [MemorySample?] = frames.memoryObservations.isEmpty
            ? frames.memoryHistory.map(Optional.some) : frames.memoryObservations.map(\.value)
        let axis = ChartAxis(min: 0, max: Double(sample?.total ?? 1))
        let layers: [(token: String, opacity: Double, value: (MemorySample) -> UInt64)] = [
            ("accentMemory", 0.90, { $0.wired }),
            ("accentMemory", 0.60, { $0.wired &+ $0.active }),
            (memoryCompressedToken, 0.55, { $0.wired &+ $0.active &+ $0.compressed }),
            (memoryCachedToken, 0.40, { $0.wired &+ $0.active &+ $0.compressed &+ $0.reclaimable }),
        ]

        var series: [SeriesDescriptor] = []
        if state == .live, !history.isEmpty {
            series = layers.map { layer in
                SeriesDescriptor(
                    values: history.map { $0.map { Double(layer.value($0)) } ?? .nan }, axis: axis,
                    colorToken: layer.token, opacity: layer.opacity, lineWidth: 0,
                    fill: .solid(opacity: layer.opacity), capacity: 600
                )
            }
            // §4.5: swap is not stacked. It is an event worth noticing, not a fraction to
            // blend in, so it is a 1 pt line on the same axis drawn above the fills.
            series.append(SeriesDescriptor(
                values: history.map { $0?.swapUsed.map { Double($0) } ?? .nan }, axis: axis,
                colorToken: "textSecondary", lineWidth: 1.0, dash: [3, 2], capacity: 600
            ))
        }

        return (
            CardModel(title: "MEMORY ALLOCATION", headline: headline, footer: footer,
                      colorToken: "accentMemory", state: state, series: series, axis: axis,
                      verdict: interpretation.verdict, explanation: interpretation.explanation,
                      details: ([interpretation.details(sample: sample, sampledAt: frames.memory.sampledAt,
                                                        now: frames.capturedAt)]
                                + MemoryInsightsModel.depthLines(memory: sample, processes: frames.processes.current))
                          .joined(separator: "\n\n"),
                      pressureHistory: MemoryInterpretation.history(frames.memoryObservations),
                      pressureHistoryEndAt: frames.capturedAt),
            MeterModel(fraction: state == .live ? fraction : nil, label: "", caption: "Allocation",
                       colorToken: "accentMemory", state: state)
        )
    }

    // MARK: Tiles

    static func projectTiles(_ frames: SummaryFrames) -> [CardModel] {
        let gpuState = CardState(frames.gpu.state)
        let gpu = frames.gpu.current
        let thermalState = CardState(frames.thermal.state)
        let thermal = frames.thermal.current

        // §4.6.1. §4.6.1's example footer names a volume (`Macintosh HD`) that §5.3 cannot
        // source: the provider sums every IOBlockStorageDriver on the machine and carries no
        // statfs. Labelling a whole-machine total with one volume's name is a wrong number
        // rather than a missing one, so the footer names the device count instead.
        let diskState = CardState(frames.disk.state)
        let disk = frames.disk.current
        let diskHistory: [DiskSample?] = frames.diskSampleObservations.isEmpty
            ? frames.diskHistory.map(Optional.some) : frames.diskSampleObservations.map(\.value)
        let diskSeries: [SeriesDescriptor] = diskState == .live && !diskHistory.isEmpty ? [
            SeriesDescriptor(values: diskHistory.map { $0?.readBytesPerSecond ?? .nan }, axis: .percent,
                             colorToken: "accentDisk", lineWidth: 1.5, capacity: 240),
            SeriesDescriptor(values: diskHistory.map { $0?.writeBytesPerSecond ?? .nan }, axis: .percent,
                             colorToken: "accentDisk", opacity: 0.6, lineWidth: 1.5,
                             dash: [3, 2], capacity: 240),
        ] : []
        let diskAxis = ChartSeries.autoScale(diskSeries)
        let disks = CardModel(
            title: "DISKS",
            headline: diskState == .live && disk != nil
                ? pairedRate("R", disk!.readBytesPerSecond, "W", disk!.writeBytesPerSecond)
                : placeholder(diskState),
            footer: diskState == .live && disk != nil
                ? "\(disk!.deviceCount) devices · \(Format.percent(points: disk!.busyPercent)) busy"
                : "",
            colorToken: "accentDisk", state: diskState,
            series: diskSeries.map { rescaled($0, to: diskAxis) }, axis: diskAxis,
            details: storageDetails(frames)
        )

        let networkState = CardState(frames.network.state)
        let network = frames.network.current
        let networkHistory: [NetworkSample?] = frames.networkObservations.isEmpty
            ? frames.networkHistory.map(Optional.some) : frames.networkObservations.map(\.value)
        let networkSeries: [SeriesDescriptor] = networkState == .live && !networkHistory.isEmpty ? [
            SeriesDescriptor(values: networkHistory.map { $0?.bytesInPerSecond ?? .nan }, axis: .percent,
                             colorToken: "accentNetwork", lineWidth: 1.5, capacity: 240),
            SeriesDescriptor(values: networkHistory.map { $0?.bytesOutPerSecond ?? .nan }, axis: .percent,
                             colorToken: "accentNetwork", opacity: 0.6, lineWidth: 1.5,
                             dash: [3, 2], capacity: 240),
        ] : []
        let networkAxis = ChartSeries.autoScale(networkSeries)
        let networkTile = CardModel(
            title: "NETWORK",
            headline: networkState == .live && network != nil
                ? pairedRate("R", network!.bytesInPerSecond, "S", network!.bytesOutPerSecond)
                : placeholder(networkState),
            footer: networkState == .live && network != nil
                ? networkFooter(network!, interfaces: frames.detail.networkInterfaces)
                : "",
            colorToken: "accentNetwork", state: networkState,
            series: networkSeries.map { rescaled($0, to: networkAxis) }, axis: networkAxis,
            details: networkDetails(frames)
        )

        // §5.6-5.9, phase-03.1.

        // §4.6.3. The footer is built from the public sidecars, never from the energy
        // provider's own payload, so it reads a real thermal state and power source straight
        // through the blackout while the headline above it reads `—` (§5.7.2's and §5.8.4's
        // promise; the discretion table's reason both sidecars live on `SummaryFrames`).
        let energyState = CardState(frames.energy.state)
        let energy = frames.energy.current
        let energyRawSeries: [SeriesDescriptor] = energyState == .live && !frames.energyHistory.isEmpty ? [
            SeriesDescriptor(values: frames.energyHistory, axis: .percent, colorToken: "accentEnergy",
                             lineWidth: 1.5, fill: .gradient(topOpacity: 0.20), capacity: 60),
        ] : []
        let energyAxis = ChartSeries.autoScale(energyRawSeries, floor: 1)
        let energyTile = CardModel(
            title: "ENERGY",
            headline: energyState == .live
                ? Format.power(watts: energy?.watts ?? 0, estimated: energy?.cpuEstimateSource != nil)
                : placeholder(energyState),
            footer: "\(frames.thermalPressureState == .live ? thermalPressureShortLabel(frames.thermalPressure) : "Cooling status unavailable") · \(frames.powerSource?.type ?? Format.unknown)",
            colorToken: "accentEnergy", state: energyState,
            series: energyRawSeries.map { rescaled($0, to: energyAxis) }, axis: energyAxis,
            details: energyDetails(energyState == .live || energyState == .stalled ? energy : nil,
                                   state: frames.energy.state, sampledAt: frames.energy.sampledAt,
                                   now: frames.capturedAt)
        )

        // §4.6.4. Footer degrades to the chip name alone when `coreCount` is nil (§5.6.6):
        // omitted rather than guessed, same rule `GPUProvider` already applies.
        let gpuSeries: [SeriesDescriptor] = gpuState == .live && !frames.gpuHistory.isEmpty ? [
            SeriesDescriptor(values: frames.gpuHistory.map { $0 * 100 }, axis: .percent,
                             colorToken: "accentGPU", lineWidth: 1.5,
                             fill: .gradient(topOpacity: 0.22), capacity: 120),
        ] : []
        let gpuTile = CardModel(
            title: "GPU 0",
            headline: gpuState == .live ? Format.percent(fraction: gpu?.utilization ?? 0) : placeholder(gpuState),
            footer: gpuState == .live ? gpuFooter(gpu) : "",
            colorToken: "accentGPU", state: gpuState, series: gpuSeries, axis: .percent
        )

        // §4.11: one exact-name energy channel, with its own availability. No capacity ratio.
        let aneMetricState = energy?.aneState(parent: frames.energy.state)
            ?? (frames.energy.state == .live ? .unavailable(reason: "no Neural Engine sample") : frames.energy.state)
        let npuState = CardState(aneMetricState)
        let anePower = energy?.aneWatts.map { Format.neuralPower(watts: $0) }
        let npuTile = CardModel(
            title: "NEURAL ENGINE",
            headline: npuState == .live || npuState == .stalled
                ? (anePower ?? Format.unknown) : placeholder(npuState),
            // Not live: the card's own state line already gives the reason (§4.8), so the
            // footer stays empty rather than print it a second time.
            footer: npuState == .live ? "Power from energy readings" : "",
            colorToken: "accentNPU", state: npuState,
            explanation: "Power used by the Neural Engine. AI can also run on the processor or graphics. Low power alone is not a problem.",
            details: neuralEngineDetails(energy, state: aneMetricState,
                                         sampledAt: frames.energy.sampledAt, now: frames.capturedAt)
        )

        // §4.6.6. Up to four orange lines, hottest at full opacity -- `temperatureHistory` is
        // already ordered by the identity `MetricStore` fixed on first live sample, so index
        // order is opacity order.
        let thermalOpacities: [Double] = [1.0, 0.75, 0.55, 0.40]
        let thermalSeries: [SeriesDescriptor] = thermalState == .live
            ? frames.temperatureHistory.enumerated().map { index, values in
                SeriesDescriptor(
                    values: values, axis: .celsius, colorToken: "accentThermal",
                    opacity: thermalOpacities[min(index, thermalOpacities.count - 1)],
                    lineWidth: 1.5, capacity: 60
                )
            } : []
        // The footer is unconditional -- §5.8.4's promise is that a real pressure state
        // survives even when every raw sensor is unreadable (discretion table), so it must
        // not be gated on `thermalState` the way the headline and chart are.
        let thermalsTile = CardModel(
            title: "THERMALS",
            headline: thermalState == .live ? Format.temperature(celsius: thermal?.maxCelsius ?? 0)
                : placeholder(thermalState),
            footer: frames.thermalPressureState == .live ? frames.thermalPressure.footerText
                : "Cooling status: \(availabilityText(frames.thermalPressureState))",
            colorToken: "accentThermal", state: thermalState, series: thermalSeries, axis: .celsius
        )

        // §4.6.7 and §4.6.8. Appended, never inserted: the six tiles above keep the
        // indices every caller and every gate has always used for them.
        return [disks, networkTile, energyTile, gpuTile, npuTile, thermalsTile,
                projectGPUMemory(frames), projectCooling(frames)]
    }

    /// §4.6.3's compact form, distinct from `ThermalPressure.footerText`'s full sentence
    /// (§4.6.6's own footer) -- SPEC.md's own example pairs `Thermals nominal` with the power
    /// source on the Energy tile.
    public static func availabilityText(_ state: MetricState) -> String {
        switch state {
        case .live: "Current reading"
        case .warming: "Waiting for first reading"
        case .stalled: "Last reading is stale"
        case .unavailable(let reason): reason == "permission denied" ? "Permission denied" : "Unavailable: \(reason)"
        }
    }

    static func neuralEngineDetails(_ sample: EnergySample?, state: MetricState,
                                    sampledAt: ContinuousClock.Instant?, now: ContinuousClock.Instant) -> String {
        var lines = [
            "Neural Engine power", availabilityText(state),
            "Source: \(sample?.aneSource ?? "IOReport Energy Model / ANE") (private macOS interface).",
            "This describes only the Neural Engine. AI can also run on the processor, graphics, or remote services. Low Neural Engine power alone is not a fault.",
            "Power is the reported energy change converted to joules, divided by the measured elapsed seconds. It is not utilization or available AI capacity.",
            ReadingDescription.age(sampledAt, now: now)
        ]
        if let sample {
            lines.append("Reported power: \(sample.aneWatts.map { Format.neuralPower(watts: $0) } ?? "unavailable").")
            if let raw = sample.aneRawEnergyDelta, let unit = sample.aneEnergyUnit {
                lines.append("Raw energy change: \(raw) \(unit).")
            }
            if let seconds = sample.sampleIntervalSeconds { lines.append(ReadingDescription.interval(seconds)) }
            if let reason = sample.aneUnavailableReason { lines.append("Channel status: \(reason).") }
        }
        lines.append("Availability varies by Mac and macOS version. Active Neural Engine power has not been independently calibrated. This telemetry cannot identify the responsible app or workload.")
        return lines.joined(separator: "\n\n")
    }

    static func thermalPressureShortLabel(_ pressure: ThermalPressure) -> String {
        switch pressure {
        case .nominal: return "Thermals nominal"
        case .fair: return "Thermals fair"
        case .serious: return "Thermals serious"
        case .critical: return "Thermals critical"
        case .unknown: return "Thermals unknown"
        }
    }

    static func gpuFooter(_ sample: GPUSample?) -> String {
        guard let sample, let chipName = sample.chipName else { return "" }
        guard let coreCount = sample.coreCount else { return chipName }
        return "\(chipName) · \(coreCount) cores"
    }

    /// §5.6.4: the count comes from the SoC identification, through `NeuralEngine`'s one
    /// table. A chip the table does not list reads "Apple Neural Engine" with no count.
    static func npuFooter(_ chipName: String?) -> String {
        NeuralEngine.footer(chipName: chipName)
    }

    static func rescaled(_ descriptor: SeriesDescriptor, to axis: ChartAxis) -> SeriesDescriptor {
        SeriesDescriptor(
            values: descriptor.values, axis: axis, colorToken: descriptor.colorToken,
            opacity: descriptor.opacity, lineWidth: descriptor.lineWidth,
            dash: descriptor.dash, fill: descriptor.fill, capacity: descriptor.capacity
        )
    }

    /// §4.6.1's `R 12.4 · W 3.1 MB/s` — one unit suffix when both scale the same way, two
    /// when they do not. The only place in the app where two numbers share a line, and the
    /// `R`/`W` prefixes carry the distinction because a legend would not fit.
    static func pairedRate(_ firstLabel: String, _ first: Double,
                           _ secondLabel: String, _ second: Double) -> String {
        let a = Format.byteRate(first)
        let b = Format.byteRate(second)
        let unitA = a.split(separator: " ").last.map(String.init) ?? ""
        let unitB = b.split(separator: " ").last.map(String.init) ?? ""
        if unitA == unitB {
            let mantissa = a.split(separator: " ").first.map(String.init) ?? a
            return "\(firstLabel) \(mantissa) · \(secondLabel) \(b)"
        }
        return "\(firstLabel) \(a) · \(secondLabel) \(b)"
    }

    // MARK: Status

    static func projectStatus(_ frames: SummaryFrames, paused: Bool) -> StatusModel {
        let generation = "Generation \(frames.generation)"

        // §6.8: a paused dashboard says so and holds its generation; the health phrase is
        // suppressed because nothing is sampling to be healthy about.
        if paused {
            return StatusModel(leading: "Paused · \(generation)", phrase: "Paused",
                               phraseToken: "textSecondary", tooltip: "")
        }

        // A reading macOS does not supply on this Mac is listed in the tooltip but not
        // counted: counting it would hold the phrase at "unavailable" for good (§4.7).
        let unavailable = frames.health.filter { $0.state.isUnavailableState }
        let failed = unavailable.filter { !$0.state.isNotSuppliedHere }
        let stalled = frames.health.contains { $0.state == .stalled }

        let phrase: String
        let token: String
        if stalled {
            // Overrides the unavailable count: a dead sample loop is the more urgent fact,
            // and it is the one no interpolating meter would reveal.
            phrase = "Sampling stalled"
            token = "critical"
        } else if frames.health.contains(where: { $0.state == .warming }) {
            phrase = "Waiting for readings"
            token = "textSecondary"
        } else if failed.isEmpty {
            phrase = "Readings are current"
            token = "textSecondary"
        } else {
            phrase = "\(failed.count) providers unavailable"
            token = failed.count <= 2 ? "warning" : "statusDegraded"
        }

        let processCount = frames.processes.current.map { "\(Format.count($0.totalCount)) processes" }
        let leading = [phrase, processCount, generation].compactMap { $0 }.joined(separator: " · ")

        let tooltip = unavailable.map { health -> String in
            if case .unavailable(let reason) = health.state {
                return "\(health.id.rawValue): \(reason)"
            }
            return health.id.rawValue
        }.joined(separator: "\n")

        return StatusModel(leading: leading, phrase: phrase, phraseToken: token, tooltip: tooltip)
    }
}

extension MetricState {
    var isUnavailableState: Bool {
        if case .unavailable = self { return true }
        return false
    }

    /// Reasons that mean macOS does not supply the reading on this Mac at all, as distinct
    /// from a read that failed. The tile still says so; the status line does not count it,
    /// or it would never clear on such a Mac (§4.7, §4.11). Only reasons a provider states
    /// in exactly these words belong here.
    static let notSuppliedReasons: Set<String> = [EnergyProvider.frozenNeuralReason]

    var isNotSuppliedHere: Bool {
        if case .unavailable(let reason) = self { return Self.notSuppliedReasons.contains(reason) }
        return false
    }
}

extension ProviderHealth {
    /// The plain name Simple mode uses for a reading it lists in its status details.
    var plainName: String {
        switch id {
        case .npu: "Neural Engine"
        case .gpu: "graphics"
        case .energy: "power"
        case .thermal: "temperature"
        case .frequency: "processor speed"
        default: id.rawValue
        }
    }
}

// MARK: - §14.10's Performance projection

/// The store→view projection for §14.10's Performance pane.
///
/// A **subset of `SummaryModel`**, not a second projection: `project` below calls
/// `SummaryModel.project` and re-exposes what §14.10's three cards draw. Nothing is
/// re-derived from the frames, so a change to §4.4's series table or §4.5's stacking
/// reaches both panes at once, and "the memory card is Summary's, verbatim" is a
/// statement a diff can check rather than a claim a reader has to trust.
public struct PerformanceModel: Sendable, Equatable {
    /// §4.3.2's meters, one per logical core, in kernel index order. `SummaryModel`'s.
    public let perCore: [MeterModel]
    /// §5.1.4: the blocks the grid draws, one per tier, already worded for the display mode.
    public let coreLayout: CoreLayout
    /// The core count of performance level 0 (§5.1.3). Kept for callers that predate
    /// `coreLayout`; the grid no longer reads it.
    public let performanceCores: Int
    /// Card 1's headline. Identical to `SummaryModel.cpuOverview.headline`.
    public let cpuHeadline: String
    public let cpuState: CardState
    /// §4.4's utilization and kernel series, **without** the temperature series and
    /// without its right-hand axis (§14.10). Exactly two descriptors when the CPU frame
    /// is live, and empty otherwise — §4.8 omits the plot rather than flat-lining it.
    public let cpuSeries: [SeriesDescriptor]
    /// Card 2's footer. §4.9's percentage rule, through `Format`.
    public let cpuFooter: String
    /// Card 3, whole: §4.5's headline, footer, stacked series and axis. Summary's card.
    public let memory: CardModel
    /// Projected because `projectMemory` returns it; §14.10's card 3 does not draw a
    /// meter (§4.5's belongs to the Summary pane) and no view reads this today.
    public let memoryMeter: MeterModel
    /// §4.10: the three card titles, so the view holds no wording. The tier words travel in
    /// `coreLayout`.
    public let titles: [String]

    public init(
        perCore: [MeterModel], performanceCores: Int, cpuHeadline: String,
        cpuState: CardState, cpuSeries: [SeriesDescriptor], cpuFooter: String,
        memory: CardModel, memoryMeter: MeterModel,
        titles: [String] = ["PER-CORE UTILIZATION", "CPU HISTORY", "MEMORY HISTORY"],
        coreLayout: CoreLayout? = nil
    ) {
        self.titles = titles
        self.coreLayout = coreLayout ?? CoreLayout(captions: perCore.map(\.caption))
        self.perCore = perCore
        self.performanceCores = performanceCores
        self.cpuHeadline = cpuHeadline
        self.cpuState = cpuState
        self.cpuSeries = cpuSeries
        self.cpuFooter = cpuFooter
        self.memory = memory
        self.memoryMeter = memoryMeter
    }

    public static func project(
        _ frames: SummaryFrames, paused: Bool = false, mode: DisplayMode = .technical
    ) -> PerformanceModel {
        var summary = SummaryModel.project(frames, paused: paused)
        if mode == .simple { summary = summary.simplified(frames: frames, previous: nil).0 }
        let cpu = frames.cpu.current
        let state = CardState(frames.cpu.state)

        // §14.10 omits the temperature series and its axis. `SummaryModel.project`
        // builds utilization and kernel in one array literal and *appends* the thermal
        // descriptor afterwards, only when the thermal frame is live — so the first two
        // are the two §14.10 wants, in §4.4's own order, and `prefix(2)` is the whole
        // omission. `cpuOverview.rightAxis` is simply not read: §4.4 requires a series
        // and its axis to be omitted together, and here they are.
        //
        // Adding an omit-thermal flag to `SummaryModel.project` was the alternative and
        // is rejected: it changes a projection this phase has to be able to prove
        // unchanged, to save one `prefix`.
        let series = Array(summary.cpuOverview.series.prefix(2))

        let footer: String = if state == .live, let cpu {
            mode == .simple
                ? "All apps \(Format.percent(fraction: cpu.total)) · "
                    + "of which macOS itself \(Format.percent(fraction: cpu.system))"
                : "Total \(Format.percent(fraction: cpu.total)) · "
                    + "System \(Format.percent(fraction: cpu.system))"
        } else { "" }

        return PerformanceModel(
            perCore: summary.perCore,
            performanceCores: cpu?.performanceCores ?? 0,
            cpuHeadline: summary.cpuOverview.headline,
            cpuState: state,
            cpuSeries: series,
            cpuFooter: footer,
            memory: summary.memory,
            memoryMeter: summary.memoryMeter,
            titles: mode == .simple
                ? ["EACH PROCESSOR CORE", "RECENT PROCESSOR ACTIVITY", "MEMORY ALLOCATION"]
                : ["PER-CORE UTILIZATION", "CPU HISTORY", "MEMORY ALLOCATION"],
            coreLayout: summary.coreLayout
        )
    }
}
