// SPEC.md §4.11 supplementary deterministic interpretation fixtures.
// Run from the repository root after building Debug with testing enabled:
// swiftc -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
//   -I .build/debug scripts/check-interpretations.swift \
//   .build/debug/GlowTopCore.o -o .build/check-interpretations
// .build/check-interpretations
// This runner uses simulated counters and timestamps. It does not induce memory pressure,
// read private hardware, certify measurements, or replace the full Swift Testing suite.
import Darwin
import Foundation
@testable import GlowTopCore

var passed = 0
var failures: [String] = []
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if condition() { passed += 1 } else { failures.append(message); print("FAIL: \(message)") }
}
func near(_ actual: Double?, _ expected: Double, _ message: String) {
    check(actual.map { abs($0 - expected) < 0.000_001 } == true, message)
}
func section(_ name: String, _ body: () -> Void) {
    let before = failures.count
    let start = passed
    body()
    print("\(failures.count == before ? "PASS" : "FAIL"): \(name) (\(passed - start) checks passed)")
}
let origin = ContinuousClock().now
func at(_ seconds: Double) -> ContinuousClock.Instant { origin.advanced(by: .seconds(seconds)) }
func memory(_ pressure: Int?, allocation: UInt64 = 95, reason: String? = nil) -> MemorySample {
    MemorySample(resident: allocation, reclaimable: 3, free: 2, total: 100,
                 active: allocation, wired: 0, compressed: 0, swapUsed: 80, pageSize: 1,
                 inactive: 3, purgeable: 0, speculative: 0, cached: 3,
                 pressureLevel: pressure, pressureUnavailableReason: reason)
}
func energy(_ power: Double?, reason: String? = nil) -> EnergySample {
    EnergySample(watts: 2 + (power ?? 0), cpuWatts: 2, gpuWatts: 0, aneWatts: power,
                 contributingChannels: ["CPU Energy", "GPU", "ANE"],
                 aneUnavailableReason: reason, aneRawEnergyDelta: power.map { Int64($0 * 1_000_000) },
                 aneEnergyUnit: "uJ", sampleIntervalSeconds: 1)
}
func channel(_ value: Int64, name: String = "ANE", unit: String = "mJ") -> IOReportChannel {
    IOReportChannel(group: "Energy Model", subGroup: "", name: name, unit: unit, states: [], value: value)
}
func frame<T: Sendable>(_ value: T?, _ state: MetricState = .live,
                       interval: Duration = .seconds(1)) -> MetricStore.Frame<T> {
    .init(previous: nil, current: value, sampledAt: value == nil ? nil : origin,
          interval: interval, state: state)
}
func frames(pressure: Int? = 1, memoryState: MetricState = .live,
            energySample: EnergySample = energy(0), energyState: MetricState = .live,
            cooling: ThermalPressure = .nominal, coolingAt: ContinuousClock.Instant? = origin,
            thermalSample: ThermalSample? = nil,
            health: [ProviderHealth] = [], observations: [TimestampedObservation<MemorySample>] = [],
            cpuActivity: [TimestampedObservation<Double>] = []) -> SummaryFrames {
    let cpu = CPUSample(perCore: [0.1], total: 0.1, user: 0.08, system: 0.02,
                        idle: 0.9, nice: 0, logicalCount: 1, performanceCores: 1, efficiencyCores: 0)
    let gpu = GPUSample(utilization: 0.1, source: "fixture", uncertain: true,
                        chipName: "Fixture", coreCount: 1, idleStateName: "IDLE")
    return SummaryFrames(
        cpu: frame(cpu), memory: frame(memory(pressure), memoryState),
        disk: frame(nil), network: frame(nil), processes: frame(nil), gpu: frame(gpu),
        energy: frame(energySample, energyState), thermal: frame(thermalSample), frequency: frame(nil),
        cpuTotal: [], cpuSystem: [], memoryHistory: observations.compactMap(\.value),
        diskHistory: [], networkHistory: [], gpuHistory: [], energyHistory: [],
        temperatureHistory: [], temperatureNames: [], powerSource: nil, thermalPressure: cooling,
        generation: 1, health: health, capturedAt: origin, cpuObservations: cpuActivity,
        memoryObservations: observations, thermalPressureSampledAt: coolingAt
    )
}

