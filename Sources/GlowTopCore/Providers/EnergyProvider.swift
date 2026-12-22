import Foundation

/// SPEC.md §5.6.3 (package power) and §5.6.4 (the ANE), one IOReport `Energy Model`
/// subscription serving both the Energy and NPU tiles (§6.3's discretion: one subscription,
/// two tiles, so one number cannot disagree with its own copy).
public struct EnergyProvider: MetricProvider {
    public let id = ProviderID.energy
    public let nominalInterval = SampleRate.hz1

    public var samplingDivisor: Int = 1 {
        didSet {
            if samplingDivisor != oldValue {
                resetBaselines()
                lastValue = nil
                lastValueAt = nil
                stretch = Stretch()
            }
        }
    }

    private var subscription: IOReportSubscription?
    private var subscriptionInitialized = false
    private var lastValue: EnergySample?
    private var lastValueAt: ContinuousClock.Instant?
    /// §5.6.3's stalled-counter rule: the deltas held since `CPU Energy` last moved.
    private var stretch = Stretch()
    /// Whether this Mac's `CPU Energy` counter is one that stands still between updates:
    /// assumed from the start on macOS 27 or later, where that was first measured, and
    /// learned on any Mac the first time a whole interval passes without it moving.
    private var counterStalls = EnergyProvider.stallsAreExpected(
        osMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    )

    /// §5.6.3's second source: the power-management groups' `Energy` histograms. Opened only
    /// on a Mac whose counter stalls, so a Mac whose counter moves never reads them.
    private var histogramSources: [(group: String, subscription: IOReportSubscription)] = []
    private var histogramsInitialized = false

    public init() {}

    private func resetBaselines() {
        subscription?.resetBaseline()
        for source in histogramSources { source.subscription.resetBaseline() }
    }

    /// The histograms' change since the last pass, one reading for each group that answered.
    /// Read on every pass once they are wanted, so their interval stays the counters' own.
    private mutating func readHistograms(
        at now: ContinuousClock.Instant, effectiveInterval: Duration
    ) -> [HistogramReading] {
        guard counterStalls else { return [] }
        if !histogramsInitialized {
            histogramsInitialized = true
            histogramSources = Self.histogramGroups().compactMap { group in
                IOReportSubscription(group: group, subGroup: Self.histogramSubGroup)
                    .map { (group: group, subscription: $0) }
            }
        }
        var readings: [HistogramReading] = []
        for source in histogramSources {
            guard case .value(let channels, let startedAt, let sampledAt) =
                    source.subscription.sampleDelta(at: now, effectiveInterval: effectiveInterval)
            else { continue }
            let elapsed = startedAt.duration(to: sampledAt).components
            readings.append(HistogramReading(
                group: source.group, channels: channels,
                seconds: Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18
            ))
        }
        return readings
    }

