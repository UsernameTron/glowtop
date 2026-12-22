import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §14.1. Phase-11 sub-steps 3.1 and 3.2.
    ///
    /// The projection's arithmetic (the histogram mean, the opacity ramp, the cumulative bands),
    /// its locked strings (byte-exact, two spaces included), and this file's own copy of the
    /// `Format` grep test -- `SummaryModelTests`' copy reads `SummaryModel.swift` only.
    final class PowerFreqModelTests {
        // MARK: - Fixtures

        private func state(_ name: String, _ megahertz: Double?, _ fraction: Double) -> ClusterFrequency.State {
            ClusterFrequency.State(name: name, megahertz: megahertz, residencyFraction: fraction,
                                   isIdle: megahertz == nil)
        }

        /// `DOWN` (idle), `V0` at 1000 MHz, `V1` at 4000 MHz unless given. Paired against
        /// `voltage-states5-sram` unless `table` is `nil`, in which case the cluster wants
        /// `missingKey` (D-11).
        private func cluster(
            _ label: String, coreCount: Int = 5, states: [ClusterFrequency.State]? = nil,
            average: Double? = 3920, table: String? = "voltage-states5-sram",
            missingKey: String = "voltage-states5-sram"
        ) -> ClusterFrequency {
            let states = states ?? [state("DOWN", nil, 0.5), state("V0", 1000, 0.3), state("V1", 4000, 0.2)]
            return ClusterFrequency(
                name: label, label: label, coreCount: coreCount, states: states,
                averageMegahertz: table == nil ? nil : average,
                maxMegahertz: table == nil ? nil : states.compactMap(\.megahertz).max(),
                tableSource: table.map { "device-tree:\($0)" },
                missingTableKey: table == nil ? missingKey : nil
            )
        }

        private func frame<T: Sendable>(_ value: T?, _ state: MetricState) -> MetricStore.Frame<T> {
            MetricStore.Frame(previous: nil, current: value, sampledAt: nil,
                              interval: SampleRate.hz2, state: state)
        }

        /// D-04's example reading. `watts` stays the three-channel sum (D-07); DRAM rides beside.
        private func energySample(cpu: Double? = 3.1, gpu: Double? = 0.9, ane: Double? = 0.0,
                                  dram: Double? = 1.2) -> EnergySample {
            EnergySample(watts: (cpu ?? 0) + (gpu ?? 0) + (ane ?? 0), cpuWatts: cpu, gpuWatts: gpu,
                         aneWatts: ane, contributingChannels: ["CPU Energy", "GPU", "ANE"],
                         dramWatts: dram)
        }

        /// Only the fields this model reads; every cluster shares one `residency`/`average`
        /// history so a fixture is one line. `watts` is the four channel histories, CPU, GPU,
        /// ANE, DRAM -- one sample each unless given.
        private func frames(
            clusters: [ClusterFrequency] = [], residency: [[Double]] = [], average: [Double] = [],
            frequencyState: MetricState = .live,
            energyState: MetricState = .unavailable(reason: MetricStore.notBuiltReason),
            energy: EnergySample? = nil, watts: [[Double]] = [[3.1], [0.9], [0.0], [1.2]]
        ) -> SummaryFrames {
            let absent = MetricState.unavailable(reason: MetricStore.notBuiltReason)
            let sample = FrequencySample(
                performanceMegahertz: 3920, maxMegahertz: 4000, fraction: 0.98, stateCount: 2,
                tableSource: "device-tree:voltage-states5-sram", clusters: clusters
            )
            let energySample = energyState == .live || energyState == .stalled
                ? (energy ?? self.energySample()) : nil
            return SummaryFrames(
                cpu: frame(nil, absent), memory: frame(nil, absent), disk: frame(nil, absent),
                network: frame(nil, absent), processes: frame(nil, absent), gpu: frame(nil, absent),
                energy: frame(energySample, energyState), thermal: frame(nil, absent),
                frequency: frame(frequencyState == .live ? sample : nil, frequencyState),
                cpuTotal: [], cpuSystem: [], memoryHistory: [], diskHistory: [], networkHistory: [],
                gpuHistory: [], energyHistory: [], temperatureHistory: [], temperatureNames: [],
                powerSource: nil, thermalPressure: .nominal, generation: 1, health: [],
                clusterHistory: clusters.map {
                    ClusterHistory(name: $0.name, residency: residency, averageMegahertz: average)
                },
                cpuWattsHistory: watts[0], gpuWattsHistory: watts[1],
                aneWattsHistory: watts[2], dramWattsHistory: watts[3]
            )
        }

        private func assertEqual(_ actual: [Double], _ expected: [Double], accuracy: Double = 1e-9,
                                 sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(actual.count == expected.count, sourceLocation: sourceLocation)
            for (a, e) in zip(actual, expected) { #expect(abs((a) - (e)) <= (accuracy), sourceLocation: sourceLocation) }
        }

        // MARK: - §14.1's accents by tier (§5.1.4)

        @Test
        func testTheSlowestTierTakesTheSecondAccent() throws {
            let classic = HardwareTopology.legacy(logicalCores: 14, performanceCores: 10)
            #expect(PowerFreqModel.accentToken(label: "P0", topology: classic) == "accentClock")
            #expect(PowerFreqModel.accentToken(label: "P1", topology: classic) == "accentClock")
            #expect(PowerFreqModel.accentToken(label: "E", topology: classic) == "accentGPU")

            let studio = HardwareTopology.make(
                logicalCores: 18,
                levels: [.init(name: "Super", logicalCores: 6, coresPerCluster: 6),
                         .init(name: "Performance", logicalCores: 12, coresPerCluster: 6)],
                deviceTree: []
            )
            #expect(PowerFreqModel.accentToken(label: "S", topology: studio) == "accentClock")
            #expect(PowerFreqModel.accentToken(label: "P0", topology: studio) == "accentGPU")
            #expect(PowerFreqModel.accentToken(label: "P1", topology: studio) == "accentGPU")

            // No topology, or a label no tier claims: the rule 1.2 shipped.
            #expect(PowerFreqModel.accentToken(label: "E", topology: nil) == "accentGPU")
            #expect(PowerFreqModel.accentToken(label: "P0", topology: nil) == "accentClock")
            #expect(PowerFreqModel.accentToken(label: "E", topology: studio) == "accentGPU")

            let oneTier = HardwareTopology.make(logicalCores: 8, levels: [], deviceTree: [])
            #expect(PowerFreqModel.accentToken(label: "P0", topology: oneTier) == "accentClock")

            // A channel's own name is not a tier's label, whatever letter it starts with.
            #expect(PowerFreqModel.accentToken(label: "PCPU", topology: studio) == "accentClock")
            #expect(PowerFreqModel.accentToken(label: "ECPU1", topology: studio) == "accentGPU")
            #expect(PowerFreqModel.isLabel("P1", ofTier: "P"))
            #expect(!PowerFreqModel.isLabel("PCPU", ofTier: "P"))
        }

        /// A column whose channel could not be paired shows the channel's name, and a core
        /// count that was never read is left out instead of printed as zero.
        @Test
        func testACountThatWasNotReadIsLeftOutOfTheCaption() throws {
            #expect(PowerFreqModel.caption(cluster("PCPU", coreCount: 0), state: .warming) == "PCPU  ···")
            #expect(PowerFreqModel.caption(cluster("S", coreCount: 1), state: .warming) == "S · 1 core  ···")
            #expect(PowerFreqModel.caption(cluster("P0", coreCount: 6), state: .warming) == "P0 · 6 cores  ···")
        }

        // MARK: - The ramp

        @Test
        func testRampOpacityHitsTheFourLockedPoints() throws {
            #expect(abs((PowerFreqModel.rampOpacity(rank: 0, activeCount: 1)) - (1.0)) <= (1e-12))
            #expect(abs((PowerFreqModel.rampOpacity(rank: 0, activeCount: 20)) - (0.25)) <= (1e-12))
            #expect(abs((PowerFreqModel.rampOpacity(rank: 19, activeCount: 20)) - (1.0)) <= (1e-12))
            #expect(abs((PowerFreqModel.rampOpacity(rank: 9, activeCount: 19)) - (0.625)) <= (1e-12))
        }

        // MARK: - The histogram

        /// A newest-only implementation returns `[0.20, 0.30, 0.20, 0.30]`; a mean returns
        /// `[0.30, 0.20, 0.30, 0.20]`. The sum assertion catches a normalisation bug; the
        /// element assertions catch a transposition.
        @Test
        func testHistogramSharesOverAKnownBuffer() throws {
            let shares = PowerFreqModel.histogramShares([
                [0.50, 0.10, 0.30, 0.10],
                [0.20, 0.20, 0.40, 0.20],
                [0.20, 0.30, 0.20, 0.30],
            ], stateCount: 4)
            assertEqual(shares, [0.30, 0.20, 0.30, 0.20])
            #expect(abs((shares.reduce(0, +)) - (1.0)) <= (1e-9))
        }

        @Test
        func testHistogramSkipsSamplesWhoseStateCountChanged() throws {
            let shares = PowerFreqModel.histogramShares([
                [0.50, 0.10, 0.30, 0.10],
                [0.20, 0.20, 0.40, 0.20],
                [0.20, 0.30, 0.20, 0.30],
                [0.10, 0.20, 0.70],
            ], stateCount: 4)
            assertEqual(shares, [0.30, 0.20, 0.30, 0.20])
        }

        @Test
        func testHistogramOverAnEmptyBufferIsEmpty() throws {
            #expect(PowerFreqModel.histogramShares([], stateCount: 4) == [])
            #expect(PowerFreqModel.histogramShares([[0, 0, 0]], stateCount: 4) == [])
        }

        @Test
        func testSparseLabelRuleAtEightBarsAndAtTwenty() throws {
            #expect(PowerFreqModel.labelledIndices(barCount: 8) == [0, 4, 7])
            #expect(PowerFreqModel.labelledIndices(barCount: 20) == [0, 4, 8, 12, 16, 19])
            #expect(PowerFreqModel.labelledIndices(barCount: 1) == [0])
        }

        @Test
        func testSpanFooterGrowsFromTwelveToSixty() throws {
            #expect(PowerFreqModel.spanFooter(sampleCount: 24) == "24 samples")
            #expect(PowerFreqModel.spanFooter(sampleCount: 120) == "120 samples")
            #expect(PowerFreqModel.spanFooter(sampleCount: 0) == "0 samples")
            #expect(PowerFreqModel.spanFooter(sampleCount: 240) == "240 samples")
        }

        // MARK: - Cards 1 and 2

        @Test
        func testResidencyBandsAreCumulativeAndIdleIsTheBottomBandAtEightPercent() throws {
            let f = frames(clusters: [cluster("P0")], residency: [[0.5, 0.3, 0.2], [0.5, 0.3, 0.2]],
                           average: [3920, 3920])
            let series = PowerFreqModel.project(f).columns[0].residencySeries
            #expect(series.count == 3)
            #expect(series[0].fill == .solid(opacity: 0.08))
            assertEqual(series[0].values, [50, 50])
            assertEqual(series[1].values, [80, 80])
            assertEqual(series[2].values, [100, 100])
            #expect(abs((series[1].opacity) - (0.25)) <= (1e-12))
            #expect(abs((series[2].opacity) - (1.0)) <= (1e-12))
        }

        @Test
        func testColumnOrderAndAccentsMatchTheLockedTable() throws {
            let columns = PowerFreqModel.project(frames(clusters: [cluster("P0"), cluster("P1"), cluster("E", coreCount: 4)])).columns
            #expect(columns.map(\.label) == ["P0", "P1", "E"])
            #expect(columns.map(\.accentToken) == ["accentClock", "accentClock", "accentGPU"])
        }

        /// D-11, held by a test: one column's failure is that column's alone.
        @Test
        func testAColumnWhoseTableDidNotPairIsUnavailableAloneAndNamesTheKey() throws {
            let f = frames(clusters: [cluster("P0"), cluster("E", coreCount: 4, table: nil, missingKey: "voltage-states1-sram")],
                           residency: [[0.5, 0.3, 0.2]], average: [3920])
            let columns = PowerFreqModel.project(f).columns
            #expect(columns[1].state.isUnavailable)
            #expect(columns[1].unavailableText == "No voltage-states1-sram table")
            #expect(columns[1].residencySeries.isEmpty)
            #expect(columns[1].averageSeries == nil)
            #expect(columns[0].state == .live)
            #expect(columns[0].residencySeries.count == 3)
        }

        /// Byte-exact, two spaces included. The warming form is reached through the caption
        /// helper: a warming frequency frame carries no sample, so `project` has no cluster to
        /// caption and omits the columns (§4.8's whole-card treatment).
        @Test
        func testCaptionStringsMatchTheCopywritingContract() throws {
            let live = PowerFreqModel.project(frames(clusters: [cluster("P0")])).columns[0]
            #expect(live.caption == "P0 · 5 cores  3.92 GHz")
            #expect(PowerFreqModel.caption(cluster("P0"), state: .warming) == "P0 · 5 cores  ···")
            let unpaired = PowerFreqModel.project(frames(clusters: [cluster("E", coreCount: 4, table: nil)])).columns[0]
            #expect(unpaired.caption == "E · 4 cores  —")

            // Wave-2 finding: a cluster fully power-gated over the interval pairs its table but
            // has no active time, so `averageMegahertz` is `nil` -- a live column reading `—`,
            // not D-11's unavailable one.
            let gated = PowerFreqModel.project(frames(clusters: [cluster("P0", average: nil)])).columns[0]
            #expect(gated.caption == "P0 · 5 cores  —")
            #expect(gated.state == .live)
        }

        // MARK: - Card 3

        /// §5.6.3: an estimated processor share marks the total and its own entry, and
        /// nothing else. The parts with no reading show the placeholder.
        @Test
        func testAnEstimatedProcessorShareIsMarkedOnTheCardAndACountedOneIsNot() throws {
            let estimate = EnergySample(watts: 19.7, cpuWatts: 19.5, gpuWatts: 0.2, aneWatts: nil,
                                        contributingChannels: ["GPU Energy"],
                                        aneUnavailableReason: "Neural Engine energy counter is not advancing on this macOS",
                                        cpuEstimateSource: "PMP0 Energy: PACC")
            let model = PowerFreqModel.project(frames(energyState: .live, energy: estimate,
                                                      watts: [[19.5], [0.2], [.nan], [.nan]]))
            #expect(model.power.headline == "~19.7 W")
            #expect(model.power.footer == "CPU ~19.5 W · GPU 0.2 W · ANE \(Format.unknown) · DRAM \(Format.unknown)")

            let counted = PowerFreqModel.project(frames(energyState: .live))
            #expect(!counted.power.headline.contains("~"))
            #expect(!counted.power.footer.contains("~"))
        }

        @Test
        func testPowerFooterNamesEveryChannelWithOneTrailingWatt() throws {
            let model = PowerFreqModel.project(frames(energyState: .live))
            #expect(model.power.footer == "CPU 3.1 W · GPU 0.9 W · ANE 0 W · DRAM 1.2 W")
            #expect(model.power.title == "PACKAGE POWER")
            #expect(model.power.colorToken == "accentEnergy")
            #expect(model.powerTooltip == PowerFreqModel.powerTooltip)
        }

        /// The four-channel total, **not** `EnergySample.watts`' `4.0 W` -- and the same number
        /// the stack's top edge reaches, which is the whole reason card 3 prints a total.
        @Test
        func testPowerHeadlineIsTheFourChannelTotalAndTheStacksTopEdge() throws {
            let model = PowerFreqModel.project(frames(energyState: .live))
            #expect(model.power.headline == "5.2 W")
            #expect(model.powerSeries.count == 4)
            #expect(model.powerSeries.map(\.colorToken) == ["accentCPU", "accentGPU", "accentNPU", "accentMemory"])
            assertEqual(model.powerSeries.map { $0.values[0] }, [3.1, 4.0, 4.0, 5.2])
            #expect(model.powerSeries[0].fill == .solid(opacity: 1.0))
            #expect(model.powerSeries[0].lineWidth == 0)
            #expect(model.powerSeries[0].capacity == 60)
            #expect(model.powerSeries.map(\.axis) == Array(repeating: model.powerAxis!, count: 4))
        }

        @Test
        func testPowerAxisFloorsAtFiveWatts() throws {
            let f = frames(energyState: .live, energy: energySample(cpu: 0.1, gpu: 0.1, ane: 0.1, dram: 0.1),
                           watts: [[0.1], [0.1], [0.1], [0.1]])
            let model = PowerFreqModel.project(f)
            #expect(model.powerAxis!.max >= 5)
            #expect(model.powerAxisLabels == ["0.0 W", "1.2 W", "2.5 W", "3.8 W", "5.0 W"])
        }

        @Test
        func testOmittingTheDRAMChannelDropsItsBandAndPrintsUnknownInTheFooter() throws {
            let model = PowerFreqModel.project(frames(energyState: .live, energy: energySample(dram: nil),
                                                     watts: [[3.1], [0.9], [0], [.nan]]))
            #expect(model.powerSeries.count == 3)
            #expect(model.powerSeries.map(\.colorToken) == ["accentCPU", "accentGPU", "accentNPU"])
            #expect(model.power.footer == "CPU 3.1 W · GPU 0.9 W · ANE 0 W · DRAM —")
            #expect(model.power.headline == "4.0 W")
        }

        @Test
        func testMissingChannelKeepsEarlierHistoryAndLeavesAGap() throws {
            let model = PowerFreqModel.project(frames(
                energyState: .live, energy: energySample(ane: nil),
                watts: [[3, 4], [1, 1], [0.002, .nan], [1, 1]]
            ))
            #expect(model.powerSeries.count == 4)
            #expect(abs((model.powerSeries[2].values[0]) - (4.002)) <= (0.0001))
            #expect(model.powerSeries[2].values[1].isNaN)
            #expect(model.powerSeries[3].values[1].isNaN)
            #expect(model.powerAxis!.max.isFinite)
            #expect(model.power.footer.contains("ANE —"))
        }

        @Test
        func testTinyNeuralEnginePowerIsNotRoundedToZero() throws {
            let model = PowerFreqModel.project(frames(energyState: .live, energy: energySample(ane: 0.002)))
            #expect(model.power.footer.contains("ANE 2.0 mW"))
        }

        /// The two providers fail independently; the pane goes dark only when both do (PWR-05).
        /// Card 3 carries the energy frame's own state either way.
        @Test
        func testPaneStateIsUnavailableOnlyWhenBothFramesAre() throws {
            let both = PowerFreqModel.project(frames(frequencyState: .unavailable(reason: "private APIs disabled"),
                                                     energyState: .unavailable(reason: "private APIs disabled")))
            #expect(both.paneState.isUnavailable)
            #expect(both.columns.isEmpty)
            #expect(both.power.headline == "—")
            #expect(both.power.footer == "")
            #expect(both.powerSeries.isEmpty)
            #expect(both.powerAxis == nil)
            #expect(both.powerAxisLabels.isEmpty)

            let energyOnly = PowerFreqModel.project(frames(frequencyState: .unavailable(reason: "key not present"),
                                                           energyState: .live))
            #expect(energyOnly.paneState == .live)
            #expect(energyOnly.columns.isEmpty)
            // Wave-3 finding: cards 1 and 2 key their whole-card §4.8 on this, not on `paneState`.
            #expect(energyOnly.frequencyState.isUnavailable)
            #expect(energyOnly.power.headline == "5.2 W")

            let warming = PowerFreqModel.project(frames(clusters: [cluster("P0")], energyState: .warming))
            #expect(warming.paneState == .warming)
            #expect(warming.columns.count == 1)
            #expect(warming.power.state == .warming)
            #expect(warming.power.headline == "···")
            #expect(warming.powerSeries.isEmpty)
        }

        // MARK: - §4.9's one-owner rule

        /// `SummaryModelTests`' copy reads `SummaryModel.swift` only, so this file guards its
        /// own. `wattsValue`'s `String(Format.power(watts:).dropLast(2))` is not a
        /// `String(format:` call and passes as written.
        @Test
        func testProjectionUsesFormatAndNotAdHocStringFormatting() throws {
            let path = #filePath.replacingOccurrences(
                of: "Tests/GlowTopCoreTests/PowerFreqModelTests.swift",
                with: "Sources/GlowTopCore/PowerFreqModel.swift"
            )
            #expect(path.hasSuffix("Sources/GlowTopCore/PowerFreqModel.swift"), Comment(rawValue: "re-pointed, not copy-pasted"))
            let source = try String(contentsOfFile: path, encoding: .utf8)
            #expect(!(source.contains("String(format:")))
            #expect(!(source.contains("NumberFormatter")))
        }
    }
}