section("OS memory pressure and shared presentation") {
    let expected: [(Int, String, String)] = [
        (1, "Memory is comfortable", "textSecondary"),
        (2, "Memory is under pressure", "warning"),
        (4, "Memory pressure is high", "critical")
    ]
    for (raw, headline, token) in expected {
        let interpretation = MemoryInterpretation(sample: memory(raw), frameState: .live)
        check(interpretation.headline == headline, "OS \(raw) headline")
        check(interpretation.colorToken == token && interpretation.verdict.colorToken == token, "OS \(raw) color consistency")
        let snapshot = frames(pressure: raw)
        let technical = SummaryModel.project(snapshot)
        let simple = technical.simplified(frames: snapshot, previous: nil).0
        let performance = PerformanceModel.project(snapshot, mode: .simple)
        check(technical.memory.headline == headline && simple.memory.headline == headline, "Summary modes share OS \(raw)")
        check(performance.memory.headline == headline && performance.memory.verdict?.colorToken == token, "Performance shares OS \(raw)")
        check(technical.memoryMeter.caption == "Allocation", "Allocation is explicitly labelled")
        check(technical.memoryMeter.colorToken != "critical" && technical.memoryMeter.colorToken != "warning", "Allocation quantity is not a health warning")
    }
    let normal = MemoryInterpretation(sample: memory(1), frameState: .live)
    check(normal.state == .comfortable && normal.suggestion.isEmpty, "95% allocation and existing swap alone need no action")
    check(MemoryInterpretation(sample: memory(2), frameState: .live).suggestion.contains("If your Mac feels slow"), "Warning guidance is conditional")
    check(MemoryInterpretation(sample: memory(4), frameState: .live).suggestion.contains("may help"), "Critical guidance is proportionate")
    for raw in [nil, 0, 3, 8, -1] as [Int?] {
        for allocation in [UInt64(0), 95] {
            check(MemoryInterpretation(sample: memory(raw, allocation: allocation), frameState: .live).state == .unknown,
                  "Unknown OS value \(String(describing: raw)) is not inferred from allocation \(allocation)")
        }
    }
}

section("Memory transition, recovery, history, and availability") {
    let observations: [TimestampedObservation<MemorySample>] = [
        .init(observedAt: at(-5), value: memory(1), state: .live),
        .init(observedAt: at(-4), value: memory(2), state: .live),
        .init(observedAt: at(-3), value: memory(4), state: .live),
        .init(observedAt: at(-2), value: nil, state: .unavailable(reason: "unsupported")),
        .init(observedAt: at(-1), value: memory(1), state: .live)
    ]
    let history = MemoryInterpretation.history(observations)
    check(history.map(\.state) == [.comfortable, .warning, .critical, .unavailable, .comfortable], "Pressure transitions and missing gap preserved")
    check(history.map(\.colorToken) == ["textSecondary", "warning", "critical", "textDisabled", "textSecondary"], "Each historical point carries its own color")
    let recovered = MemoryInterpretation.history(observations + [.init(observedAt: origin, value: memory(1), state: .live)])
    check(Array(recovered.prefix(history.count)) == history, "Recovery never recolors history")
    let projected = SummaryModel.project(frames(observations: observations))
    check(projected.memory.pressureHistory == history, "Card passes original historical interpretation through")
    check(projected.memory.pressureHistoryEndAt == origin, "History retains actual viewport time")
    check(MemoryInterpretation(sample: memory(1), frameState: .stalled).state == .stale, "Stale pressure cannot remain comfortable")
    check(MemoryInterpretation(sample: memory(1), frameState: .warming).state == .warming, "Warming does not reuse healthy verdict")
    check(MemoryInterpretation(sample: nil, frameState: .live).state == .unavailable, "Missing payload is unavailable")
    let denied = MemoryInterpretation(sample: memory(1), frameState: .unavailable(reason: "permission denied"))
    check(denied.badge == "Permission denied" && denied.explanation.contains("permission denied"), "Confirmed permission failure exposed")
}