    public mutating func sample() -> Snapshot<EnergySample> {
        guard !PrivateAPI.disabled else { return .unavailable(reason: PrivateAPI.disabledReason) }
        if !subscriptionInitialized {
            subscriptionInitialized = true
            subscription = IOReportSubscription(group: "Energy Model", subGroup: nil)
        }
        guard let subscription else { return .unavailable(reason: "IOReport subscription failed; macOS did not provide a reason") }
        let now = ContinuousClock().now
        if let lastValue, let lastValueAt, lastValueAt.duration(to: now) < SampleInterval.minimum {
            return .value(lastValue, timestamp: lastValueAt)
        }
        let interval = nominalInterval * max(1, samplingDivisor)
        let energyDelta = subscription.sampleDelta(at: now, effectiveInterval: interval)
        let histograms = readHistograms(at: now, effectiveInterval: interval)
        switch energyDelta {
        case .warming:
            // A new baseline: whatever was held belongs to a chain that has just been cut.
            stretch = Stretch()
            return .warming
        case .failure(let reason):
            stretch = Stretch()
            return .unavailable(reason: reason)
        case .value(let channels, let startedAt, let sampledAt):
            let elapsed = startedAt.duration(to: sampledAt).components
            let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18
            // Worked on copies and written back, so no two properties are borrowed at once.
            var working = stretch
            var stalls = counterStalls
            let step = Self.advance(&working, fresh: channels, seconds: seconds, stalls: &stalls)
            stretch = working
            counterStalls = stalls

            let composed: Composition
            let reportedSeconds: Double
            switch step {
            case .invalid:
                resetBaselines()
                stretch = Stretch()
                return .unavailable(reason: "no valid energy channels or invalid energy delta")
            case .holding:
                // The counter did not move. The histograms did, if this Mac has them.
                if let estimate = Self.composeFrozen(energy: channels, seconds: seconds, histograms: histograms) {
                    composed = estimate
                    reportedSeconds = seconds
                    break
                }
                // Nothing new to report. The last reading is returned with its own time, so
                // the store marks it stalled by its usual rule, and past the limit it is no
                // longer shown as a reading at all.
                if stretch.seconds > Self.stallLimitSeconds { return .unavailable(reason: Self.stalledReason) }
                if let lastValue, let lastValueAt { return .value(lastValue, timestamp: lastValueAt) }
                return .warming
            case .reading(let deltas, let total):
                // A counter that moves after standing still for longer than this interval
                // has caught up by an amount nobody has measured. Where the histograms can
                // answer for the interval itself, they do.
                if total > seconds * Self.catchUpFactor,
                   let estimate = Self.composeFrozen(energy: channels, seconds: seconds, histograms: histograms) {
                    composed = estimate
                    reportedSeconds = seconds
                    break
                }
                let summed = deltas.map {
                    IOReportChannel(group: "Energy Model", subGroup: "", name: $0.name, unit: $0.unit, states: [], value: $0.value)
                }
                guard let counted = Self.compose(channels: summed, seconds: total) else {
                    resetBaselines()
                    stretch = Stretch()
                    return .unavailable(reason: "no valid energy channels or invalid energy delta")
                }
                composed = counted
                reportedSeconds = total
            }
            guard Self.isWithinPowerRange(composed.watts) else {
                resetBaselines()
                stretch = Stretch()
                return .unavailable(reason: "value out of range")
            }
            let sample = EnergySample(
                watts: composed.watts, cpuWatts: composed.cpuWatts, gpuWatts: composed.gpuWatts,
                aneWatts: composed.aneWatts, contributingChannels: composed.contributingChannels,
                aneSource: "IOReport Energy Model / \(composed.aneChannelName ?? Self.aneTarget)",
                dramWatts: composed.dramWatts, aneUnavailableReason: composed.aneUnavailableReason,
                aneRawEnergyDelta: composed.aneRawEnergyDelta, aneEnergyUnit: composed.aneEnergyUnit,
                sampleIntervalSeconds: reportedSeconds, cpuEstimateSource: composed.cpuEstimateSource
            )
            lastValue = sample
            lastValueAt = sampledAt
            return .value(sample, timestamp: sampledAt)
        }
    }

    struct Composition: Equatable {
        let watts: Double
        let cpuWatts: Double?
        let gpuWatts: Double?
        let aneWatts: Double?
        let dramWatts: Double?
        let contributingChannels: [String]
        let aneUnavailableReason: String?
        let aneRawEnergyDelta: Int64?
        let aneEnergyUnit: String?
        /// The channel the Neural Engine was read from, `ANE` or `ANE0`; `nil` when neither exists.
        let aneChannelName: String?
        /// Set only by `composeFrozen`: the histograms `cpuWatts` was estimated from.
        var cpuEstimateSource: String?
    }

    static let cpuTarget = "CPU Energy"
    static let gpuTarget = "GPU"
    static let aneTarget = "ANE"
    static let dramTarget = "DRAM"

    /// §5.6.3's headline set. Unchanged by phase-11: `DRAM` is read beside these three and
    /// is not summed into the tile.
    static let headlineTargets = [cpuTarget, gpuTarget, aneTarget]
    /// §14.1's fourth band only.
    static let paneOnlyTargets = [dramTarget]

    /// The channel a target is read from. The exact name first: `CPU Energy`, `GPU`, `ANE`,
    /// `DRAM` on the first reference machine. The second one numbers its parts and has no
    /// plain `GPU`, `ANE` or `DRAM` channel at all, so the part's own name followed by `0`
    /// is taken next: `GPU0`, `ANE0`, `DRAM0` (recon of 2026-12-22). Nothing else is ever
    /// matched -- not `GPU Energy`, not `GPU SRAM`, not a prefix. `CPU Energy` has no
    /// numbered form on either machine and is matched exactly.
    static func channelName(for target: String, in channels: [IOReportChannel]) -> String? {
        if channels.contains(where: { $0.name == target }) { return target }
        guard target != cpuTarget else { return nil }
        let numbered = target + "0"
        return channels.contains(where: { $0.name == numbered }) ? numbered : nil
    }

