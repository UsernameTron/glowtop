import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §4. Phase-03 sub-step 1.4.
    ///
    /// This is where this project's recurring defect class lives: a projection that returns a
    /// plausible number instead of an error. Every test here asserts against that shape rather
    /// than against "does it run".
    final class SummaryModelTests {
        private var now: ContinuousClock.Instant { ContinuousClock().now }

        // MARK: - Fixtures

        private func cpuSample(total: Double = 0.158, system: Double = 0.03) -> CPUSample {
            CPUSample(
                perCore: [0.1, 0.9, 0.2, 0.05], total: total, user: total - system, system: system,
                idle: 1 - total, nice: 0, logicalCount: 4, performanceCores: 2, efficiencyCores: 2
            )
        }

        private func memorySample(pressureLevel: Int? = 1, swapUsed: UInt64? = 0) -> MemorySample {
            // 48 GB machine: resident 20 GB, reclaimable 18.4 GB, free 9 GB.
            let gb: UInt64 = 1024 * 1024 * 1024
            let reclaimable: UInt64 = UInt64(18.4 * Double(gb))
            let speculative: UInt64 = UInt64(4.4 * Double(gb))
            return MemorySample(
                resident: 20 * gb,
                reclaimable: reclaimable,
                free: 9 * gb,
                total: 48 * gb,
                active: 12 * gb,
                wired: 6 * gb,
                compressed: 2 * gb,
                swapUsed: swapUsed,
                pageSize: 16384,
                inactive: 10 * gb,
                purgeable: 4 * gb,
                speculative: speculative,
                cached: 10 * gb, pressureLevel: pressureLevel
            )
        }

        private func processSample() -> ProcessSample {
            var rows: [ProcessRow] = []
            for index in 0..<20 {
                let pid = Int32(100 + index)
                let cpu: Double? = index == 0 ? nil : Double(50 - index)
                let resident = UInt64(index + 1) * 1024 * 1024
                rows.append(ProcessRow(pid: pid, name: "proc\(index)", cpuPercent: cpu,
                                       residentBytes: resident, threadCount: 3))
            }
            return ProcessSample(rows: rows, totalCount: 839, inspectableCount: 504,
                                 enumerationMilliseconds: 5.4)
        }

        private func gpuSample(utilization: Double = 0.42) -> GPUSample {
            GPUSample(utilization: utilization, source: "IOReport", uncertain: false,
                      chipName: "Apple M4 Pro", coreCount: 20, idleStateName: "IDLE")
        }

        private func energySample(watts: Double = 8.4, aneWatts: Double? = 1.0) -> EnergySample {
            EnergySample(watts: watts, cpuWatts: 4.0, gpuWatts: 3.0, aneWatts: aneWatts,
                         contributingChannels: ["CPU Energy", "GPU", "ANE"])
        }

        private func thermalSample(maxCelsius: Double = 45.0) -> ThermalSample {
            ThermalSample(sensors: [ThermalSample.Sensor(name: "tdie1", celsius: maxCelsius)],
                         maxCelsius: maxCelsius, rejected: [])
        }

        private func frequencySample(fraction: Double = 0.4) -> FrequencySample {
            FrequencySample(performanceMegahertz: 1600, maxMegahertz: 4000, fraction: fraction,
                            stateCount: 5, tableSource: "device-tree:voltage-states5-sram")
        }

        private func frame<T: Sendable>(_ value: T?, _ state: MetricState,
                                        interval: Duration = SampleRate.hz10)
            -> MetricStore.Frame<T> {
            MetricStore.Frame(previous: nil, current: value, sampledAt: value == nil ? nil : now,
                              interval: interval, state: state)
        }

        private func frames(
            cpu: MetricState = .live, memory: MetricState = .live, disk: MetricState = .live,
            network: MetricState = .live, processes: MetricState = .live,
            gpuState: MetricState = .unavailable(reason: MetricStore.notBuiltReason), gpu: GPUSample? = nil,
            energyState: MetricState = .unavailable(reason: MetricStore.notBuiltReason), energy: EnergySample? = nil,
            thermalState: MetricState = .unavailable(reason: MetricStore.notBuiltReason), thermal: ThermalSample? = nil,
            frequencyState: MetricState = .unavailable(reason: MetricStore.notBuiltReason),
            frequency: FrequencySample? = nil,
            temperatureHistory: [[Double]] = [], temperatureNames: [String] = [],
            powerSource: PowerSourceInfo? = nil, thermalPressure: ThermalPressure = .nominal,
            extraHealth: [ProviderHealth]? = nil, memoryHistory: [MemorySample] = [],
            cpuTotal: [Double]? = nil, samplingDivisor: Int = 1,
            memoryPayload: MemorySample? = nil, memoryObservations: [TimestampedObservation<MemorySample>] = [],
            cpuPayload: CPUSample? = nil, topology: HardwareTopology? = nil,
            processPayload: ProcessSample? = nil
        ) -> SummaryFrames {
            let health = extraHealth ?? [
                ProviderHealth(id: .cpu, state: cpu), ProviderHealth(id: .memory, state: memory),
                ProviderHealth(id: .disk, state: disk), ProviderHealth(id: .network, state: network),
                ProviderHealth(id: .process, state: processes),
                ProviderHealth(id: .gpu, state: gpuState), ProviderHealth(id: .npu, state: energyState),
                ProviderHealth(id: .energy, state: energyState),
                ProviderHealth(id: .thermal, state: thermalState),
                ProviderHealth(id: .frequency, state: frequencyState),
            ]
            let captured = now
            let totals = cpuTotal ?? [0.1, 0.2, 0.158]
            let cpuInterval = Duration.milliseconds(100 * samplingDivisor)
            let cpuObservations = totals.enumerated().map { index, value in
                TimestampedObservation(observedAt: captured.advanced(by: .seconds(-Double(totals.count - 1 - index) * 0.1 * Double(samplingDivisor))), value: value, state: cpu)
            }
            return SummaryFrames(
                cpu: frame(cpu == .live ? (cpuPayload ?? cpuSample()) : nil, cpu, interval: cpuInterval),
                memory: frame(memory == .live ? (memoryPayload ?? memorySample()) : nil, memory),
                disk: frame(disk == .live ? DiskSample(
                    readBytesPerSecond: 13_002_342, writeBytesPerSecond: 3_250_585,
                    readOpsPerSecond: 40, writeOpsPerSecond: 12, busyPercent: 4.0,
                    totalBytesRead: 1, totalBytesWritten: 1, deviceCount: 2) : nil, disk,
                    interval: SampleRate.hz4),
                network: frame(network == .live ? NetworkSample(
                    bytesInPerSecond: 151_756, bytesOutPerSecond: 23_142,
                    packetsInPerSecond: 100, packetsOutPerSecond: 40,
                    totalBytesIn: 1, totalBytesOut: 1, errorsIn: 0, errorsOut: 0,
                    primaryInterface: "en0", primaryAddress: "192.168.1.42",
                    primaryBytesIn: 1, primaryBytesOut: 1) : nil, network, interval: SampleRate.hz4),
                processes: frame(processes == .live ? (processPayload ?? processSample()) : nil, processes,
                                 interval: SampleRate.hz1),
                gpu: frame(gpuState == .live ? (gpu ?? gpuSample()) : nil, gpuState, interval: SampleRate.hz2),
                energy: frame(energyState == .live ? (energy ?? energySample()) : nil, energyState,
                             interval: SampleRate.hz1),
                thermal: frame(thermalState == .live ? (thermal ?? thermalSample()) : nil, thermalState,
                              interval: SampleRate.hz1),
                frequency: frame(frequencyState == .live ? (frequency ?? frequencySample()) : nil, frequencyState,
                                interval: SampleRate.hz2),
                cpuTotal: cpuTotal ?? [0.1, 0.2, 0.158], cpuSystem: [0.01, 0.02, 0.03],
                memoryHistory: memoryHistory, diskHistory: [], networkHistory: [],
                gpuHistory: [], energyHistory: [], temperatureHistory: temperatureHistory,
                temperatureNames: temperatureNames,
                powerSource: powerSource, thermalPressure: thermalPressure,
                generation: 4218, health: health, samplingDivisor: samplingDivisor,
                capturedAt: captured, cpuObservations: cpuObservations,
                gpuObservations: [.init(observedAt: captured, value: gpu?.utilization ?? 0.42, state: gpuState)],
                memoryObservations: memoryObservations,
                thermalPressureSampledAt: captured,
                topology: topology
            )
        }

        // MARK: - §5.1.4's tiers by name (§13.5 item 15)

        /// The second reference machine's shape: 18 cores, performance at kernel indices
        /// 0 to 11, super at 12 to 17, no efficiency tier.
        private var studioTopology: HardwareTopology {
            HardwareTopology.make(
                logicalCores: 18,
                levels: [.init(name: "Super", logicalCores: 6, coresPerCluster: 6),
                         .init(name: "Performance", logicalCores: 12, coresPerCluster: 6)],
                deviceTree: (0..<18).map { index in
                    HardwareTopology.DeviceTreeCPU(logicalCPU: index, clusterType: index < 12 ? "E" : "P",
                                                   clusterID: index / 6)
                }
            )
        }

        /// `performanceCores` is `hw.perflevel0.logicalcpu`, which is 6 on this chip. Read the
        /// old way that would caption cores 0 to 5 `P` and the other twelve `E`.
        private var studioSample: CPUSample {
            CPUSample(
                perCore: (0..<18).map { Double($0) / 20 }, total: 0.4, user: 0.3, system: 0.1,
                idle: 0.6, nice: 0, logicalCount: 18, performanceCores: 6, efficiencyCores: 12
            )
        }

        @Test
        func testCoreCaptionsComeFromTheTopologyNotFromAnIndexBelowACount() throws {
            let input = frames(cpuPayload: studioSample, topology: studioTopology)
            let model = SummaryModel.project(input)

            #expect(model.perCore.map(\.caption)
                == [String](repeating: "P", count: 12) + [String](repeating: "S", count: 6))
            #expect(!model.perCore.contains { $0.caption == "E" })
            #expect(model.coreLayout.order == Array(12...17) + Array(0...11))
            #expect(model.coreLayout.spokenLabel(core: 12) == "Core 13, super")
            // The readings stay in kernel index order: only the captions and the order change.
            let expected: [Double?] = studioSample.perCore.map { $0 }
            #expect(model.perCore.map(\.fraction) == expected)

            let performance = PerformanceModel.project(input)
            #expect(performance.coreLayout.blocks.map(\.caption) == ["S · 6 cores", "P · 12 cores"])
            #expect(performance.perCore.map(\.caption) == model.perCore.map(\.caption))
        }

        @Test
        func testSimpleModeCoreWordsComeFromTheTopology() throws {
            let input = frames(cpuPayload: studioSample, topology: studioTopology)
            let (simple, _) = SummaryModel.project(input).simplified(frames: input, previous: nil)

            #expect(simple.cpuOverview.footer.contains("6 super cores · 12 performance cores"))
            #expect(!simple.cpuOverview.footer.contains("efficient"))
            #expect(Set(simple.perCore.map(\.caption)) == Set(["S", "P"]))
            #expect(simple.coreLayout.blocks.map(\.caption) == ["Super · 6 cores", "Performance · 12 cores"])

            let performance = PerformanceModel.project(input, mode: .simple)
            #expect(performance.coreLayout.blocks.map(\.caption) == ["Super · 6 cores", "Performance · 12 cores"])
        }

        /// The classic pair, with and without a topology: word for word what 1.2 shipped.
        @Test
        func testClassicPairIsUnchangedWithOrWithoutATopology() throws {
            let classic = HardwareTopology.legacy(logicalCores: 4, performanceCores: 2)
            for input in [frames(), frames(topology: classic)] {
                let model = SummaryModel.project(input)
                #expect(model.perCore.map(\.caption) == ["P", "P", "E", "E"])
                #expect(model.coreLayout.blocks.map(\.caption) == ["P · 2 cores", "E · 2 cores"])
                #expect(model.coreLayout.spokenLabel(core: 2) == "Core 3, efficiency")

                let (simple, _) = model.simplified(frames: input, previous: nil)
                #expect(simple.perCore.map(\.caption) == ["F", "F", "E", "E"])
                #expect(simple.cpuOverview.footer.contains("2 fast cores · 2 efficient cores"))
                #expect(PerformanceModel.project(input, mode: .simple).coreLayout.blocks.map(\.caption)
                    == ["Fast · 2 cores", "Efficient · 2 cores"])
            }
        }

        /// A topology read on one machine must not caption a sample from another: a
        /// recording of a 4-core sample on an 18-core Mac is read from the sample itself.
        @Test
        func testATopologyThatDoesNotMatchTheSampleIsIgnored() throws {
            let model = SummaryModel.project(frames(topology: studioTopology))
            #expect(model.perCore.map(\.caption) == ["P", "P", "E", "E"])
            #expect(model.coreLayout.order == [0, 1, 2, 3])
        }

        // MARK: - §5.7.2 on a Mac with no battery

        @Test
        func testAMacWithNoBatteryIsPluggedInAndIsNotToldAboutBatteryLife() throws {
            let desktop = try #require(PowerSource.batteryless(providingType: "AC Power"))
            #expect(desktop.hasBattery == false)
            #expect(desktop.chargePercent == nil)
            #expect(desktop.timeToEmptyMinutes == nil)
            #expect(PowerSource.batteryless(providingType: "") == nil)

            let input = frames(energyState: .live, powerSource: desktop)
            let technical = SummaryModel.project(input)
            #expect(technical.tiles[2].footer == "Thermals nominal · AC Power")

            let (simple, _) = technical.simplified(frames: input, previous: nil)
            #expect(simple.tiles[2].footer == "Plugged in")
            #expect(!simple.tiles[2].explanation.contains("battery"))
            #expect(simple.tiles[2].explanation.contains("More power means more heat"))
        }

        /// A power source that could not be read gets the sentence that is true on every Mac.
        @Test
        func testAnUnknownPowerSourceIsNotToldAboutBatteryLife() throws {
            let input = frames(energyState: .live)
            let (simple, _) = SummaryModel.project(input).simplified(frames: input, previous: nil)
            #expect(!simple.tiles[2].explanation.contains("battery"))
            #expect(simple.tiles[2].explanation.contains("More power means more heat"))
        }

        @Test
        func testALaptopKeepsItsBatterySentence() throws {
            let laptop = PowerSourceInfo(type: "Battery Power", chargePercent: 80, timeToEmptyMinutes: 200,
                                         cycleCount: 12, wholeSystemWatts: 9)
            #expect(laptop.hasBattery)
            let input = frames(energyState: .live, powerSource: laptop)
            let (simple, _) = SummaryModel.project(input).simplified(frames: input, previous: nil)
            #expect(simple.tiles[2].footer == "Running on battery")
            #expect(simple.tiles[2].explanation == SimpleLabels.explanations[6])
            #expect(SimpleLabels.powerExplanation(hasBattery: true).contains("on battery"))
        }

        // MARK: - §5.6.4's one Neural Engine table

        @Test
        func testNeuralEngineCountsComeFromOneTable() throws {
            #expect(NeuralEngine.coreCount(chipName: "Apple M5 Max") == 16)
            #expect(NeuralEngine.coreCount(chipName: "Apple M4 Pro") == 16)
            #expect(NeuralEngine.coreCount(chipName: "Apple M2 Ultra") == 32)
            #expect(NeuralEngine.coreCount(chipName: "Apple M9 Hyper") == nil)
            #expect(NeuralEngine.coreCount(chipName: nil) == nil)

            #expect(SummaryModel.npuFooter("Apple M5 Max") == "Apple Neural Engine · 16 cores")
            // An unlisted chip still names the part; it only leaves the count out.
            #expect(SummaryModel.npuFooter("Apple M9 Hyper") == "Apple Neural Engine")
            #expect(SummaryModel.npuFooter(nil) == "")
        }

        // MARK: - §4.8's three states

        @Test func testMemoryVisualHistoryKeepsRealTimestampsAndExplicitMissingSamples() throws {
            let end = now
            let observations: [TimestampedObservation<MemorySample>] = [
                .init(observedAt: end.advanced(by: .seconds(-3)), value: memorySample(), state: .live),
                .init(observedAt: end.advanced(by: .seconds(-2)), value: memorySample(), state: .stalled),
                .init(observedAt: end, value: memorySample(swapUsed: nil), state: .live)
            ]
            let input = frames(memoryObservations: observations)
            let model = try #require(SummaryModel.project(input).memoryInsights)
            #expect(model.allocationHistory.map(\.observedAt) == observations.map(\.observedAt))
            #expect(model.allocationHistory.map(\.allocatedBytes) == [memorySample().resident, nil, memorySample().resident])
            #expect(model.physicalCapacity == memorySample().total)
            #expect(model.historyEndAt == input.capturedAt)
        }

        @Test func testSwapOverlayKeepsByteMagnitudesAlongsideMissingReadings() throws {
            let bytes: UInt64 = 512 * 1024 * 1024
            let model = SummaryModel.project(frames(memoryHistory: [memorySample(swapUsed: bytes), memorySample(swapUsed: nil)]))
            let values = try #require(model.memory.series.last?.values)
            #expect(values[0] == Double(bytes))
            #expect(values[1].isNaN)
        }

        @Test
        func testMemoryInsightsSurviveSimpleProjectionAndUseTheFullProcessSnapshot() throws {
            let f = frames()
            let technical = SummaryModel.project(f)
            let (simple, _) = technical.simplified(frames: f, previous: nil)
            let insights = try #require(technical.memoryInsights)
            #expect(simple.memoryInsights == insights)
            #expect(insights.allocatedText == "20 GB / 48 GB")
            #expect(insights.compressedText == "2 GB")
            #expect(insights.reclaimableText == "18.4 GB")
            #expect(insights.largestProcesses.map(\.pid) == [119, 118, 117])
            #expect(!technical.processRows.contains { $0.pid == 119 })
        }

        @Test
        func testUnavailableSwapHasExplicitTextAndAHistoricalGap() throws {
            let missing = memorySample(swapUsed: nil)
            let zero = memorySample(swapUsed: 0)
            let model = SummaryModel.project(frames(memoryHistory: [zero, missing, zero], memoryPayload: missing))
            #expect(model.memoryInsights?.swapText == "Unavailable")
            #expect(model.memory.footer.contains("Swap Unavailable"))
            let swap = try #require(model.memory.series.last)
            #expect(swap.values.count == 3)
            #expect(swap.values[0] == 0)
            #expect(swap.values[1].isNaN)
            #expect(swap.values[2] == 0)
            #expect(model.memory.headline == "Memory is comfortable")
        }

        /// An unavailable metric projected as `fraction: 0` draws an empty-but-live meter and a
        /// `0.0%` headline. A GPU tile reading `0.0%` on a busy machine is indistinguishable
        /// from an idle GPU — the exact lie §4.8's table exists to prevent.
        @Test
        func testUnavailableHeadlineIsEmDashNeverZero() throws {
            let model = SummaryModel.project(frames())
            let unbuilt = model.tiles.filter(\.state.isUnavailable)

            #expect(unbuilt.count == 4, Comment(rawValue: "Energy, GPU 0, NPU 0, Thermals"))
            for tile in unbuilt {
                #expect(tile.headline == "—", Comment(rawValue: "\(tile.title)"))
                #expect(tile.headline != "0.0%")
                #expect(tile.series.isEmpty, Comment(rawValue: "\(tile.title) must omit its plot entirely"))
            }
            for meter in model.meters.dropFirst() {
                #expect(meter.fraction == nil, Comment(rawValue: "\(meter.caption) must carry no fraction"))
                #expect(meter.label == "—")
            }
        }

        @Test
        func testWarmingHeadlineIsEllipsisNeverZero() throws {
            let model = SummaryModel.project(frames(cpu: .warming))
            #expect(model.cpuOverview.headline == "···")
            #expect(model.meters[0].label == "···")
            #expect(model.meters[0].fraction == nil)
            #expect(model.cpuOverview.series.isEmpty)
        }

        /// §4.8: stalled holds the last value; the view dims it. Blanking would destroy
        /// information, and the state must survive the projection so the view can tell.
        @Test
        func testStalledCarriesLastValueAndStalledState() throws {
            var f = frames()
            f = SummaryFrames(
                cpu: MetricStore.Frame(previous: nil, current: cpuSample(), sampledAt: now,
                                       interval: SampleRate.hz10, state: .stalled),
                memory: f.memory, disk: f.disk, network: f.network, processes: f.processes,
                gpu: f.gpu, energy: f.energy, thermal: f.thermal, frequency: f.frequency,
                cpuTotal: f.cpuTotal, cpuSystem: f.cpuSystem,
                memoryHistory: f.memoryHistory, diskHistory: f.diskHistory,
                networkHistory: f.networkHistory, gpuHistory: f.gpuHistory,
                energyHistory: f.energyHistory, temperatureHistory: f.temperatureHistory,
                temperatureNames: f.temperatureNames, powerSource: f.powerSource,
                thermalPressure: f.thermalPressure, generation: f.generation, health: f.health
            )
            let model = SummaryModel.project(f)
            #expect(model.cpuOverview.state == .stalled)
            #expect(model.cpuOverview.footer.contains("4 logical processors"), Comment(rawValue: "stalled keeps the last value on screen"))
        }

        // MARK: - §4.7's status bar

        /// This is §5.10 visible in the status bar on a healthy machine, and it is not a bug to
        /// be quieted. Fewer than five means a not-built provider is reporting live.
        @Test
        func testHealthyMachineReadsFiveProvidersUnavailableInOrange() throws {
            let status = SummaryModel.project(frames()).status
            #expect(status.phrase == "5 providers unavailable")
            #expect(status.phraseToken == "statusDegraded")
            #expect(status.leading == "5 providers unavailable · 839 processes · Generation 4218")
            #expect(status.tooltip.split(separator: "\n").count == 5)
            #expect(status.tooltip.contains("gpu: provider not built"))
        }

        @Test
        func testAllProvidersLiveReadsHealthy() throws {
            let health = ProviderID.allCases.map { ProviderHealth(id: $0, state: .live) }
            let status = SummaryModel.project(frames(extraHealth: health)).status
            #expect(status.phrase == "Readings are current")
            #expect(status.phraseToken == "textSecondary")
            #expect(status.tooltip == "")
        }

        @Test
        func testOneOrTwoUnavailableReadsYellowNotOrange() throws {
            var health = ProviderID.allCases.map { ProviderHealth(id: $0, state: .live) }
            health[5] = ProviderHealth(id: .gpu, state: .unavailable(reason: "no readable sensor"))
            let status = SummaryModel.project(frames(extraHealth: health)).status
            #expect(status.phrase == "1 providers unavailable")
            #expect(status.phraseToken == "warning")
        }

        /// A dead sample loop is the more urgent fact and the one no interpolating meter reveals.
        @Test
        func testStalledProviderOverridesTheUnavailableCount() throws {
            var health = ProviderID.allCases.map {
                ProviderHealth(id: $0, state: .unavailable(reason: MetricStore.notBuiltReason))
            }
            health[0] = ProviderHealth(id: .cpu, state: .stalled)
            let status = SummaryModel.project(frames(extraHealth: health)).status
            #expect(status.phrase == "Sampling stalled")
            #expect(status.phraseToken == "critical")
        }

        @Test
        func testPausedStatusReadsPausedAndHoldsGeneration() throws {
            let status = SummaryModel.project(frames(), paused: true).status
            #expect(status.leading == "Paused · Generation 4218")
            #expect(!(status.leading.contains("unavailable")), Comment(rawValue: "§6.8 suppresses the health phrase — nothing is sampling"))
        }

        // MARK: - §4.3.3's process card

        /// About 40 % of PIDs refuse inspection unprivileged (§5.5.1). Using `inspectableCount`
        /// reports ~500 where `ps -A` counts ~840 — self-consistent, plausible, and the defect
        /// phase-02 already paid for once.
        @Test
        func testProcessHeaderUsesTotalCountNotInspectableCount() throws {
            let model = SummaryModel.project(frames())
            #expect(model.processes.headline == "839 total")
            #expect(model.processes.headline != "504 total")
            #expect(839 > model.processRows.count)
        }

        @Test
        func testProcessCardTakesTwelveRows() throws {
            #expect(SummaryModel.project(frames()).processRows.count == 12)
        }

        /// §5.5.2: a process on its first appearance has no baseline. Showing 0.0 % would claim
        /// a measurement that was not taken.
        @Test
        func testProcessRowWithNilCpuRendersEmDash() throws {
            let rows = SummaryModel.project(frames()).processRows
            #expect(rows[0].cpu == "—")
            #expect(rows[1].cpu == "49.0%")
        }

        /// §5.5.6: the table's memory figure is the Processes pane's, footprint where the
        /// snapshot has one and resident size where it has none.
        @Test
        func testTheProcessTableShowsFootprintLikeTheProcessesPane() throws {
            let megabyte: UInt64 = 1024 * 1024
            let rows = [ProcessRow(pid: 1, name: "model", cpuPercent: 5, residentBytes: 2 * megabyte,
                                   threadCount: 1, footprintBytes: 40 * megabyte),
                        ProcessRow(pid: 2, name: "new", cpuPercent: 1, residentBytes: 9 * megabyte, threadCount: 1)]
            let sample = ProcessSample(rows: rows, totalCount: 2, inspectableCount: 2, enumerationMilliseconds: 1)
            let table = SummaryModel.project(frames(processPayload: sample)).processRows
            #expect(table.map(\.memory) == [Format.bytes(40 * megabyte), Format.unknown])

            let before = SummaryModel.project(frames()).processRows
            #expect(before[1].memory == Format.bytes(2 * megabyte))
        }

        @Test
        func testProcessGpuColumnIsEmDashUntilPhase031() throws {
            #expect(SummaryModel.project(frames()).processRows.allSatisfy { $0.gpu == "—" })
        }

        // MARK: - §4.5's memory card

        @Test
        func testMemoryHeadlineUsesOSPressureAndKeepsAllocationInDetails() throws {
            let card = SummaryModel.project(frames()).memory
            #expect(card.headline == "Memory is comfortable")
            #expect(card.details.contains("20 GB resident of 48 GB"))
            #expect(!(card.headline.contains("used")), Comment(rawValue: "§5.2.3"))
        }

        /// §4.5's own example row shows `18.40 GB`, two decimals, which §4.9's bytes rule
        /// forbids. §4.9 wins; the spec row is amended in sub-step 4.3.
        @Test
        func testMemoryFooterUsesOneDecimalPerSection49() throws {
            let card = SummaryModel.project(frames()).memory
            #expect(card.footer == "Allocated 20 GB of 48 GB · Compressed 2 GB · Swap 0 B")
            #expect(!(card.footer.contains("18.40")))
        }

        /// Raw layers overlap, so the visible ceiling is max(layer) rather than sum(layers): the
        /// machine looks far emptier than it is, and it looks like a tidy chart.
        @Test
        func testMemoryLayersAreCumulativeNotRaw() throws {
            let history = Array(repeating: memorySample(), count: 5)
            let card = SummaryModel.project(frames(memoryHistory: history)).memory
            #expect(card.series.count == 5, Comment(rawValue: "four stacked layers plus the unstacked swap line"))

            for index in 1..<4 {
                for slot in 0..<5 {
                    #expect(card.series[index].values[slot] >= card.series[index - 1].values[slot], Comment(rawValue: "layer \(index) must sit above layer \(index - 1) at slot \(slot)"))
                }
            }
        }

        /// §4.5: swap is an event worth noticing, not a fraction to blend in.
        @Test
        func testSwapIsAnUnstackedLineNotAFifthBand() throws {
            let history = Array(repeating: memorySample(), count: 3)
            let swap = SummaryModel.project(frames(memoryHistory: history)).memory.series[4]
            #expect(swap.fill == nil, Comment(rawValue: "no fill — a filled swap band double-counts memory in use"))
            #expect(swap.lineWidth == 1.0)
            #expect(swap.colorToken == "textSecondary")
        }

        @Test
        func testMemoryMeterFractionMatchesResidentOverTotal() throws {
            let meter = SummaryModel.project(frames()).memoryMeter
            #expect(abs((meter.fraction!) - (20.0 / 48.0)) <= (1e-9))
        }

        // MARK: - §4.3.1's Clock, Temp, and GPU meters

        /// §5.9.3: the label is `Auto` whenever a reading exists -- there is no user-selectable
        /// governor on this platform -- and `—` when not.
        @Test
        func testClockMeterReadsAutoWhenLiveAndEmDashWhenNot() throws {
            let live = SummaryModel.project(
                frames(frequencyState: .live, frequency: frequencySample(fraction: 0.4))
            )
            #expect(live.meters[1].label == "Auto")
            #expect(abs((live.meters[1].fraction!) - (0.4)) <= (1e-9))

            let dead = SummaryModel.project(frames())
            #expect(dead.meters[1].label == "—")
            #expect(dead.meters[1].fraction == nil)
        }

        /// §5.8.3's 0-110 scale: one lit segment is 2.75 °C.
        @Test
        func testTempMeterUsesTheZeroToOneHundredTenScale() throws {
            let model = SummaryModel.project(frames(thermalState: .live, thermal: thermalSample(maxCelsius: 55)))
            #expect(abs((model.meters[2].fraction!) - (0.5)) <= (1e-9))
        }

        /// §4.11: a raw sensor quantity cannot independently override macOS thermal pressure.
        @Test
        func testTempMeterKeepsTheThermalAccentAboveOneHundred() throws {
            let hot = SummaryModel.project(frames(thermalState: .live, thermal: thermalSample(maxCelsius: 105)))
            #expect(hot.meters[2].colorToken == "accentThermal")

            let normal = SummaryModel.project(frames(thermalState: .live, thermal: thermalSample(maxCelsius: 45)))
            #expect(normal.meters[2].colorToken == "accentThermal")
        }

        @Test
        func testNominalOSPressureAndOneHundredOneDegreesDoesNotCreateAHealthWarning() throws {
            let f = frames(gpuState: .live, energyState: .live,
                           thermalState: .live, thermal: thermalSample(maxCelsius: 101),
                           frequencyState: .live, thermalPressure: .nominal)
            let technical = SummaryModel.project(f)
            let (simple, verdicts) = technical.simplified(frames: f, previous: nil)
            #expect(simple.meters[2].colorToken == "accentThermal")
            #expect(verdicts.temperature?.level == .normal)
            #expect(simple.status.phraseToken == "textSecondary")
            #expect(simple.status.phrase == "No signs of memory or cooling pressure in current readings.")
        }

        @Test
        func testGpuMeterReadsUtilizationWhenLive() throws {
            let model = SummaryModel.project(frames(gpuState: .live, gpu: gpuSample(utilization: 0.73)))
            #expect(abs((model.meters[3].fraction!) - (0.73)) <= (1e-9))
            #expect(model.meters[3].label == "73.0%")
        }

        // MARK: - §4.4's overlay chart

        /// §4.4: an unavailable series takes its line AND its axis with it. A right-hand 0-110
        /// scale beside a chart with nothing plotted on it invites the reader to map the green
        /// line onto °C.
        @Test
        func testCpuOverviewCarriesTwoSeriesAndNoRightAxis() throws {
            let card = SummaryModel.project(frames()).cpuOverview
            #expect(card.series.count == 2)
            #expect(card.series[0].colorToken == "accentCPU")
            #expect(card.series[1].colorToken == "accentKernel")
            #expect(!(card.series.contains { $0.axis == .celsius }))
            #expect(card.axis == .percent)
            #expect(card.rightAxis == nil)
        }

        /// The failure this sub-step guards against: emitting the temperature series with a
        /// borrowed `capacity: 600` would compress 60 samples into the rightmost tenth of the
        /// plot. Both series must plot against the same 60-second width.
        @Test
        func testTemperatureSeriesAndCpuSeriesSpanTheSameSixtySeconds() throws {
            let history = (0..<60).map { Double($0) }
            let card = SummaryModel.project(
                frames(thermalState: .live, thermal: thermalSample(maxCelsius: 59), temperatureHistory: [history])
            ).cpuOverview

            #expect(card.series.count == 3)
            let temperature = card.series[2]
            #expect(temperature.axis == .celsius)
            #expect(temperature.capacity == 60)
            #expect(temperature.values == history)
            #expect(card.rightAxis == .celsius)
        }

        /// §4.4: no thermal frame, no line, no axis -- omitted together, not independently.
        @Test
        func testTemperatureSeriesIsAbsentWhenThermalIsUnavailable() throws {
            let card = SummaryModel.project(frames()).cpuOverview
            #expect(card.series.count == 2)
            #expect(!(card.series.contains { $0.axis == .celsius }))
        }

        @Test
        func testRightAxisIsNilWhenTheTemperatureSeriesIsAbsent() throws {
            #expect(SummaryModel.project(frames()).cpuOverview.rightAxis == nil)
        }

        /// The kernel series wired to `cpuTotal` draws two identical traces stacked on each
        /// other, which reads as a rendering artefact rather than as the wrong series.
        @Test
        func testKernelSeriesIsSystemTimeNotTotal() throws {
            let card = SummaryModel.project(frames()).cpuOverview
            #expect(card.series[0].values == [10, 20, 15.800000000000001].map { $0 })
            #expect(abs((card.series[1].values.last!) - (3.0)) <= (1e-9))
            #expect(card.series[0].values != card.series[1].values)
        }

        @Test
        func testSeriesValuesArePointsNotFractions() throws {
            let card = SummaryModel.project(frames()).cpuOverview
            #expect(abs((card.series[0].values.last!) - (15.8)) <= (1e-9), Comment(rawValue: "§4.4's left axis is 0-100, so values are points"))
        }

        // MARK: - §4.6's tiles

        @Test
        func testDiskFooterNamesDeviceCountNotAVolume() throws {
            let disks = SummaryModel.project(frames()).tiles[0]
            #expect(disks.footer == "2 devices · 4.0% busy")
            #expect(!(disks.footer.contains("Macintosh HD")), Comment(rawValue: "§5.3 sources no volume name"))
        }

        /// §4.6.1's `R 12.4 · W 3.1 MB/s` — the only place two numbers share a line.
        @Test
        func testDiskHeadlineStripsTheRepeatedUnitSuffix() throws {
            let disks = SummaryModel.project(frames()).tiles[0]
            #expect(disks.headline == "R 12.4 · W 3.1 MB/s")
        }

        @Test
        func testMismatchedUnitsKeepBothSuffixes() throws {
            #expect(SummaryModel.pairedRate("R", 13_002_342, "W", 948) == "R 12.4 MB/s · W 948 B/s")
        }

        @Test
        func testNetworkFooterNamesTheInterfaceAndAddress() throws {
            let network = SummaryModel.project(frames()).tiles[1]
            #expect(network.headline == "R 148.2 · S 22.6 KB/s")
            #expect(network.footer == "en0 · 192.168.1.42")
        }

        @Test
        func testTilesAreInSection46Order() throws {
            let titles = SummaryModel.project(frames()).tiles.map(\.title)
            #expect(titles == ["DISKS", "NETWORK", "ENERGY", "GPU 0", "NEURAL ENGINE", "THERMALS",
                               "GPU MEMORY", "COOLING"])
        }

        /// §5.7.2's promise: the power source "is reliable even when the wattage is not". The
        /// footer is built from the sidecars, never from the energy provider's own payload, so it
        /// must survive while the headline above it reads `—`.
        @Test
        func testEnergyFooterSurvivesAnUnavailableWattage() throws {
            let source = PowerSourceInfo(type: "AC Power", chargePercent: nil, timeToEmptyMinutes: nil,
                                         cycleCount: nil, wholeSystemWatts: nil)
            let energyTile = SummaryModel.project(
                frames(powerSource: source, thermalPressure: .nominal)
            ).tiles[2]

            #expect(energyTile.headline == "—")
            #expect(energyTile.footer == "Thermals nominal · AC Power")
        }

        /// §5.8.4's promise: a real pressure state survives even when every raw sensor is
        /// unreadable -- this is why the sidecar is not part of `ThermalSample`'s payload.
        @Test
        func testThermalsFooterSurvivesUnreadableSensors() throws {
            let thermalsTile = SummaryModel.project(frames(thermalPressure: .fair)).tiles[5]
            #expect(thermalsTile.headline == "—")
            #expect(thermalsTile.footer == "Fair thermal pressure")
        }

        /// §5.6.4: neither ANE path produced a number -- `—`, not `0.0%`, which would claim a
        /// reading of a genuinely idle Neural Engine that was never actually measured.
        @Test
        func testNpuHeadlineIsEmDashWhenAneUtilizationIsNil() throws {
            let npuTile = SummaryModel.project(
                frames(energyState: .live, energy: energySample(aneWatts: nil))
            ).tiles[4]
            #expect(npuTile.headline == "—")
        }

        // MARK: - §4.3.2's per-core strip

        @Test
        func testPerCoreCarriesClusterCaptionsFromTheSampleCounts() throws {
            let perCore = SummaryModel.project(frames()).perCore
            #expect(perCore.map(\.caption) == ["P", "P", "E", "E"])
            #expect(abs((perCore[1].fraction!) - (0.9)) <= (1e-9))
        }

        /// §4.9 exists so no two panes format one quantity differently, which only holds if one
        /// file decides. A `String(format:)` here is a second formatter.
        @Test
        func testProjectionUsesFormatAndNotAdHocStringFormatting() throws {
            let path = #filePath.replacingOccurrences(
                of: "Tests/GlowTopCoreTests/SummaryModelTests.swift",
                with: "Sources/GlowTopCore/SummaryModel.swift"
            )
            let source = try String(contentsOfFile: path, encoding: .utf8)
            #expect(!(source.contains("String(format:")))
            #expect(!(source.contains("NumberFormatter")))
        }

        // MARK: - §14.10's Performance projection

        /// The Summary half of this assertion is what makes it about the omission rather than
        /// about an absent fixture: an absence-only check passes when nothing was there to omit.
        @Test
        func testPerformanceOmitsTheThermalSeriesEvenWhenThermalIsLive() throws {
            let f = frames(thermalState: .live, thermal: thermalSample(),
                           temperatureHistory: [[40, 41, 42]], temperatureNames: ["tdie"])
            #expect(SummaryModel.project(f).cpuOverview.series.count == 3)
            let performance = PerformanceModel.project(f)
            #expect(performance.cpuSeries.count == 2)
            #expect(!(performance.cpuSeries.contains { $0.colorToken == "accentThermal" }))
        }

        @Test
        func testPerformanceCPUSeriesAreUtilizationThenKernel() throws {
            let series = PerformanceModel.project(frames()).cpuSeries
            #expect(series.count == 2)
            #expect(series[0].colorToken == "accentCPU")
            #expect(series[0].lineWidth == 1.5)
            #expect(series[0].fill == .gradient(topOpacity: 0.22))
            #expect(series[0].capacity == 600)
            #expect(series[1].colorToken == "accentKernel")
            #expect(series[1].lineWidth == 1.0)
            #expect(series[1].fill == nil)
        }

        @Test
        func testPerformanceCPUSeriesAreEmptyWhenNotLive() throws {
            let performance = PerformanceModel.project(frames(cpu: .warming))
            #expect(performance.cpuSeries.isEmpty)
            #expect(performance.cpuHeadline == "···")
            #expect(performance.cpuFooter == "")
        }

        @Test
        func testPerformancePerCoreMatchesTheSampleAndItsClusterCounts() throws {
            let performance = PerformanceModel.project(frames())
            #expect(performance.perCore.count == 4)
            #expect(performance.performanceCores == 2)
            #expect(performance.perCore.map(\.caption) == ["P", "P", "E", "E"])
            #expect(performance.perCore.count - performance.performanceCores == 2)
        }

        @Test
        func testPerformanceHeadlineIsSummarysCPUHeadline() throws {
            for f in [frames(), frames(cpu: .warming)] {
                #expect(PerformanceModel.project(f).cpuHeadline == SummaryModel.project(f).cpuOverview.headline)
            }
        }

        @Test
        func testPerformanceMemoryCardIsSummarysVerbatim() throws {
            let f = frames(memoryHistory: [memorySample(), memorySample(), memorySample()])
            let summary = SummaryModel.project(f)
            let performance = PerformanceModel.project(f)
            #expect(summary.memory.series.count == 5)
            #expect(performance.memory == summary.memory)
            #expect(performance.memoryMeter == summary.memoryMeter)
        }

        /// §4.9's no-space rule, checked as a literal.
        @Test
        func testPerformanceFooterUsesFormatsPercentageRule() throws {
            #expect(PerformanceModel.project(frames()).cpuFooter == "Total 15.8% · System 3.0%")
        }

        // MARK: - §4.10 Simple mode (1.2)

        @Test
        func testDisplayModeParseDefaultsToSimple() throws {
            #expect(DisplayMode.parse(nil) == .simple)
            #expect(DisplayMode.parse("nonsense") == .simple)
            #expect(DisplayMode.parse("technical") == .technical)
        }

        @Test
        func testProcessorVerdictBoundariesAndDeadband() throws {
            #expect(VerdictRules.processor(average: 0.59, previous: nil).text == "Normal")
            #expect(VerdictRules.processor(average: 0.60, previous: nil).text == "Busy")
            #expect(VerdictRules.processor(average: 0.85, previous: nil).text == "Very busy")
            // Held: 0.57 stays Busy once Busy, and only drops below 0.55.
            #expect(VerdictRules.processor(average: 0.57, previous: .elevated).text == "Busy")
            #expect(VerdictRules.processor(average: 0.54, previous: .elevated).text == "Normal")
            // Not held: 0.57 coming from Normal is still Normal.
            #expect(VerdictRules.processor(average: 0.57, previous: .normal).text == "Normal")
            #expect(VerdictRules.processor(average: 0.82, previous: .high).text == "Very busy")
        }

        @Test
        func testMemoryVerdictUsesOnlyRecognizedKernelValues() throws {
            #expect(MemoryInterpretation(sample: memorySample(pressureLevel: 1), frameState: .live).state == .comfortable)
            #expect(MemoryInterpretation(sample: memorySample(pressureLevel: 2), frameState: .live).state == .warning)
            #expect(MemoryInterpretation(sample: memorySample(pressureLevel: 4), frameState: .live).state == .critical)
            for raw in [nil, 0, 3, 8] as [Int?] {
                #expect(MemoryInterpretation(sample: memorySample(pressureLevel: raw), frameState: .live).state == .unknown)
            }
        }

        @Test
        func testThermalAndNetworkVerdicts() throws {
            #expect(VerdictRules.thermal(.nominal).text == "Normal")
            #expect(VerdictRules.thermal(.fair).text == "Warm")
            #expect(VerdictRules.thermal(.serious).text == "Hot")
            #expect(VerdictRules.thermal(.critical).level == .critical)
            #expect(VerdictRules.network(bytesPerSecond: 100).text == "Idle")
            #expect(VerdictRules.network(bytesPerSecond: 500_000).level == .normal)
        }

        @Test
        func testTechnicalProjectionSharesMemoryVerdict() throws {
            let model = SummaryModel.project(frames())
            #expect(model.cpuOverview.verdict == nil)
            #expect(model.memory.verdict?.text == "Comfortable")
            #expect(model.tiles.allSatisfy { $0.verdict == nil })
            #expect(model.cpuOverview.title == "CPU OVERVIEW")
        }

        @Test
        func testSimpleModeRelabelsWithoutChangingAnyReading() throws {
            let live = frames(gpuState: .live, energyState: .live, thermalState: .live, frequencyState: .live,
                              frequency: frequencySample())
            let technical = SummaryModel.project(live)
            let (simple, verdicts) = technical.simplified(frames: live, previous: nil)

            #expect(simple.cpuOverview.title == "PROCESSOR")
            #expect(simple.processes.title == "BUSIEST APPS")
            #expect(simple.memory.headline == "Memory is comfortable")
            #expect(simple.tiles.map(\.title) == ["DISKS", "NETWORK", "POWER DRAW", "GRAPHICS", "NEURAL ENGINE", "TEMPERATURE",
                                                  "GRAPHICS MEMORY", "FANS"])
            #expect(simple.meters.map(\.caption) == ["CPU", "SPEED", "TEMP", "GRAPHICS"])
            #expect(simple.tiles[0].headline == technical.tiles[0].headline)
            #expect(simple.tiles[1].headline == "↓ 148.2 · ↑ 22.6 KB/s")
            #expect(simple.tiles[1].footer == technical.tiles[1].footer)
            #expect(simple.tiles[2].verdict == nil)
            #expect(simple.status.leading == "No signs of memory or cooling pressure in current readings.")
            #expect(verdicts.processor?.text == "Normal")
            #expect(simple.memory.verdict?.text == "Comfortable")

            // The readings themselves: identical values, series, states and fractions.
            #expect(simple.cpuOverview.headline == technical.cpuOverview.headline)
            #expect(simple.cpuOverview.series == technical.cpuOverview.series)
            #expect(simple.memory.series == technical.memory.series)
            #expect(simple.meters.map(\.fraction) == technical.meters.map(\.fraction))
            #expect(simple.meters.map(\.label) == technical.meters.map(\.label))
            #expect(simple.tiles.map(\.state) == technical.tiles.map(\.state))
            #expect(simple.tiles.map(\.series) == technical.tiles.map(\.series))
            #expect(simple.tiles[2].headline == technical.tiles[2].headline)
            #expect(simple.processRows == technical.processRows)

            // No engineering vocabulary anywhere a Simple-mode reader looks.
            let text = ([simple.cpuOverview, simple.processes, simple.memory] + simple.tiles)
                .flatMap { [$0.title, $0.headline, $0.footer, $0.verdict?.text ?? ""] }
                + [simple.status.leading] + simple.meters.map(\.caption)
            for word in ["NPU", "GPU", "PID", "provider", "Generation"] {
                #expect(!(text.contains { $0.localizedCaseInsensitiveContains(word) }), Comment(rawValue: "Simple mode still says \(word)"))
            }
        }

        @Test
        func testSimpleModeGivesNoVerdictOnACardThatIsNotLive() throws {
            let some = frames()   // GPU, energy, thermal and frequency unavailable
            let (simple, _) = SummaryModel.project(some).simplified(frames: some, previous: nil)
            #expect(simple.tiles[3].verdict == nil)
            #expect(simple.tiles[5].verdict?.text == "Normal", Comment(rawValue: "Public OS cooling remains readable without sensors"))
            #expect(simple.tiles[3].headline == Format.unknown)
            #expect(simple.status.leading == "Some readings are unavailable or not current.")

            let warming = frames(cpu: .warming)
            let (warm, _) = SummaryModel.project(warming).simplified(frames: warming, previous: nil)
            #expect(warm.cpuOverview.verdict == nil)
        }

        @Test
        func testSimpleSentenceNamesHeatAndKeepsStalledAndPausedAhead() throws {
            let hot = frames(gpuState: .live, energyState: .live, thermalState: .live, frequencyState: .live,
                             frequency: frequencySample(), thermalPressure: .serious)
            let (simple, _) = SummaryModel.project(hot).simplified(frames: hot, previous: nil)
            #expect(simple.tiles[5].verdict?.text == "Hot")
            #expect(simple.status.leading == "Your Mac is running hot.")
            #expect(simple.status.phraseToken == "warning")

            let (paused, _) = SummaryModel.project(hot, paused: true).simplified(frames: hot, previous: nil)
            #expect(paused.status.leading == "Readings are paused.")
        }

        // MARK: - §4.10 fixes from the 1.2 adversarial review

        @Test
        func testAIChipGetsNoVerdictWhenItsReadingIsMissing() throws {
            // A live energy frame whose ANE reading is nil: the tile prints `—`, so a confident
            // `Normal` beside it would be §4.8's lie in a friendlier font.
            let noANE = frames(gpuState: .live, energyState: .live,
                               energy: energySample(aneWatts: nil),
                               thermalState: .live, frequencyState: .live, frequency: frequencySample())
            let (simple, verdicts) = SummaryModel.project(noANE).simplified(frames: noANE, previous: nil)
            #expect(simple.tiles[4].headline == Format.unknown)
            #expect(simple.tiles[4].verdict == nil)
            #expect(verdicts.aiChip == nil)
        }

        @Test
        func testVerdictWindowsScaleWithTheOcclusionDivisor() throws {
            // §6.2 divides every provider's rate by 10 behind an occluded window. A fixed sample
            // count would then average 100 s of history and call it 10 -- a finished build still
            // reading `Very busy` a minute later.
            let idleNow = Array(repeating: 0.95, count: 90) + Array(repeating: 0.02, count: 10)
            let busy = frames(gpuState: .live, energyState: .live, thermalState: .live,
                              frequencyState: .live, frequency: frequencySample(), cpuTotal: idleNow)
            let (full, _) = SummaryModel.project(busy).simplified(frames: busy, previous: nil)
            #expect(full.cpuOverview.verdict?.text == "Very busy", Comment(rawValue: "100 samples at 10 Hz is 10 s of a busy machine"))

            let occluded = frames(gpuState: .live, energyState: .live, thermalState: .live,
                                  frequencyState: .live, frequency: frequencySample(),
                                  cpuTotal: idleNow, samplingDivisor: 10)
            let (slow, _) = SummaryModel.project(occluded).simplified(frames: occluded, previous: nil)
            #expect(slow.cpuOverview.verdict?.text == "Normal", Comment(rawValue: "at 1 Hz the last 10 s is the last 10 samples, which are idle"))
        }

        @Test
        func testThermalAndPowerFootersSurviveAPrivateAPIBlackout() throws {
            // §4.6.3 and §4.6.6 make these footers unconditional so a real thermal state survives
            // §13.7.3's blackout; Simple mode must not quietly gate them on the tile being live.
            let blackout = frames(thermalPressure: .serious)   // energy and thermal unavailable
            let (simple, _) = SummaryModel.project(blackout).simplified(frames: blackout, previous: nil)
            #expect(simple.tiles[5].state.isUnavailable)
            #expect(simple.tiles[5].footer == "macOS reports high heat")
            #expect(!(simple.tiles[2].footer.isEmpty))
            #expect(simple.tiles[5].verdict?.text == "Hot", Comment(rawValue: "OS cooling state is independent of private sensors"))
        }

        @Test
        func testOverallStatusDoesNotBlameAProcessFromMismatchedWindows() throws {
            // The denominator is the same 10 s mean the verdict came from, so the program's name
            // cannot appear and vanish between ticks while the word above it holds steady.
            var rows = [ProcessRow(pid: 900, name: "compiler", cpuPercent: 900, residentBytes: 1024, threadCount: 8)]
            rows.append(ProcessRow(pid: 901, name: "other", cpuPercent: 4, residentBytes: 1024, threadCount: 1))
            let hot = SummaryFrames(
                cpu: frame(cpuSample(total: 0.92, system: 0.2), .live),
                memory: frame(memorySample(), .live), disk: frame(nil, .unavailable(reason: "x")),
                network: frame(nil, .unavailable(reason: "x")),
                processes: frame(ProcessSample(rows: rows, totalCount: 500, inspectableCount: 300,
                                               enumerationMilliseconds: 4), .live, interval: SampleRate.hz1),
                gpu: frame(nil, .unavailable(reason: "x")), energy: frame(nil, .unavailable(reason: "x")),
                thermal: frame(nil, .unavailable(reason: "x")), frequency: frame(nil, .unavailable(reason: "x")),
                cpuTotal: Array(repeating: 0.92, count: 100), cpuSystem: Array(repeating: 0.2, count: 100),
                memoryHistory: [], diskHistory: [], networkHistory: [], gpuHistory: [], energyHistory: [],
                temperatureHistory: [], temperatureNames: [], powerSource: nil, thermalPressure: .nominal,
                generation: 1,
                health: [ProviderHealth(id: .cpu, state: .live), ProviderHealth(id: .memory, state: .live),
                         ProviderHealth(id: .process, state: .live)]
            )
            let (simple, _) = SummaryModel.project(hot).simplified(frames: hot, previous: nil)
            #expect(!(simple.status.leading.contains("compiler")))
            #expect(simple.status.leading == "Some readings are unavailable or not current.")
        }
        @Test
        func testOverallStatusKeepsKnownPressureAlongsideMissingReadings() throws {
            let limited = frames(memoryPayload: memorySample(pressureLevel: 4))
            let model = SummaryModel.project(limited).simplified(frames: limited, previous: nil).0
            #expect(model.status.phrase == "Memory pressure is high.")
            #expect(model.status.phraseToken == model.memory.verdict?.colorToken)
            #expect(model.status.nextStep.contains("Closing an unused app"))
            #expect(model.status.nextStep.contains("Some readings are unavailable"))
        }

        @Test
        func testMissingPressurePreventsOverallHealthyConclusionEvenWithLiveProvider() throws {
            let live = frames(gpuState: .live, energyState: .live, thermalState: .live,
                              frequencyState: .live, frequency: frequencySample(),
                              memoryPayload: memorySample(pressureLevel: nil))
            let model = SummaryModel.project(live).simplified(frames: live, previous: nil).0
            #expect(model.memory.headline == "Memory pressure is unknown")
            #expect(model.status.phrase == "Some readings are unavailable or not current.")
        }

        @Test
        func testBusyHardwareAloneUsesInformationalColorAndNoAction() throws {
            let live = frames(gpuState: .live, energyState: .live, thermalState: .live,
                              frequencyState: .live, frequency: frequencySample(),
                              cpuTotal: Array(repeating: 0.95, count: 100))
            let model = SummaryModel.project(live).simplified(frames: live, previous: nil).0
            #expect(model.cpuOverview.verdict?.text == "Very busy")
            #expect(model.cpuOverview.verdict?.colorToken == "textSecondary")
            #expect(model.status.phrase == "Your Mac is busy, with no reported memory or cooling pressure.")
            #expect(model.status.phraseToken == "textSecondary")
            #expect(model.status.nextStep == "")
        }

        @Test
        func testNeuralEngineLowPowerIsNeitherPercentNorWarning() throws {
            let live = frames(energyState: .live, energy: energySample(aneWatts: 0.003))
            let technical = SummaryModel.project(live)
            let simple = technical.simplified(frames: live, previous: nil).0
            for tile in [technical.tiles[4], simple.tiles[4]] {
                #expect(tile.headline == "3.0 mW")
                #expect(!(tile.headline.contains("%")))
                #expect(tile.verdict == nil)
                #expect(tile.details.contains("not utilization"))
                #expect(tile.details.contains("cannot identify the responsible app"))
            }
            let zero = SummaryModel.project(frames(energyState: .live, energy: energySample(aneWatts: 0)))
            #expect(zero.tiles[4].headline == "0 W")
            let absent = SummaryModel.project(frames(energyState: .live, energy: energySample(aneWatts: nil)))
            #expect(absent.tiles[4].headline == "—")
            #expect(absent.tiles[4].state.isUnavailable)
        }

        // MARK: - A reading macOS does not supply (M04, the Studio's screenshots)

        /// Every provider live except the Neural Engine, whose counter macOS 27 does not advance.
        private func framesWithoutNeuralEngine(reason: String = EnergyProvider.frozenNeuralReason) -> SummaryFrames {
            var health = ProviderID.allCases.map { ProviderHealth(id: $0, state: .live) }
            health = health.map { $0.id == .npu ? ProviderHealth(id: .npu, state: .unavailable(reason: reason)) : $0 }
            return frames(gpuState: .live, energyState: .live, thermalState: .live,
                          frequencyState: .live, frequency: frequencySample(),
                          thermalPressure: .nominal, extraHealth: health)
        }

        @Test
        func testSimpleStatusClearsWhenOnlyAReadingMacOSDoesNotSupplyIsMissing() throws {
            let f = framesWithoutNeuralEngine()
            let simple = SummaryModel.project(f).simplified(frames: f, previous: nil).0
            #expect(simple.status.phrase == "No signs of memory or cooling pressure in current readings.")
            #expect(!(simple.status.leading.contains("unavailable")))
            #expect(simple.status.tooltip.contains("Not supplied by this version of macOS: Neural Engine."))
        }

        @Test
        func testTechnicalStatusDoesNotCountAReadingMacOSDoesNotSupply() throws {
            let status = SummaryModel.project(framesWithoutNeuralEngine()).status
            #expect(status.phrase == "Readings are current")
            #expect(status.phraseToken == "textSecondary")
            #expect(status.tooltip.contains("npu: \(EnergyProvider.frozenNeuralReason)"),
                    Comment(rawValue: "still listed, only not counted"))
        }

        @Test
        func testAFailedNeuralEngineReadIsStillCounted() throws {
            let f = framesWithoutNeuralEngine(reason: "invalid ANE power reading")
            let technical = SummaryModel.project(f)
            #expect(technical.status.phrase == "1 providers unavailable")
            let simple = technical.simplified(frames: f, previous: nil).0
            #expect(simple.status.phrase == "Some readings are unavailable or not current.")
        }

        @Test
        func testNeuralEngineTileGivesItsReasonOnceNotTwice() throws {
            let frozen = EnergySample(watts: 2.1, cpuWatts: 2.1, gpuWatts: 0, aneWatts: nil,
                                      contributingChannels: ["GPU Energy"],
                                      aneUnavailableReason: EnergyProvider.frozenNeuralReason)
            let f = frames(energyState: .live, energy: frozen)
            let technical = SummaryModel.project(f)
            let simple = technical.simplified(frames: f, previous: nil).0
            for tile in [technical.tiles[4], simple.tiles[4]] {
                #expect(tile.state == .unavailable(reason: EnergyProvider.frozenNeuralReason),
                        Comment(rawValue: "the card's state line carries the reason"))
                #expect(tile.footer == "")
                #expect(tile.headline == Format.unknown)
            }
            let live = SummaryModel.project(frames(energyState: .live, energy: energySample(aneWatts: 0.003)))
            #expect(live.tiles[4].footer == "Power from energy readings")
        }

        // MARK: - §4.6.7, §4.6.8 and §5.12 (M04 phase 20)

        private let gigabyte: UInt64 = 1_073_741_824

        private func gpuMemory(inUse: UInt64, limit: UInt64?, override: Int? = nil) -> GPUMemorySample {
            GPUMemorySample(inUseBytes: inUse, allocatedBytes: inUse + gigabyte, limitBytes: limit,
                            limitOverrideMegabytes: override,
                            fractionOfLimit: limit.map { Double(inUse) / Double($0) })
        }

        private func twoFans(_ first: Double = 1320, _ second: Double = 1300) -> FanSample {
            FanSample(fans: [
                FanSample.Fan(index: 0, rpm: first, minimumRPM: 1000, maximumRPM: 3000,
                              fractionOfRange: (first - 1000) / 2000),
                FanSample.Fan(index: 1, rpm: second, minimumRPM: 1000, maximumRPM: 3000,
                              fractionOfRange: (second - 1000) / 2000),
            ], rejected: [])
        }

        private func detail(
            fans: FanSample? = nil, fanState: MetricState = .live,
            gpuMemory: GPUMemorySample? = nil, gpuMemoryState: MetricState = .live,
            fanHistory: [Double] = [], gpuMemoryHistory: [Double] = [],
            devices: [StorageDeviceRate] = [], interfaces: [NetworkInterfaceRate] = []
        ) -> HardwareDetailFrames {
            HardwareDetailFrames(
                fans: frame(fans, fanState, interval: SampleRate.hz1),
                gpuMemory: frame(gpuMemory, gpuMemoryState, interval: SampleRate.hz1),
                fanHistory: fanHistory, gpuMemoryHistory: gpuMemoryHistory,
                storageDevices: devices, networkInterfaces: interfaces
            )
        }

        @Test
        func testTheSixOriginalTilesKeepTheirPlacesAndTwoAreAppended() throws {
            let model = SummaryModel.project(frames())
            #expect(model.tiles.map(\.title) == ["DISKS", "NETWORK", "ENERGY", "GPU 0", "NEURAL ENGINE",
                                                 "THERMALS", "GPU MEMORY", "COOLING"])
            let simple = model.simplified(frames: frames(), previous: nil).0
            #expect(simple.tiles.map(\.title) == SimpleLabels.tiles)
            #expect(SimpleLabels.tiles.count == 8)
            #expect(SimpleLabels.explanations.count == 12, "four cards and eight tiles, one sentence each")
        }

        @Test
        func testFramesWithNoDetailReadingShowTwoWaitingTilesAndNoWrongNumber() throws {
            let model = SummaryModel.project(frames())
            for tile in model.tiles[6...7] {
                #expect(tile.state == .warming)
                #expect(tile.headline == "···")
                #expect(tile.footer.isEmpty)
                #expect(tile.series.isEmpty)
            }
            #expect(model.tiles[0].details.isEmpty, "no per-device list, so nothing to open")
            #expect(model.tiles[1].details.isEmpty)
        }

        @Test
        func testGPUMemoryReadsAgainstTheLimit() throws {
            let history = (0..<10).map { Double($0) * Double(gigabyte) }
            let live = frames().replacing(detail: detail(
                gpuMemory: gpuMemory(inUse: 36 * gigabyte, limit: 48 * gigabyte), gpuMemoryHistory: history))
            let tile = SummaryModel.project(live).tiles[6]
            #expect(tile.state == .live)
            #expect(tile.headline == "36 GB")
            #expect(tile.footer == "75.0% of 48 GB limit")
            #expect(tile.colorToken == "accentGPU")
            // Plotted as a share of the limit, so the gap above the line is the headroom.
            #expect(tile.axis == ChartAxis.percent)
            #expect(tile.series.first?.values.last == 18.75, "9 GB of a 48 GB limit")
            #expect(tile.series.first?.capacity == 60)
            #expect(tile.details.contains("In use: 36 GB. Allocated: 37 GB."))
            #expect(tile.details.contains("Headroom: 12 GB."))
            #expect(tile.details.contains("The limit is advice, not a wall."))
            #expect(!tile.details.contains("set by hand"))
        }

        @Test
        func testGPUMemoryWithARaisedLimitSaysSo() throws {
            let live = frames().replacing(detail: detail(
                gpuMemory: gpuMemory(inUse: 50 * gigabyte, limit: 56 * gigabyte, override: 57344)))
            let tile = SummaryModel.project(live).tiles[6]
            #expect(tile.footer == "89.3% of 56 GB limit · custom")
            #expect(tile.details.contains("iogpu.wired_limit_mb is 57344"))
            // The figure is not called macOS's advice and a hand-set value in one breath.
            #expect(tile.details.contains("Limit: 56 GB, as macOS reports it for this GPU."))
            #expect(!tile.details.contains("advises"))
        }

        /// The GPU can hold more than the limit. The tile says how far past it is: a share
        /// capped at 100% and a headroom of zero would hide the one moment that matters.
        @Test
        func testGPUMemoryPastTheLimitSaysHowFar() throws {
            let live = frames().replacing(detail: detail(
                gpuMemory: gpuMemory(inUse: 50 * gigabyte, limit: 48 * gigabyte)))
            let tile = SummaryModel.project(live).tiles[6]
            #expect(tile.footer == "104.2% of 48 GB limit")
            #expect(tile.details.contains("In use is 2 GB past it."))
            #expect(!tile.details.contains("Headroom"))
        }

        @Test
        func testSimpleGraphicsMemoryHoverMentionsTheLimitOnlyWhenThereIsOne() throws {
            let noLimit = frames().replacing(detail: detail(gpuMemory: gpuMemory(inUse: 3 * gigabyte, limit: nil)))
            let simple = SummaryModel.project(noLimit).simplified(frames: noLimit, previous: nil).0
            #expect(!simple.tiles[6].explanation.contains("limit"))
            #expect(simple.tiles[6].explanation.contains("graphics processor"))
        }

        @Test
        func testGPUMemoryWithNoLimitScalesToItsOwnPeakAndClaimsNoShare() throws {
            let live = frames().replacing(detail: detail(
                gpuMemory: gpuMemory(inUse: 3 * gigabyte, limit: nil),
                gpuMemoryHistory: [Double(gigabyte), 3 * Double(gigabyte)]))
            let tile = SummaryModel.project(live).tiles[6]
            #expect(tile.headline == "3 GB")
            #expect(tile.footer == "Limit not reported")
            #expect(tile.axis == ChartAxis(min: 0, max: 5_000_000_000), "the next 1, 2 or 5 above a 3.2 billion byte peak")
            #expect(tile.details.contains("Limit: not reported by this Mac."))
        }

        @Test
        func testGPUMemoryUnavailableShowsTheMarkAndNoPlot() throws {
            let dark = frames().replacing(detail: detail(
                gpuMemoryState: .unavailable(reason: PrivateAPI.disabledReason)))
            let tile = SummaryModel.project(dark).tiles[6]
            #expect(tile.state.isUnavailable)
            #expect(tile.headline == Format.unknown)
            #expect(tile.series.isEmpty)
            #expect(tile.footer.isEmpty)
        }

        @Test
        func testCoolingShowsTheFastestFanAndItsShareOfRange() throws {
            let live = frames().replacing(detail: detail(fans: twoFans(), fanHistory: [1000, 1200, 1320]))
            let tile = SummaryModel.project(live).tiles[7]
            #expect(tile.state == .live)
            #expect(tile.headline == "1320 rpm")
            #expect(tile.footer == "2 fans · 16.0% of range")
            #expect(tile.colorToken == "accentThermal")
            #expect(tile.axis == ChartAxis(min: 0, max: 3000), "the fans' own maximum, so height is speed against that maximum")
            #expect(tile.details.contains("Percent of range is where a fan sits between its own minimum and maximum speed"))
            #expect(tile.series.first?.values == [1000, 1200, 1320])
            #expect(tile.details.contains("Fan 1: 1320 rpm, range 1000 rpm to 3000 rpm, 16.0% of range."))
            #expect(tile.details.contains("Fan 2: 1300 rpm"))
            #expect(tile.details.contains("macOS cooling state: Nominal thermal pressure."))
            #expect(tile.details.contains("GlowTop never sets a fan speed."))
        }

        @Test
        func testStoppedFansAreAReadingNotAFault() throws {
            let stopped = FanSample(fans: [FanSample.Fan(index: 0, rpm: 0, minimumRPM: 0, maximumRPM: 6000,
                                                         fractionOfRange: 0)], rejected: [])
            let tile = SummaryModel.project(frames().replacing(detail: detail(fans: stopped))).tiles[7]
            #expect(tile.state == .live)
            #expect(tile.headline == "0 rpm")
            #expect(tile.footer == "1 fan · stopped")
        }

        @Test
        func testAFanWithNoRangeGetsTheCountAlone() throws {
            let bare = FanSample(fans: [FanSample.Fan(index: 0, rpm: 2400, minimumRPM: nil, maximumRPM: nil,
                                                      fractionOfRange: nil)], rejected: [1])
            let live = frames().replacing(detail: detail(fans: bare, fanHistory: [2400]))
            let tile = SummaryModel.project(live).tiles[7]
            #expect(tile.footer == "1 fan")
            #expect(tile.axis == ChartAxis(min: 0, max: 5000))
            #expect(tile.details.contains("Not shown: fan 2."))
        }

        @Test
        func testAMacWithNoFansShowsTheUnavailableMark() throws {
            let fanless = frames().replacing(detail: detail(fanState: .unavailable(reason: "unsupported on this Mac")))
            let model = SummaryModel.project(fanless)
            #expect(model.tiles[7].state.isUnavailable)
            #expect(model.tiles[7].headline == Format.unknown)
            #expect(model.tiles[7].series.isEmpty)
            #expect(model.tiles[7].details.contains("Unavailable: unsupported on this Mac"))
            // A Mac with no fans is not a degraded Mac: the status line does not count it.
            #expect(model.status.phrase == SummaryModel.project(frames()).status.phrase)
        }

        @Test
        func testSimpleModeNamesTheTwoTilesPlainlyAndGivesNoVerdict() throws {
            let live = frames().replacing(detail: detail(
                fans: twoFans(), gpuMemory: gpuMemory(inUse: 36 * gigabyte, limit: 48 * gigabyte)))
            let simple = SummaryModel.project(live).simplified(frames: live, previous: nil).0
            #expect(simple.tiles[6].title == "GRAPHICS MEMORY")
            #expect(simple.tiles[7].title == "FANS")
            #expect(simple.tiles[6].verdict == nil)
            #expect(simple.tiles[7].verdict == nil)
            #expect(simple.tiles[6].headline == "36 GB")
            #expect(simple.tiles[6].explanation == SimpleLabels.explanations[10])
            #expect(simple.tiles[7].explanation == SimpleLabels.explanations[11])
            #expect(!simple.tiles[6].details.isEmpty)
        }

        @Test
        func testNetworkFooterGainsTheInterfaceNameAndLinkSpeed() throws {
            let wired = NetworkInterfaceRate(name: "en0", displayName: "Ethernet", kind: "Ethernet",
                                             linkBitsPerSecond: 10_000_000_000,
                                             bytesInPerSecond: 151_756, bytesOutPerSecond: 23_142)
            let wireless = NetworkInterfaceRate(name: "en1", displayName: "Wi-Fi", kind: "IEEE80211",
                                                linkBitsPerSecond: 0, bytesInPerSecond: 0, bytesOutPerSecond: 0)
            let live = frames().replacing(detail: detail(interfaces: [wired, wireless]))
            let tile = SummaryModel.project(live).tiles[1]
            #expect(tile.footer == "Ethernet (en0) · 10 Gb/s · 192.168.1.42")
            #expect(tile.details.contains("Ethernet (en0), 10 Gb/s link: receiving 148.2 KB/s, sending 22.6 KB/s."))
            #expect(tile.details.contains("Wi-Fi (en1): receiving 0 B/s, sending 0 B/s."))
            #expect(tile.details.contains("opens no network connection"))

            // The primary interface is not in the detail list: the footer is the old one.
            let other = frames().replacing(detail: detail(interfaces: [wireless]))
            #expect(SummaryModel.project(other).tiles[1].footer == "en0 · 192.168.1.42")
        }

        /// The second reference machine's own seven counted interfaces (recon of 2026-12-22):
        /// Wi-Fi, one unnamed interface that was sending, and five unnamed ones that were not.
        @Test
        func testIdleInterfacesWithNoNameShareOneLine() throws {
            func unnamed(_ name: String, out: Double = 0) -> NetworkInterfaceRate {
                NetworkInterfaceRate(name: name, displayName: nil, kind: nil, linkBitsPerSecond: 0,
                                     bytesInPerSecond: 0, bytesOutPerSecond: out)
            }
            let wireless = NetworkInterfaceRate(name: "en1", displayName: "Wi-Fi", kind: "IEEE80211",
                                                linkBitsPerSecond: 53_950_000,
                                                bytesInPerSecond: 69_220.5, bytesOutPerSecond: 5_089.7)
            let rows = [wireless, unnamed("anri0", out: 1_017.9), unnamed("awdl0"), unnamed("nan0"),
                        unnamed("utun4"), unnamed("utun5"), unnamed("utun6")]
            let details = SummaryModel.project(frames().replacing(detail: detail(interfaces: rows))).tiles[1].details

            #expect(details.contains("Wi-Fi (en1), "))
            #expect(details.contains("anri0: receiving 0 B/s, sending "))
            #expect(details.contains("Idle right now, with no name from macOS: awdl0, nan0, utun4, utun5, utun6."))
            for name in ["awdl0", "nan0", "utun4", "utun5", "utun6"] {
                #expect(!details.contains("\(name): receiving"), Comment(rawValue: name))
            }

            // Nothing idle and unnamed: the closing line is not there at all.
            let named = SummaryModel.project(frames().replacing(detail: detail(interfaces: [wireless]))).tiles[1].details
            #expect(!named.contains("Idle right now"))
        }

        /// §5.6.3: where the processor's share is an estimate, every line that gives it says so.
        @Test
        func testAnEstimatedProcessorShareIsCalledOneInTheDetails() throws {
            let now = ContinuousClock().now
            let estimated = EnergySample(
                watts: 19.65, cpuWatts: 19.47, gpuWatts: 0.18, aneWatts: nil,
                contributingChannels: ["GPU Energy"],
                aneUnavailableReason: "Neural Engine energy counter is not advancing on this macOS",
                cpuEstimateSource: "PMP0 Energy: MACC0, MACC0 SRAM, MACC1, MACC1 SRAM, PACC, PACC SRAM"
            )
            let details = SummaryModel.energyDetails(estimated, state: .live, sampledAt: now, now: now)
            #expect(details.contains("Total: about \(Format.power(watts: 19.65))."))
            #expect(details.contains("Processor about \(Format.power(watts: 19.47)), estimated. Graphics \(Format.power(watts: 0.18))."))
            #expect(details.contains("Processor power is an estimate."))
            #expect(details.contains("The Neural Engine and memory have no reading here."))
            #expect(details.contains("The total is the processor estimate plus graphics."))
            #expect(details.contains("Source: IOReport power-management histograms (PMP0 Energy: MACC0, MACC0 SRAM, MACC1, MACC1 SRAM, PACC, PACC SRAM) for the processor; IOReport Energy Model, channel GPU Energy, for graphics (private macOS interface)."))
            #expect(!details.contains("Neural Engine channels this Mac reports"))

            // A counted reading reads word for word as it did.
            let counted = EnergySample(watts: 8.4, cpuWatts: 8, gpuWatts: 0.4, aneWatts: 0,
                                       contributingChannels: ["CPU Energy", "GPU", "ANE"])
            let plain = SummaryModel.energyDetails(counted, state: .live, sampledAt: now, now: now)
            #expect(plain.contains("Total: 8.4 W."))
            #expect(plain.contains("Processor \(Format.power(watts: 8)). Graphics \(Format.power(watts: 0.4))."))
            #expect(plain.contains("The total is the sum of the processor, graphics and Neural Engine channels this Mac reports."))
            #expect(plain.contains("Source: IOReport Energy Model, channels CPU Energy, GPU, ANE (private macOS interface)."))
            #expect(!plain.contains("estimate"))

            // The tile's headline carries the mark, and only for an estimate.
            #expect(Format.estimateMark == "~")
            #expect(Format.power(watts: 8.4, estimated: true) == "~8.4 W")
            #expect(Format.power(watts: 8.4, estimated: false) == "8.4 W")
            let marked = SummaryModel.project(frames(energyState: .live, energy: estimated)).tiles[2]
            #expect(marked.title == "ENERGY")
            #expect(marked.headline == Format.estimateMark + Format.power(watts: 19.65))
            let unmarked = SummaryModel.project(frames(energyState: .live, energy: counted)).tiles[2]
            #expect(unmarked.headline == "8.4 W")
        }

        @Test
        func testDiskDetailsListEachDeviceWithWhatTheRegistrySays() throws {
            let inside = StorageDevice(bsdName: "disk0", productName: "APPLE SSD AP1024Z",
                                       interconnect: "Apple Fabric", location: "Internal",
                                       bytesRead: 0, bytesWritten: 0)
            let outside = StorageDevice(bsdName: "disk4", productName: "Fast Enclosure", interconnect: "Thunderbolt",
                                        location: "External", bytesRead: 0, bytesWritten: 0)
            let image = StorageDevice(bsdName: "disk9", productName: "Disk Image", interconnect: nil,
                                      location: "File", bytesRead: 0, bytesWritten: 0)
            let unnamed = StorageDevice(bsdName: "disk7", productName: nil, interconnect: nil, location: nil,
                                        bytesRead: 0, bytesWritten: 0)
            #expect(SummaryModel.storageLabel(inside) == "APPLE SSD AP1024Z (internal, Apple Fabric)")
            #expect(SummaryModel.storageLabel(outside) == "Fast Enclosure (external, Thunderbolt)")
            #expect(SummaryModel.storageLabel(image) == "Disk Image (disk image)")
            #expect(SummaryModel.storageLabel(unnamed) == "disk7", "nothing known is nothing claimed")

            let live = frames().replacing(detail: detail(devices: [
                StorageDeviceRate(device: outside, readBytesPerSecond: 2_147_483_648, writeBytesPerSecond: 0),
                StorageDeviceRate(device: inside, readBytesPerSecond: 0, writeBytesPerSecond: 1024),
            ]))
            let tile = SummaryModel.project(live).tiles[0]
            #expect(tile.details.contains("Fast Enclosure (external, Thunderbolt): read 2 GB/s, write 0 B/s."))
            #expect(tile.details.contains("APPLE SSD AP1024Z (internal, Apple Fabric): read 0 B/s, write 1 KB/s."))
            // The tile itself is the machine-wide total it always was.
            #expect(tile.headline == SummaryModel.project(frames()).tiles[0].headline)
            #expect(tile.footer == SummaryModel.project(frames()).tiles[0].footer)
        }

        @Test
        func testEnergyDetailsSplitThePowerByPart() throws {
            let live = frames(energyState: .live, energy: energySample())
            let technical = SummaryModel.project(live)
            let simple = technical.simplified(frames: live, previous: nil).0
            for tile in [technical.tiles[2], simple.tiles[2]] {
                #expect(tile.details.contains("Total: 8.4 W."))
                #expect(tile.details.contains("Processor 4.0 W. Graphics 3.0 W. Neural Engine 1.00 W."))
                #expect(tile.details.contains("It covers the chip, not the whole Mac"))
                #expect(tile.details.contains("channels CPU Energy, GPU, ANE"))
            }
            // Unavailable: the reason and the scope, and no numbers from an older reading.
            let dark = SummaryModel.project(frames()).tiles[2].details
            #expect(dark.contains("Unavailable: \(MetricStore.notBuiltReason)"))
            #expect(!dark.contains("Total:"))
        }

        @Test
        func testGPUMemoryDetailsNameTheBusiestGPUAppsAsTimeNotMemory() throws {
            let rows = [
                ProcessRow(pid: 30, name: "Renderer", cpuPercent: 5, residentBytes: 1, threadCount: 1, gpuPercent: 12.5),
                ProcessRow(pid: 10, name: "Model Server", cpuPercent: 5, residentBytes: 1, threadCount: 1, gpuPercent: 71),
                ProcessRow(pid: 20, name: "Idle App", cpuPercent: 5, residentBytes: 1, threadCount: 1, gpuPercent: 0),
                ProcessRow(pid: 40, name: "No Client", cpuPercent: 5, residentBytes: 1, threadCount: 1),
            ]
            let sample = ProcessSample(rows: rows, totalCount: 4, inspectableCount: 4, enumerationMilliseconds: 1)
            let text = SummaryModel.gpuMemoryDetails(
                gpuMemory(inUse: 36 * gigabyte, limit: 48 * gigabyte), state: .live, processes: sample,
                sampledAt: now, now: now)
            #expect(text.contains("1. Model Server 71.0%\n2. Renderer 12.5%"))
            #expect(!text.contains("Idle App"))
            #expect(!text.contains("No Client"))
            #expect(text.contains("GPU time, not memory"))

            let none = SummaryModel.gpuMemoryDetails(
                gpuMemory(inUse: 36 * gigabyte, limit: 48 * gigabyte), state: .live, processes: nil,
                sampledAt: now, now: now)
            #expect(!none.contains("Busiest on the GPU"))
        }

        @Test
        func testMemoryDetailsCarryTheDepthLines() throws {
            let text = SummaryModel.project(frames()).memory.details
            #expect(text.contains("Wired:"))
            #expect(text.contains("waiting for a second reading"))
        }

    }
}