section("Actual timestamp activity and honest overall status") {
    let activity: [TimestampedObservation<Double>] = [
        .init(observedAt: at(-20), value: 1, state: .live),
        .init(observedAt: at(-5), value: 0.4, state: .live),
        .init(observedAt: origin, value: 0.2, state: .live)
    ]
    near(ActivityWindow.mean(activity, endingAt: origin, interval: .seconds(5)), 0.3, "Ten-second time-weighted mean excludes old activity")
    let gap: [TimestampedObservation<Double>] = [
        .init(observedAt: at(-20), value: 1, state: .live),
        .init(observedAt: at(-1), value: nil, state: .unavailable(reason: "missing"))
    ]
    check(ActivityWindow.mean(gap, endingAt: origin, interval: .seconds(1)) == nil, "Missing activity is neither zero nor extended old busy work")
    let busy = frames(cpuActivity: [-2.0, -1.0, 0.0].map { .init(observedAt: at($0), value: 0.95, state: .live) })
    let busyStatus = SummaryModel.project(busy).simplified(frames: busy, previous: nil).0.status
    check(busyStatus.phrase.contains("busy") && busyStatus.phraseToken == "textSecondary", "Busy CPU remains informational")
    check(busyStatus.nextStep.isEmpty, "Ordinary busy work has no corrective action")
    check(SummaryModel.project(busy).perCore.allSatisfy { !$0.label.isEmpty },
          "Live per-core presentation exposes values to VoiceOver")
    let hotSensor = ThermalSample(sensors: [.init(name: "fixture", celsius: 101)],
                                  maxCelsius: 101, rejected: [])
    let nominalCooling = SummaryModel.project(frames(thermalSample: hotSensor))
    check(nominalCooling.meters[2].colorToken == "accentThermal",
          "Raw sensor temperature cannot contradict the OS cooling verdict")
    let unknown = frames(pressure: nil)
    check(SummaryModel.project(unknown).simplified(frames: unknown, previous: nil).0.status.phrase == "Some readings are unavailable or not current.", "Unknown memory qualifies whole-Mac conclusion")
    let partial = frames(pressure: 4, health: [.init(id: .gpu, state: .unavailable(reason: "unsupported"))])
    let partialStatus = SummaryModel.project(partial).simplified(frames: partial, previous: nil).0.status
    check(partialStatus.phrase == "Memory pressure is high.", "Known problem remains visible with partial coverage")
    check(partialStatus.nextStep.contains("unavailable") && partialStatus.nextStep.contains("may help"), "Known problem keeps useful action and coverage limitation")
    let staleCooling = frames(coolingAt: at(-3))
    check(staleCooling.thermalPressureState == .stalled, "Cooling sidecar freshness is checked")
    check(SummaryModel.project(staleCooling).simplified(frames: staleCooling, previous: nil).0.status.phrase.contains("unavailable"), "Stale cooling cannot establish health")
    check(frames(cooling: .unknown).thermalPressureState != .live, "Unrecognized cooling is not nominal")
}

