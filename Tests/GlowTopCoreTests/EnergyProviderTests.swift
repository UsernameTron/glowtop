import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §5.6.3 (package power) and §5.6.4 (the ANE). The unit conversion and channel
    /// selection are static pure functions, tested from fixture `IOReportChannel`s with no
    /// hardware.
    final class EnergyProviderTests {
        private func channel(_ name: String, unit: String, value: Int64) -> IOReportChannel {
            IOReportChannel(group: "Energy Model", subGroup: "", name: name, unit: unit, states: [], value: value)
        }

        @Test
        func testMilliJoulesConvertToJoules() throws {
            #expect(EnergyProvider.joules(1_500, unit: "mJ") == 1.5)
        }

        @Test
        func testNanoJoulesConvertToJoules() throws {
            #expect(EnergyProvider.joules(1_500_000_000, unit: "nJ") == 1.5)
        }

        @Test
        func testUnknownUnitLabelExcludesTheChannel() throws {
            #expect(EnergyProvider.joules(1_500, unit: "ticks") == nil)

            let channels = [channel("CPU Energy", unit: "wat", value: 1_000)]
            let composed = EnergyProvider.compose(channels: channels, seconds: 1)
            #expect(composed == nil, Comment(rawValue: "no target channel converted -- nothing to report"))
        }

        /// The single most likely way this provider ships a plausible wrong wattage: the group
        /// carries both `GPU` (mJ) and `GPU Energy` (nJ), a million units apart.
        @Test
        func testGPUAndGPUEnergyAreNotBothSummed() throws {
            let channels = [
                channel("CPU Energy", unit: "mJ", value: 1_000),
                channel("GPU", unit: "mJ", value: 500),
                channel("GPU Energy", unit: "nJ", value: 999_999_999_999), // would swamp the sum if included
                channel("ANE", unit: "mJ", value: 100),
            ]
            let composed = try #require(EnergyProvider.compose(channels: channels, seconds: 1))
            #expect(composed.gpuWatts == 0.5)
            #expect(!(composed.contributingChannels.contains("GPU Energy")))
            #expect(abs((composed.watts) - (1.6)) <= (0.0001), Comment(rawValue: "1.0 (CPU) + 0.5 (GPU) + 0.1 (ANE), never the nJ channel"))
        }

        /// §5.6.5: the bound catches a unit error, so it must admit any draw a Mac's own
        /// supply allows (480 W on the second reference machine) and still refuse a reading
        /// three orders of magnitude out.
        @Test
        func testPowerAboveTheSanityBoundIsUnavailableNotClamped() throws {
            #expect(!(EnergyProvider.isWithinPowerRange(1000.1)))
            #expect(EnergyProvider.isWithinPowerRange(1000))
            #expect(EnergyProvider.isWithinPowerRange(480))
            #expect(EnergyProvider.isWithinPowerRange(200.1))
            #expect(EnergyProvider.isWithinPowerRange(0))
            #expect(!(EnergyProvider.isWithinPowerRange(-0.1)))
            #expect(!(EnergyProvider.isWithinPowerRange(45_000)), "45 W read as milliwatts")
        }

        /// §5.0.4: a negative delta (a reset or wrapped counter) warms the whole sample rather
        /// than silently excluding one channel.
        @Test
        func testNegativeEnergyDeltaWarms() throws {
            let channels = [channel("CPU Energy", unit: "mJ", value: -5)]
            #expect(EnergyProvider.compose(channels: channels, seconds: 1) == nil)
        }

        @Test
        func testLowANEPowerIsPowerNotUtilization() throws {
            let result = try #require(EnergyProvider.compose(
                channels: [channel("ANE", unit: "mJ", value: 2)], seconds: 1
            ))
            #expect(result.aneWatts == 0.002)
            #expect(result.aneUnavailableReason == nil)
            #expect(result.aneRawEnergyDelta == 2)
            #expect(result.aneEnergyUnit == "mJ")
            #expect(Format.neuralPower(watts: result.aneWatts!) == "2.0 mW")
        }

        @Test
        func testANEZeroAndTinyPositivePowerRemainDistinct() throws {
            #expect(Format.neuralPower(watts: 0) == "0 W")
            #expect(Format.neuralPower(watts: 0.00001) == "<0.1 mW")
            #expect(Format.neuralPower(watts: 0.001) == "1.0 mW")
            #expect(Format.neuralPower(watts: 1.2) == "1.20 W")
        }

        @Test
        func testMissingANEIsUnavailableDespiteLiveCPUChannel() throws {
            let result = try #require(EnergyProvider.compose(
                channels: [channel("CPU Energy", unit: "mJ", value: 1000)], seconds: 1
            ))
            #expect(result.aneWatts == nil)
            #expect(result.aneUnavailableReason == "ANE channel unavailable on this Mac")
        }

        @Test
        func testUnknownANEUnitsKeepRawMetadataWithoutInventingPower() throws {
            let result = try #require(EnergyProvider.compose(channels: [
                channel("CPU Energy", unit: "J", value: 1),
                channel("ANE", unit: "ticks", value: 200)
            ], seconds: 1))
            #expect(result.aneWatts == nil)
            #expect(result.aneRawEnergyDelta == 200)
            #expect(result.aneEnergyUnit == "ticks")
            #expect(result.aneUnavailableReason == "Unrecognized ANE energy unit: ticks")
        }

        @Test
        func testSampleEncodingDoesNotClaimUtilization() throws {
            let sample = EnergySample(watts: 2, cpuWatts: 1, gpuWatts: 0, aneWatts: 1,
                                      contributingChannels: ["CPU Energy", "GPU", "ANE"],
                                      aneRawEnergyDelta: 1000, aneEnergyUnit: "mJ", sampleIntervalSeconds: 1)
            let json = try #require(String(data: JSONEncoder().encode(sample), encoding: .utf8))
            #expect(!(json.contains("aneUtilization")))
            #expect(!(json.contains("power/8W")))
            #expect(sample.aneSource == "IOReport Energy Model / ANE")
            #expect(sample.aneState(parent: .live) == .live)
            #expect(sample.aneState(parent: .stalled) == .stalled)
            #expect(sample.aneState(parent: .unavailable(reason: "permission denied")) == .unavailable(reason: "permission denied"))
        }

        @Test
        func testNonfiniteIntervalsAreRejected() throws {
            #expect(EnergyProvider.compose(channels: [channel("ANE", unit: "J", value: 1)], seconds: .nan) == nil)
            #expect(EnergyProvider.compose(channels: [channel("ANE", unit: "J", value: 1)], seconds: .infinity) == nil)
        }

        // MARK: - §14.1's DRAM band (phase-11, D-07)

        /// D-07 held exactly: DRAM is read, and the tile's sum and tooltip list do not move.
        @Test
        func testDRAMIsReadBesideTheHeadlineAndNotIntoIt() throws {
            let channels = [
                channel("CPU Energy", unit: "mJ", value: 3_000),
                channel("GPU", unit: "mJ", value: 900),
                channel("ANE", unit: "mJ", value: 0),
                channel("DRAM", unit: "mJ", value: 1_200),
            ]
            let composed = try #require(EnergyProvider.compose(channels: channels, seconds: 1))
            #expect(abs((composed.watts) - (3.9)) <= (1e-9))
            #expect(abs((try #require(composed.dramWatts)) - (1.2)) <= (1e-9))
            #expect(composed.contributingChannels == ["CPU Energy", "GPU", "ANE"])
        }

        @Test
        func testDRAMAbsentLeavesDramWattsNilAndTheSumUnchanged() throws {
            let channels = [
                channel("CPU Energy", unit: "mJ", value: 3_000),
                channel("GPU", unit: "mJ", value: 900),
                channel("ANE", unit: "mJ", value: 0),
            ]
            let composed = try #require(EnergyProvider.compose(channels: channels, seconds: 1))
            #expect(abs((composed.watts) - (3.9)) <= (1e-9))
            #expect(composed.dramWatts == nil)
            #expect(composed.contributingChannels == ["CPU Energy", "GPU", "ANE"])
        }

        // MARK: - The second reference machine (recon of 2026-12-22, Mac17,14)

        /// That machine numbers its parts: there is no `GPU`, `ANE` or `DRAM` channel, only
        /// `GPU0`, `ANE0` and `DRAM0`, beside the same `CPU Energy` and the same `GPU Energy`
        /// in nanojoules that must still never be summed.
        @Test
        func testTheNumberedChannelsAreReadWhereTheExactNamesAreAbsent() throws {
            let channels = [
                channel("CPU Energy", unit: "mJ", value: 4_000),
                channel("GPU Energy", unit: "nJ", value: 999_999_999_999),
                channel("GPU0", unit: "mJ", value: 900),
                channel("ANE0", unit: "mJ", value: 0),
                channel("DRAM0", unit: "mJ", value: 1_200),
                channel("DCS0", unit: "mJ", value: 50_000),
                channel("PCPU", unit: "mJ", value: 3_000),
            ]
            let composed = try #require(EnergyProvider.compose(channels: channels, seconds: 1))
            #expect(abs(composed.watts - 4.9) <= 1e-9)
            #expect(composed.cpuWatts == 4)
            #expect(composed.gpuWatts == 0.9)
            #expect(composed.aneWatts == 0)
            #expect(composed.dramWatts == 1.2)
            #expect(composed.contributingChannels == ["CPU Energy", "GPU0", "ANE0"])
            #expect(composed.aneChannelName == "ANE0")
            #expect(composed.aneUnavailableReason == nil)
            #expect(EnergyProvider.targetDeltas(channels).map(\.name) == ["CPU Energy", "GPU0", "ANE0", "DRAM0"])
        }

        @Test
        func testTheExactNameWinsAndNothingElseIsEverMatched() throws {
            let both = [channel("GPU", unit: "mJ", value: 500), channel("GPU0", unit: "mJ", value: 900)]
            #expect(EnergyProvider.channelName(for: "GPU", in: both) == "GPU")
            #expect(try #require(EnergyProvider.compose(channels: both, seconds: 1)).gpuWatts == 0.5)

            let lookalikes = [channel("GPU Energy", unit: "nJ", value: 1), channel("GPU SRAM0", unit: "mJ", value: 1),
                              channel("GPU1", unit: "mJ", value: 1), channel("CPU Energy0", unit: "mJ", value: 1)]
            #expect(EnergyProvider.channelName(for: "GPU", in: lookalikes) == nil)
            #expect(EnergyProvider.channelName(for: "CPU Energy", in: lookalikes) == nil)
            #expect(EnergyProvider.compose(channels: lookalikes, seconds: 1) == nil)
        }

        // MARK: - §5.6.3's stalled-counter rule

        private func delta(_ name: String, _ value: Int64) -> EnergyProvider.Delta {
            EnergyProvider.Delta(name: name, unit: "mJ", value: value)
        }

        /// The provider's two pieces of state and one step over them, so a test never hands
        /// an inout argument to `#expect`.
        private final class Counter {
            var stretch = EnergyProvider.Stretch()
            var stalls: Bool

            init(stalls: Bool) { self.stalls = stalls }

            func step(_ channels: [IOReportChannel], seconds: Double = 1) -> EnergyProvider.Step {
                var working = stretch
                var known = stalls
                let result = EnergyProvider.advance(&working, fresh: channels, seconds: seconds, stalls: &known)
                stretch = working
                stalls = known
                return result
            }
        }

        private func studioSample(cpu: Int64, gpu: Int64) -> [IOReportChannel] {
            [channel("CPU Energy", unit: "mJ", value: cpu), channel("GPU0", unit: "mJ", value: gpu),
             channel("ANE0", unit: "mJ", value: 0)]
        }

        @Test
        func testStallsAreExpectedFromMacOS27() throws {
            #expect(!EnergyProvider.stallsAreExpected(osMajorVersion: 15))
            #expect(!EnergyProvider.stallsAreExpected(osMajorVersion: 26))
            #expect(EnergyProvider.stallsAreExpected(osMajorVersion: 27))
            #expect(EnergyProvider.stallsAreExpected(osMajorVersion: 28))
        }

        /// A counter that has never been seen to stall reports every sample, as it always did.
        @Test
        func testACounterThatMovesEverySampleIsReportedEverySample() throws {
            let counter = Counter(stalls: false)
            for cpu in [Int64(1_000), 2_500, 1] {
                let step = counter.step(studioSample(cpu: cpu, gpu: 300))
                #expect(step == .reading(deltas: [delta("CPU Energy", cpu), delta("GPU0", 300), delta("ANE0", 0)], seconds: 1))
            }
            #expect(!counter.stalls)
            #expect(counter.stretch.seconds == 0)
            #expect(counter.stretch.deltas.isEmpty)
        }

        /// The reading taken on the second reference machine: `CPU Energy` at zero for whole
        /// seconds under load. Zero is not reported as 0 W. The first movement after a
        /// baseline only marks the start of the next stretch, and the one after it is the
        /// stretch's energy over the stretch's length, every channel carried alike.
        @Test
        func testAStalledCounterIsHeldAndThenReadOverTheWholeStretch() throws {
            let counter = Counter(stalls: EnergyProvider.stallsAreExpected(osMajorVersion: 27))

            // Stood still for two seconds, then moved: an anchor, not a reading.
            #expect(counter.step(studioSample(cpu: 0, gpu: 300)) == .holding)
            #expect(counter.step(studioSample(cpu: 0, gpu: 200)) == .holding)
            #expect(counter.stretch.seconds == 2)
            #expect(counter.step(studioSample(cpu: 90_000, gpu: 100)) == .holding)
            #expect(counter.stretch == EnergyProvider.Stretch(seconds: 0, deltas: [], startedAtMovement: true))

            // Still for two more seconds, then 12 J arrive at once: 4 W over three seconds.
            #expect(counter.step(studioSample(cpu: 0, gpu: 400)) == .holding)
            #expect(counter.step(studioSample(cpu: 0, gpu: 500)) == .holding)
            let step = counter.step(studioSample(cpu: 12_000, gpu: 600))
            let expected = [delta("CPU Energy", 12_000), delta("GPU0", 1_500), delta("ANE0", 0)]
            #expect(step == .reading(deltas: expected, seconds: 3))

            let summed = expected.map { channel($0.name, unit: $0.unit, value: $0.value) }
            let composed = try #require(EnergyProvider.compose(channels: summed, seconds: 3))
            let cpuWatts = try #require(composed.cpuWatts)
            let gpuWatts = try #require(composed.gpuWatts)
            #expect(abs(cpuWatts - 4) <= 1e-9)
            #expect(abs(gpuWatts - 0.5) <= 1e-9)
            #expect(abs(composed.watts - 4.5) <= 1e-9, "never the 12 W a one-second reading of the catch-up would give")
        }

        /// A Mac not known to stall learns it the first time a whole interval passes with
        /// no movement. A stretch that began at a movement is then trusted; one that began
        /// at a baseline is not.
        @Test
        func testAStallIsLearnedTheFirstTimeItIsSeen() throws {
            let counter = Counter(stalls: false)
            let first = counter.step(studioSample(cpu: 1_000, gpu: 0))
            #expect(first == .reading(deltas: [delta("CPU Energy", 1_000), delta("GPU0", 0), delta("ANE0", 0)], seconds: 1))
            #expect(counter.step(studioSample(cpu: 0, gpu: 0)) == .holding)
            #expect(counter.stalls)
            let caughtUp = counter.step(studioSample(cpu: 3_000, gpu: 0))
            #expect(caughtUp == .reading(deltas: [delta("CPU Energy", 3_000), delta("GPU0", 0), delta("ANE0", 0)], seconds: 2))

            // The same stall straight after a baseline: the movement is an anchor only.
            let afterBaseline = Counter(stalls: false)
            #expect(afterBaseline.step(studioSample(cpu: 0, gpu: 0)) == .holding)
            #expect(afterBaseline.step(studioSample(cpu: 3_000, gpu: 0)) == .holding)
            #expect(afterBaseline.stalls)
        }

        @Test
        func testANegativeDeltaOrAnUnusableIntervalIsInvalidAndNoChannelMeansNoHolding() throws {
            let counter = Counter(stalls: true)
            #expect(counter.step(studioSample(cpu: -5, gpu: 0)) == .invalid)
            #expect(counter.step(studioSample(cpu: 5, gpu: -1)) == .invalid)
            #expect(counter.step(studioSample(cpu: 5, gpu: 0), seconds: 0) == .invalid)
            #expect(counter.step(studioSample(cpu: 5, gpu: 0), seconds: .nan) == .invalid)
            #expect(counter.stretch == EnergyProvider.Stretch())

            // With no `CPU Energy` channel there is nothing to judge by: a reading, at once.
            let step = counter.step([channel("ANE", unit: "mJ", value: 2)])
            #expect(step == .reading(deltas: [delta("ANE", 2)], seconds: 1))
        }

        // MARK: - §5.6.3 where the counters do not move (second recon, 2026-12-22)

        /// The `Energy Model` deltas of the load arm's first second: every millijoule
        /// counter at zero with six cores busy, and the nanojoule one moving.
        private var frozenEnergy: [IOReportChannel] {
            [channel("ANE0", unit: "mJ", value: 0), channel("CPU Energy", unit: "mJ", value: 0),
             channel("DRAM0", unit: "mJ", value: 0), channel("GPU Energy", unit: "nJ", value: 187_658_304),
             channel("GPU0", unit: "mJ", value: 0)]
        }

        private func reading(_ group: String, _ channels: [IOReportChannel],
                             seconds: Double = StudioPower.loadSeconds) -> EnergyProvider.HistogramReading {
            EnergyProvider.HistogramReading(group: group, channels: channels, seconds: seconds)
        }

        @Test
        func testAFrozenCounterIsAnsweredFromTheHistograms() throws {
            let composed = try #require(EnergyProvider.composeFrozen(
                energy: frozenEnergy, seconds: StudioPower.loadSeconds,
                histograms: [reading("PMP0", StudioPower.loadHistograms)]
            ))
            // Six cluster histograms summed; the two graphics ones are not the processor's.
            let processor = try #require(composed.cpuWatts)
            #expect(abs(processor - 19.4656) < 0.0001)
            let graphics = try #require(composed.gpuWatts)
            let counted: Double = 187_658_304e-9 / StudioPower.loadSeconds
            #expect(abs(graphics - counted) < 1e-12)
            let sum: Double = processor + graphics
            #expect(abs(composed.watts - sum) < 1e-12)
            #expect(composed.contributingChannels == ["GPU Energy"])
            #expect(composed.cpuEstimateSource == "PMP0 Energy: MACC0, MACC0 SRAM, MACC1, MACC1 SRAM, PACC, PACC SRAM")

            // A counter that stands still cannot be told from a part that is idle.
            #expect(composed.aneWatts == nil)
            #expect(composed.dramWatts == nil)
            #expect(composed.aneUnavailableReason == EnergyProvider.frozenNeuralReason)
            #expect(composed.aneChannelName == "ANE0")
        }

        @Test
        func testAtRestTheSameRuleReadsUnderAWatt() throws {
            var energy = frozenEnergy
            energy[3] = channel("GPU Energy", unit: "nJ", value: 184_373_030)
            let composed = try #require(EnergyProvider.composeFrozen(
                energy: energy, seconds: StudioPower.restSeconds,
                histograms: [reading("PMP0", StudioPower.restHistograms, seconds: StudioPower.restSeconds)]
            ))
            let processor = try #require(composed.cpuWatts)
            #expect(abs(processor - 0.8358) < 0.0001)
            let graphics = try #require(composed.gpuWatts)
            #expect(abs(graphics - 0.1808) < 0.0001)
        }

        @Test
        func testNoEstimateWithoutAReadingToRestOn() throws {
            let seconds = StudioPower.loadSeconds
            // No histograms at all, and a group with only the graphics ones.
            #expect(EnergyProvider.composeFrozen(energy: frozenEnergy, seconds: seconds, histograms: []) == nil)
            let graphicsOnly = Array(StudioPower.loadHistograms.prefix(2))
            #expect(EnergyProvider.composeFrozen(energy: frozenEnergy, seconds: seconds,
                                                 histograms: [reading("PMP0", graphicsOnly)]) == nil)

            // Every cluster histogram empty: the processor was on, so this is not 0 W.
            let empty = ["MACC0", "MACC1", "PACC"].map { StudioPower.histogram($0, step: 2, [:]) }
            #expect(EnergyProvider.composeFrozen(energy: frozenEnergy, seconds: seconds,
                                                 histograms: [reading("PMP0", empty)]) == nil)

            // One histogram past the cadence voids the sum; it is not left out of it.
            let over = StudioPower.loadHistograms + [StudioPower.histogram("EACC0", step: 2, [8: 9_000])]
            #expect(EnergyProvider.composeFrozen(energy: frozenEnergy, seconds: seconds,
                                                 histograms: [reading("PMP0", over)]) == nil)

            #expect(EnergyProvider.composeFrozen(energy: frozenEnergy, seconds: 0,
                                                 histograms: [reading("PMP0", StudioPower.loadHistograms)]) == nil)
        }

        @Test
        func testTheBareGroupIsReadInPlaceOfTheDiesAndTheDiesAreSummed() throws {
            let seconds = StudioPower.loadSeconds
            let one = [StudioPower.histogram("PACC", step: 2, [8: 4000])]
            let single = try #require(EnergyProvider.composeFrozen(
                energy: frozenEnergy, seconds: seconds, histograms: [reading("PMP0", one)]
            )?.cpuWatts)

            // Two dies with no bare group: both count.
            let dies = try #require(EnergyProvider.composeFrozen(
                energy: frozenEnergy, seconds: seconds, histograms: [reading("PMP1", one), reading("PMP0", one)]
            ))
            let both = try #require(dies.cpuWatts)
            let twice: Double = 2 * single
            #expect(abs(both - twice) < 1e-9)
            #expect(dies.cpuEstimateSource == "PMP0 Energy: PACC; PMP1 Energy: PACC")

            // The bare group carries the clusters: the dies are not added to it.
            let whole = try #require(EnergyProvider.composeFrozen(
                energy: frozenEnergy, seconds: seconds, histograms: [reading("PMP0", one), reading("PMP", one)]
            ))
            let bare = try #require(whole.cpuWatts)
            #expect(abs(bare - single) < 1e-9)
            #expect(whole.cpuEstimateSource == "PMP Energy: PACC")
        }

        @Test
        func testAGraphicsCounterThatMovedIsReadBeforeTheNanojouleOne() throws {
            var energy = frozenEnergy
            energy[4] = channel("GPU0", unit: "mJ", value: 2_000)
            let composed = try #require(EnergyProvider.composeFrozen(
                energy: energy, seconds: 2, histograms: [reading("PMP0", StudioPower.loadHistograms, seconds: 2)]
            ))
            #expect(composed.gpuWatts == 1)
            #expect(composed.contributingChannels == ["GPU0"])

            // Neither graphics channel present: the processor estimate stands alone.
            let alone = try #require(EnergyProvider.composeFrozen(
                energy: [channel("CPU Energy", unit: "mJ", value: 0)], seconds: 2,
                histograms: [reading("PMP0", StudioPower.loadHistograms, seconds: 2)]
            ))
            #expect(alone.gpuWatts == nil)
            #expect(alone.contributingChannels.isEmpty)
            #expect(alone.watts == alone.cpuWatts)
        }

        @Test
        func testAnEstimatedSampleSaysSoAndACountedOneDoesNot() throws {
            let estimated = EnergySample(watts: 19.6, cpuWatts: 19.4, gpuWatts: 0.2, aneWatts: nil,
                                         contributingChannels: ["GPU Energy"],
                                         cpuEstimateSource: "PMP0 Energy: PACC")
            let json = String(decoding: try JSONEncoder().encode(estimated), as: UTF8.self)
            #expect(json.contains("\"cpuEstimateSource\":\"PMP0 Energy: PACC\""))

            let counted = EnergySample(watts: 8.4, cpuWatts: 8, gpuWatts: 0.4, aneWatts: 0,
                                       contributingChannels: ["CPU Energy", "GPU", "ANE"])
            let plain = String(decoding: try JSONEncoder().encode(counted), as: UTF8.self)
            #expect(!plain.contains("cpuEstimateSource"))
            // A sample recorded before the field existed still decodes.
            let decoded = try JSONDecoder().decode(EnergySample.self, from: Data(plain.utf8))
            #expect(decoded == counted)
        }

        // MARK: - Live provider

        @Test
        func testFirstSampleWarms() throws {
            var provider = EnergyProvider()
            guard case .warming = provider.sample() else {
                Issue.record(Comment(rawValue: "first sample of a delta provider must be .warming (§5.0.3)")); return
            }
        }
    }
}