    /// §5.6.3's headline: `CPU Energy`, `GPU`, `ANE`, each selected by `channelName(for:in:)`
    /// -- never `GPU Energy` or `GPU SRAM`, the group's other two GPU-adjacent channels, a
    /// million units and one order of magnitude away respectively from what this sums. Pure
    /// and static: testable from fixture channels with no hardware.
    static func compose(channels: [IOReportChannel], seconds: Double) -> Composition? {
        guard seconds > 0, seconds.isFinite else { return nil }
        var contributing: [String] = []
        var wattsByTarget: [String: Double] = [:]

        for target in headlineTargets + paneOnlyTargets {
            guard let name = channelName(for: target, in: channels),
                  let channel = channels.first(where: { $0.name == name })
            else { continue }
            // §5.0.4: a negative delta (a reset or wrapped counter) warms the whole sample
            // rather than silently excluding one channel from the sum.
            guard channel.value >= 0 else { return nil }
            let isHeadline = headlineTargets.contains(target)
            if let joules = joules(channel.value, unit: channel.unit) {
                // D-07: §4.6.3's tooltip lists the tile's channels only; DRAM is not in that tile.
                // The name listed is the channel that was read, so `GPU0` is shown as `GPU0`.
                if isHeadline { contributing.append(name) }
                wattsByTarget[target] = joules / seconds
            } else if isHeadline {
                contributing.append("\(name) (unit ?)")
            }
        }

        // Spelled as a sum over the headline slice, not `values.reduce`, so a fifth pane-only
        // channel cannot silently join §4.6.3's tile (D-07).
        let headlineWatts = headlineTargets.compactMap { wattsByTarget[$0] }
        guard !headlineWatts.isEmpty else { return nil }
        let aneName = channelName(for: aneTarget, in: channels)
        let aneChannel = aneName.flatMap { name in channels.first(where: { $0.name == name }) }
        let aneReason: String?
        if let aneChannel {
            aneReason = wattsByTarget[aneTarget] == nil ? "Unrecognized ANE energy unit: \(aneChannel.unit)" : nil
        } else {
            aneReason = "ANE channel unavailable on this Mac"
        }
        return Composition(
            watts: headlineWatts.reduce(0, +),
            cpuWatts: wattsByTarget[cpuTarget], gpuWatts: wattsByTarget[gpuTarget], aneWatts: wattsByTarget[aneTarget],
            dramWatts: wattsByTarget[dramTarget],
            contributingChannels: contributing,
            aneUnavailableReason: aneReason,
            aneRawEnergyDelta: aneChannel?.value,
            aneEnergyUnit: aneChannel?.unit,
            aneChannelName: aneName
        )
    }

    // MARK: - §5.6.3's stalled-counter rule

    /// One target channel's delta: what is carried across a stretch.
    struct Delta: Equatable {
        let name: String
        let unit: String
        var value: Int64
    }

    /// What has been held since `CPU Energy` last moved.
    struct Stretch: Equatable {
        /// Seconds since the stretch began.
        var seconds: Double = 0
        /// The target channels' deltas summed over those seconds.
        var deltas: [Delta] = []
        /// True when the stretch began at a sample in which the counter moved. False when
        /// it began at a baseline, where nobody knows how long the counter had already
        /// been standing still.
        var startedAtMovement = false
    }

    enum Step: Equatable {
        /// The counter moved: the energy of the whole stretch, over the whole stretch.
        case reading(deltas: [Delta], seconds: Double)
        /// Nothing to report from this sample: the counter stood still, or it moved for the
        /// first time since a baseline on a Mac whose counter stalls.
        case holding
        /// A negative delta (a reset or wrapped counter, §5.0.4) or an unusable interval.
        case invalid
    }

    /// The second reference machine's first reading, on macOS 27.2: `CPU Energy` stood
    /// still for every sampled second while six cores were busy (recon of 2026-12-22).
    static func stallsAreExpected(osMajorVersion: Int) -> Bool {
        osMajorVersion >= 27
    }