section("Freshness, occlusion, and reused readings") {
    check(SampleInterval.staleInterval(.milliseconds(100)) == .seconds(2), "Fast source stale floor is two seconds")
    check(SampleInterval.staleInterval(.seconds(10)) == .seconds(20), "Occluded stale limit tracks effective cadence")
    check(SampleInterval.maximumDeltaInterval(.seconds(1)) == .seconds(5), "Ordinary delta maximum is five seconds")
    check(SampleInterval.maximumDeltaInterval(.seconds(10)) == .seconds(20), "Occluded delta maximum is twice cadence")
    check(SampleInterval.classify(from: origin, to: at(0.01)) == .toosoon, "Too-soon delta rejected")
    check(SampleInterval.classify(from: origin, to: at(10), effectiveInterval: .seconds(10)) == .usable(seconds: 10), "Ten-second occlusion interval usable")
    check(SampleInterval.classify(from: origin, to: at(21), effectiveInterval: .seconds(10)) == .stale, "Sleep-sized gap invalidates delta")
    var slot = MetricStore.Slot<Double>(.seconds(1))
    slot.store(.value(2, timestamp: origin))
    slot.store(.value(2, timestamp: origin))
    check(slot.frame(effectiveInterval: .seconds(10), now: at(19)).state == .live, "Expected occlusion delay stays live")
    check(slot.frame(effectiveInterval: .seconds(10), now: at(21)).state == .stalled, "Overdue occlusion sample becomes stale")
    check(slot.frame(now: at(3)).state == .stalled && slot.sampledAt == origin, "Reused sample never advances timestamp")
    var history = RingBuffer<TimestampedObservation<Double>>(capacity: 4)
    check(MetricStore.appendObservation(.init(observedAt: origin, value: 0, state: .live), to: &history), "Measured zero gets a history point")
    check(!MetricStore.appendObservation(.init(observedAt: origin, value: 0, state: .live), to: &history), "Reused timestamp creates no extra history")
    let gap = TimestampedObservation<Double>(.unavailable(reason: "permission denied"), attemptedAt: at(1))
    check(MetricStore.appendObservation(gap, to: &history), "Failed attempt records a history gap")
    check(history.elements[0].value == 0 && history.elements[1].value == nil, "Gaps remain distinct from measured zero")
}

section("Injected IOReport failures and baseline recovery") {
    var values: [Int?] = [100, nil, 500, 510]
    var released: [Int] = []
    let sampler = IOReportDeltaSampler(read: { values.removeFirst() },
                                      delta: { [channel(Int64($1 - $0))] },
                                      release: { released.append($0) })
    if case .warming = sampler.sample(at: origin, effectiveInterval: .seconds(1)) { check(true, "baseline") }
    else { check(false, "First counter must warm") }
    if case .failure = sampler.sample(at: at(1), effectiveInterval: .seconds(1)) { check(true, "failure") }
    else { check(false, "Failed read must report failure") }
    check(released == [100], "Failed read clears old counter")
    if case .warming = sampler.sample(at: at(2), effectiveInterval: .seconds(1)) { check(true, "rebaseline") }
    else { check(false, "Recovery must establish new baseline") }
    if case .value(let channels, let start, let end) = sampler.sample(at: at(3), effectiveInterval: .seconds(1)) {
        check(channels.first?.value == 10 && start == at(2) && end == at(3), "Delta and timestamps use the same recovered pair")
    } else { check(false, "Second recovery sample must yield delta") }

    var counter = 0
    var deltaFails = true
    let failingDelta = IOReportDeltaSampler(read: { counter += 10; return counter },
        delta: { first, last in
            if deltaFails { deltaFails = false; return nil }
            return [channel(Int64(last - first))]
        }, release: { _ in })
    _ = failingDelta.sample(at: origin, effectiveInterval: .seconds(1))
    _ = failingDelta.sample(at: at(0.01), effectiveInterval: .seconds(1))
    check(counter == 10, "Too-soon sampling neither reads nor moves counter")
    if case .failure = failingDelta.sample(at: at(1), effectiveInterval: .seconds(1)) { check(true, "delta failure") }
    else { check(false, "Failed delta must report failure") }
    if case .warming = failingDelta.sample(at: at(2), effectiveInterval: .seconds(1)) { check(true, "delta rebaseline") }
    else { check(false, "Failed delta must rebaseline") }
    if case .value(_, let start, _) = failingDelta.sample(at: at(3), effectiveInterval: .seconds(1)) {
        check(start == at(2), "Failed delta does not leave stale timestamp")
    } else { check(false, "Delta recovery must resume") }
    if case .warming = failingDelta.sample(at: at(30), effectiveInterval: .seconds(10)) { check(true, "sleep reset") }
    else { check(false, "Sleep-sized gap must warm") }
    failingDelta.reset()
    if case .warming = failingDelta.sample(at: at(31), effectiveInterval: .seconds(1)) { check(true, "cadence reset") }
    else { check(false, "Cadence reset must warm") }
}