    /// Past this, a held reading is too old to show as one.
    static let stallLimitSeconds: Double = 60
    static let stalledReason = "CPU energy counter is not advancing"

    /// The channels this provider can read, and nothing else: what a stretch carries is
    /// seven names at most, not the group's hundreds.
    static func targetDeltas(_ channels: [IOReportChannel]) -> [Delta] {
        var names: Set<String> = []
        for target in headlineTargets + paneOnlyTargets {
            names.insert(target)
            if target != cpuTarget { names.insert(target + "0") }
        }
        return channels.filter { names.contains($0.name) }.map { Delta(name: $0.name, unit: $0.unit, value: $0.value) }
    }

    /// §5.6.3's stalled-counter rule, one sample at a time.
    ///
    /// A processor that is running this sampler has used energy, so a `CPU Energy` delta of
    /// exactly zero over a whole interval is a counter that did not move, not a reading of
    /// 0 W. Such a sample is not reported. Its deltas and its seconds are added to the
    /// stretch, and when the counter next moves the reading is the stretch's energy over
    /// the stretch's length: the mean power since the counter last moved, which is right
    /// whenever the counter loses nothing while it stands still. Every channel is carried
    /// the same way, so the parts stay parts of one interval.
    ///
    /// On a Mac whose counter stalls, a stretch that began at a baseline is not reported:
    /// the first movement after it may carry energy from before the baseline, and that
    /// sample only marks where the next stretch starts. A Mac whose counter has never been
    /// seen to stall reports every sample exactly as it did before this rule existed. With
    /// no `CPU Energy` channel there is nothing to judge by and every sample is a reading.
    static func advance(
        _ stretch: inout Stretch, fresh channels: [IOReportChannel], seconds: Double, stalls: inout Bool
    ) -> Step {
        let fresh = targetDeltas(channels)
        guard seconds > 0, seconds.isFinite, !fresh.contains(where: { $0.value < 0 }) else { return .invalid }

        var held = stretch.deltas
        for delta in fresh {
            if let index = held.firstIndex(where: { $0.name == delta.name }) {
                let (sum, overflowed) = held[index].value.addingReportingOverflow(delta.value)
                guard !overflowed else { return .invalid }
                held[index].value = sum
            } else {
                held.append(delta)
            }
        }
        let total = stretch.seconds + seconds
        guard let processor = held.first(where: { $0.name == cpuTarget }) else {
            // Nothing to judge by: every sample is a reading, and nothing is ever held.
            stretch = Stretch()
            return .reading(deltas: held, seconds: total)
        }

        guard processor.value > 0 else {
            stalls = true
            stretch.deltas = held
            stretch.seconds = total
            return .holding
        }
        let trusted = stretch.startedAtMovement || !stalls
        stretch = Stretch(seconds: 0, deltas: [], startedAtMovement: true)
        return trusted ? .reading(deltas: held, seconds: total) : .holding
    }

    // MARK: - §5.6.3's reading where the counters do not move

    /// One power-management group's `Energy` histograms over one interval.
    struct HistogramReading {
        let group: String
        let channels: [IOReportChannel]
        let seconds: Double
    }

    static let histogramSubGroup = "Energy"
    /// The nanojoule channel §5.6.3 never sums with `GPU`. Where the millijoule counters
    /// stand still it is the one graphics counter that moves.
    static let liveGraphicsChannel = "GPU Energy"
    static let frozenNeuralReason = "Neural Engine energy counter is not advancing on this macOS"
    /// A stretch this many times the interval it ended in is a catch-up, not a reading.
    static let catchUpFactor = 1.5

    /// The management groups to try: the bare name, then one for each die.
    static let histogramGroupCandidates: [String] = ["PMP"] + (0..<8).map { "PMP\($0)" }

    /// Which candidate groups this Mac has, each with at least one cluster histogram. Asked
    /// once, of IOReport's own channel list for that group and subgroup.
    static func histogramGroups() -> [String] {
        guard IOReport.available else { return [] }
        return histogramGroupCandidates.filter { group in
            guard let raw = IOReport.copyChannelsInGroup(group, histogramSubGroup) else { return false }
            defer { IOReport.releaseRaw(raw) }
            return IOReport.decodeChannels(raw).contains { PowerHistogram.isClusterChannel(name: $0.name) }
        }
    }