section("Neural Engine units, zero, tiny power, and missing channels") {
    for (unit, raw) in [("J", Int64(1)), ("mJ", 1_000), ("uJ", 1_000_000), ("nJ", 1_000_000_000)] {
        near(EnergyProvider.compose(channels: [channel(raw, unit: unit)], seconds: 2)?.aneWatts,
             0.5, "\(unit) energy divided by actual seconds gives watts")
    }
    check(EnergyProvider.compose(channels: [channel(0)], seconds: 1)?.aneWatts == 0, "Measured zero is available power")
    check(EnergyProvider.compose(channels: [channel(-1)], seconds: 1) == nil, "Negative counter is invalid")
    check(EnergyProvider.compose(channels: [channel(1)], seconds: .nan) == nil, "Nonfinite interval is invalid")
    let missing = EnergyProvider.compose(channels: [channel(100, name: "CPU Energy")], seconds: 1)
    check(missing?.aneWatts == nil && missing?.aneUnavailableReason?.contains("unavailable") == true, "Missing ANE is not zero")
    let unknown = EnergyProvider.compose(channels: [channel(100, name: "CPU Energy"), channel(4, unit: "ticks")], seconds: 1)
    check(unknown?.aneWatts == nil && unknown?.aneEnergyUnit == "ticks" && unknown?.aneRawEnergyDelta == 4, "Unknown units preserve raw evidence without watts")
    check(Format.neuralPower(watts: 0) == "0 W", "Zero remains exact zero")
    check(Format.neuralPower(watts: 0.000_001) == "<0.1 mW", "Tiny positive power never rounds to measured zero")
    check(Format.neuralPower(watts: 0.003) == "3.0 mW", "Low power uses milliwatts")
    check(energy(0).aneState(parent: .live) == .live, "Zero channel is live")
    check(energy(0).aneState(parent: .stalled) == .stalled, "Retained power preserves stale state")
    check(energy(nil).aneState(parent: .live) != .live, "Missing channel cannot inherit package availability")
    check(energy(nil, reason: "permission denied").aneState(parent: .live) == .unavailable(reason: "permission denied"), "Confirmed ANE permission reason preserved")
    for power in [0, 0.000_001, 0.003, 12] {
        let snapshot = frames(energySample: energy(power))
        let technical = SummaryModel.project(snapshot)
        let simple = technical.simplified(frames: snapshot, previous: nil).0
        let card = simple.tiles[4]
        check(card.headline == technical.tiles[4].headline && !card.headline.contains("%"), "Both modes expose power, not capacity, for \(power) W")
        check(card.verdict == nil && card.details.contains("Neural Engine") && card.details.contains("uJ"), "No invented activity band; raw provenance retained")
    }
    let data = try! JSONEncoder().encode(energy(0.003))
    check(!String(decoding: data, as: UTF8.self).contains("aneUtilization"), "Serialized telemetry removes utilization claim")
}

section("Relative process energy scores and filtering") {
    check(ProcessProvider.energyImpact(deltas: [1: 1, 2: 1]) == [1: 100, 2: 100], "Tied maxima each score 100")
    let scores = ProcessProvider.energyImpact(deltas: [1: 2, 2: 1, 3: 0])
    check(scores == [1: 100, 2: 50, 3: 0], "Score measures relative increase and preserves measured zero")
    check(ProcessProvider.energyImpact(deltas: [1: 0, 2: 0]).isEmpty, "All-zero denominator has undefined scores")
    check(EnergyScore.text(0) == "0" && EnergyScore.text(nil) == Format.unknown, "Zero and undefined scores differ")
    check(!EnergyScore.text(100).contains("%") && EnergyScore.title == "Energy score", "Score cannot read as battery percentage")
    check(EnergyScore.text(50, state: .stalled) == "50 · stale", "Stale score is explicitly marked")
    check(EnergyScore.text(50, state: .unavailable(reason: "denied")) == Format.unknown, "Unavailable score cannot look current")
    let rows = [
        ProcessRow(pid: 1, name: "highest", cpuPercent: 0, residentBytes: 0, threadCount: 1, energyImpact: 100),
        ProcessRow(pid: 2, name: "half", cpuPercent: 0, residentBytes: 0, threadCount: 1, energyImpact: 50),
        ProcessRow(pid: 3, name: "tied", cpuPercent: 0, residentBytes: 0, threadCount: 1, energyImpact: 50)
    ]
    let sample = ProcessSample(rows: rows, totalCount: 3, inspectableCount: 3, enumerationMilliseconds: 1)
    let filtered = ProcessesModel.project(sample, sort: .energy, ascending: false, search: "half")
    check(filtered.rows.map(\.energyText) == ["50"], "Filtering preserves full-snapshot scale")
    let sorted = ProcessesModel.project(sample, sort: .energy, ascending: false, search: "")
    check(sorted.rows.map(\.pid) == [1, 2, 3], "Energy ties retain stable ordering")
    let stale = ProcessesModel.project(sample, sort: .energy, ascending: false, search: "half", state: .stalled)
    check(stale.rows.first?.energyText == "50 · stale" && stale.rows.first?.energyHelp.contains("Last recorded") == true, "Process projection carries freshness")
    check(EnergyScore.legend == "100 is the highest measured process this update." && EnergyScore.explanation.contains("not battery percentage or watts"), "Scale and units are explained")
}

// The store is never started: only fixture snapshots enter its actor and charts.
let asyncStart = passed
let asyncFailures = failures.count
let fixtureStore = MetricStore()
let fixtureNow = ContinuousClock().now
let fixtureCPU = CPUSample(perCore: [0.2], total: 0.2, user: 0.1, system: 0.1, idle: 0.8,
                           nice: 0, logicalCount: 1, performanceCores: 1, efficiencyCores: 0)
let fixtureDisk = DiskSample(readBytesPerSecond: 10, writeBytesPerSecond: 20,
                             readOpsPerSecond: 1, writeOpsPerSecond: 1, busyPercent: 10,
                             totalBytesRead: 100, totalBytesWritten: 200, deviceCount: 1)
let fixtureNetwork = NetworkSample(bytesInPerSecond: 10, bytesOutPerSecond: 20,
                                   packetsInPerSecond: 1, packetsOutPerSecond: 1,
                                   totalBytesIn: 100, totalBytesOut: 200, errorsIn: 0, errorsOut: 0,
                                   primaryInterface: "fixture", primaryAddress: nil,
                                   primaryBytesIn: 100, primaryBytesOut: 200)
let fixtureGPU = GPUSample(utilization: 0.2, source: "fixture", uncertain: true,
                           chipName: nil, coreCount: nil, idleStateName: nil)