    /// The reading for an interval in which `CPU Energy` did not move.
    ///
    /// Processor power is the sum of `PowerHistogram.sampledWatts` over every cluster
    /// histogram, the SRAM rails included: an estimate, and marked as one. Graphics is the
    /// millijoule channel if it moved and the nanojoule one otherwise. The Neural Engine
    /// and memory have no reading at all, because a counter that stands still cannot be
    /// told from a part that is idle.
    ///
    /// `nil` when there is no cluster histogram, when one of them cannot be read, or when
    /// none of them holds a single reading: a processor that is running this code was on.
    static func composeFrozen(
        energy channels: [IOReportChannel], seconds: Double, histograms: [HistogramReading]
    ) -> Composition? {
        guard seconds > 0, seconds.isFinite else { return nil }
        func clusters(_ reading: HistogramReading) -> [IOReportChannel] {
            reading.channels.filter { PowerHistogram.isClusterChannel(name: $0.name) }
        }
        // The bare group where it carries the clusters; the per-die groups where it does not.
        let whole = histograms.filter { $0.group == "PMP" && !clusters($0).isEmpty }
        let used = whole.isEmpty ? histograms.filter { !clusters($0).isEmpty } : whole
        guard !used.isEmpty else { return nil }

        var processorWatts = 0.0
        var readings: UInt64 = 0
        var sources: [String] = []
        for reading in used.sorted(by: { $0.group < $1.group }) {
            var names: [String] = []
            for channel in clusters(reading).sorted(by: { $0.name < $1.name }) {
                guard let estimate = PowerHistogram.sampledWatts(states: channel.states, seconds: reading.seconds)
                else { return nil }
                processorWatts += estimate.watts
                readings += estimate.samples
                names.append(channel.name)
            }
            sources.append("\(reading.group) \(histogramSubGroup): \(names.joined(separator: ", "))")
        }
        guard readings > 0 else { return nil }

        var graphicsWatts: Double?
        var graphicsChannel: String?
        let counted = channelName(for: gpuTarget, in: channels).flatMap { name in channels.first { $0.name == name } }
        if let counted, counted.value > 0, let joules = joules(counted.value, unit: counted.unit) {
            graphicsWatts = joules / seconds
            graphicsChannel = counted.name
        } else if let live = channels.first(where: { $0.name == liveGraphicsChannel }), live.value >= 0,
                  let joules = joules(live.value, unit: live.unit) {
            graphicsWatts = joules / seconds
            graphicsChannel = live.name
        }

        return Composition(
            watts: processorWatts + (graphicsWatts ?? 0),
            cpuWatts: processorWatts, gpuWatts: graphicsWatts, aneWatts: nil, dramWatts: nil,
            contributingChannels: graphicsChannel.map { [$0] } ?? [],
            aneUnavailableReason: frozenNeuralReason,
            aneRawEnergyDelta: nil, aneEnergyUnit: nil,
            aneChannelName: channelName(for: aneTarget, in: channels),
            cpuEstimateSource: sources.joined(separator: "; ")
        )
    }

    /// `raw` is IOReport's own cumulative-energy delta over the sample interval, in `unit`.
    /// The `/1000` (and its siblings) live here, not in the rate expression, so a unit
    /// change cannot leave a bare `/1000` behind that quietly stops being right.
    static func joules(_ raw: Int64, unit: String) -> Double? {
        switch unit {
        case "J": return Double(raw)
        case "mJ": return Double(raw) / 1_000
        case "uJ": return Double(raw) / 1_000_000
        case "nJ": return Double(raw) / 1_000_000_000
        default: return nil
        }
    }

    /// §5.6.5's sanity bound. It exists to catch a unit wrong by orders of magnitude, not
    /// to describe any one machine: it has to sit above the largest supply a Mac ships
    /// with and far below a milliwatt reading taken as watts. 200 W, the bound until M04,
    /// was a laptop's ceiling and sat under a desktop's 480 W supply.
    static let powerRange = 0.0...1000.0

    static func isWithinPowerRange(_ watts: Double) -> Bool {
        powerRange.contains(watts)
    }

}