for index in 0..<3 {
    let time = fixtureNow.advanced(by: .milliseconds((index - 2) * 250))
    let failed = index == 1
    await fixtureStore.ingest(cpu: failed ? .unavailable(reason: "fixture") : .value(fixtureCPU, timestamp: time),
                              memory: failed ? .warming : .value(memory(1), timestamp: time), attemptedAt: time)
    await fixtureStore.ingest(disk: failed ? .warming : .value(fixtureDisk, timestamp: time),
                              network: failed ? .unavailable(reason: "fixture") : .value(fixtureNetwork, timestamp: time),
                              attemptedAt: time)
    await fixtureStore.ingest(gpu: failed ? .warming : .value(fixtureGPU, timestamp: time),
                              frequency: .warming, attemptedAt: time)
}
let recoveredFrames = await fixtureStore.summaryFrames()
let recoveredCharts = SummaryModel.project(recoveredFrames)
let charts: [(String, [SeriesDescriptor])] = [
    ("CPU", recoveredCharts.cpuOverview.series), ("allocation", recoveredCharts.memory.series),
    ("disk", recoveredCharts.tiles[0].series), ("network", recoveredCharts.tiles[1].series),
    ("GPU", recoveredCharts.tiles[3].series)
]
for (name, series) in charts {
    check(!series.isEmpty && series.allSatisfy {
        $0.values.count == 3 && $0.values[0].isFinite && $0.values[1].isNaN && $0.values[2].isFinite
    }, "\(name) chart retains a visible failed-sample gap after recovery")
}
var silentGap = RingBuffer<TimestampedObservation<Double>>(capacity: 8)
MetricStore.appendObservation(.init(observedAt: fixtureNow, value: 0.2, state: .live),
                              to: &silentGap, interval: .seconds(1))
MetricStore.appendObservation(.init(observedAt: fixtureNow.advanced(by: .seconds(5)), value: 0.3, state: .live),
                              to: &silentGap, interval: .seconds(1))
check(silentGap.elements.count == 3 && silentGap.elements[1].state == .stalled
      && silentGap.elements[1].value == nil
      && silentGap.elements[1].observedAt == fixtureNow.advanced(by: .seconds(2)),
      "Unsampled elapsed time inserts a gap at the actual freshness boundary")
let frequencyStore = MetricStore()
let cluster = ClusterFrequency(name: "PCPU", label: "P", coreCount: 1,
                                states: [.init(name: "V0", megahertz: 1000, residencyFraction: 1, isIdle: false)],
                                averageMegahertz: 1000, maxMegahertz: 1000,
                                tableSource: "fixture", missingTableKey: nil)
let frequency = FrequencySample(performanceMegahertz: 1000, maxMegahertz: 1000, fraction: 1,
                                 stateCount: 1, tableSource: "fixture", clusters: [cluster])
await frequencyStore.ingest(gpu: .warming, frequency: .value(frequency, timestamp: fixtureNow), attemptedAt: fixtureNow)
await frequencyStore.ingest(gpu: .warming, frequency: .value(frequency, timestamp: fixtureNow),
                            attemptedAt: fixtureNow.advanced(by: .milliseconds(500)))
let reusedFrequency = await frequencyStore.summaryFrames()
check(reusedFrequency.clusterHistory.first?.residency.count == 1, "Cached frequency does not advance measured history")
await frequencyStore.ingest(gpu: .warming, frequency: .unavailable(reason: "fixture"),
                            attemptedAt: fixtureNow.advanced(by: .seconds(1)))
await frequencyStore.ingest(gpu: .warming, frequency: .value(frequency, timestamp: fixtureNow.advanced(by: .seconds(2))),
                            attemptedAt: fixtureNow.advanced(by: .seconds(2)))
let recoveredFrequency = await frequencyStore.summaryFrames()
let clusterHistory = recoveredFrequency.clusterHistory.first
check(clusterHistory?.residency.count == 3 && clusterHistory?.residency[1][0].isNaN == true
      && clusterHistory?.averageMegahertz[1].isNaN == true, "Frequency recovery preserves missing residency and speed")
check(clusterHistory.map { PowerFreqModel.histogramShares($0.residency, stateCount: 1) } == [1],
      "Missing frequency samples never become zero residency in histogram")
print("\(failures.count == asyncFailures ? "PASS" : "FAIL"): Actor ingestion, visible gaps, and cached-frequency history (\(passed - asyncStart) checks passed)")

print("\(passed) simulated checks passed; \(failures.count) failed.")
print("Supplementary simulated fixtures; run the full Swift Testing suite separately. No hardware accuracy certification.")
exit(failures.isEmpty ? 0 : 1)
