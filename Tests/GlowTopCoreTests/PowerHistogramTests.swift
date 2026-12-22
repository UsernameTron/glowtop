import Foundation
import Testing
@testable import GlowTopCore

/// The second reference machine's own histograms, from the recon of 2026-12-22
/// (`docs/measurements/2026-12-22-recon-021901.md`, `Power sources, raw`).
enum StudioPower {
    /// One second of the load arm, six busy loops on the super cores.
    static let loadSeconds = 1.017817083
    /// One second of the rest arm.
    static let restSeconds = 1.019667417

    /// A histogram's 32 states as that machine labels them: `   2W` up to `  64W` for a
    /// cluster, ` 0.250W` up to ` 8.000W` for its SRAM rail, `   4W` up to ` 128W` for
    /// graphics. `counts` gives the readings by bin index; every other bin is empty.
    static func states(step: Double, _ counts: [Int: UInt64]) -> [(name: String, residency: UInt64)] {
        (0..<32).map { index in
            let watts = step * Double(index + 1)
            let name = step < 1 ? String(format: " %.3fW", watts) : String(format: "%4ldW", Int(watts))
            return (name: name, residency: counts[index] ?? 0)
        }
    }

    static func histogram(_ name: String, step: Double, _ counts: [Int: UInt64]) -> IOReportChannel {
        IOReportChannel(group: "PMP0", subGroup: "Energy", name: name, unit: "events",
                        states: states(step: step, counts), value: 0)
    }

    /// All eight channels of the load arm's first second, the two graphics ones included.
    static let loadHistograms: [IOReportChannel] = [
        histogram("AGX", step: 4, [0: 176, 1: 98]),
        histogram("AGX AFR", step: 2, [0: 274]),
        histogram("MACC0", step: 2, [0: 902, 1: 8]),
        histogram("MACC0 SRAM", step: 0.25, [0: 902, 1: 8]),
        histogram("MACC1", step: 2, [0: 2812, 1: 140]),
        histogram("MACC1 SRAM", step: 0.25, [0: 2502, 1: 395, 2: 54]),
        histogram("PACC", step: 2, [5: 1, 6: 145, 7: 268, 8: 4064, 9: 4]),
        histogram("PACC SRAM", step: 0.25, [4: 1, 5: 263, 6: 4214, 7: 4])
    ]

    /// The rest arm's first second. The performance cluster that was off has no readings.
    static let restHistograms: [IOReportChannel] = [
        histogram("AGX", step: 4, [0: 191, 1: 94]),
        histogram("AGX AFR", step: 2, [0: 285]),
        histogram("MACC0", step: 2, [:]),
        histogram("MACC0 SRAM", step: 0.25, [:]),
        histogram("MACC1", step: 2, [0: 2664, 1: 103]),
        histogram("MACC1 SRAM", step: 0.25, [0: 2304, 1: 437, 2: 26]),
        histogram("PACC", step: 2, [0: 225, 2: 1, 3: 6]),
        histogram("PACC SRAM", step: 0.25, [0: 225, 1: 2, 2: 5])
    ]
}

extension GlowTopTests {
    /// SPEC.md §5.6.3's histogram arithmetic. Pure, tested from the reference machine's own
    /// readings with no hardware.
    final class PowerHistogramTests {
        @Test
        func testManagementGroupsAreNamedPMPWithOrWithoutADieNumber() throws {
            for group in ["PMP", "PMP0", "PMP1", "PMP12"] {
                #expect(PowerHistogram.isManagementGroup(group), Comment(rawValue: group))
            }
            for group in ["PMPX", "PMP0A", "PM", "Energy Model", "pmp0", ""] {
                #expect(!PowerHistogram.isManagementGroup(group), Comment(rawValue: group))
            }
        }

        /// The eight channels of that machine's `PMP0` / `Energy` subgroup: six belong to
        /// CPU clusters and two to the GPU.
        @Test
        func testClusterHistogramsAreToldFromTheGraphicsOnes() throws {
            let clusters = StudioPower.loadHistograms.map(\.name).filter { PowerHistogram.isClusterChannel(name: $0) }
            #expect(clusters == ["MACC0", "MACC0 SRAM", "MACC1", "MACC1 SRAM", "PACC", "PACC SRAM"])
            #expect(PowerHistogram.isClusterChannel(name: "EACC0"))
            for name in ["AGX", "AGX AFR", "ACC", "pACC0", "PACC0X", "PACC0 DTL", "PACC SRAM ", ""] {
                #expect(!PowerHistogram.isClusterChannel(name: name), Comment(rawValue: name))
            }
        }

        @Test
        func testBinLabelsAreWattsAsTheMachineWritesThem() throws {
            let cluster = StudioPower.states(step: 2, [:])
            let rail = StudioPower.states(step: 0.25, [:])
            #expect(cluster.first?.name == "   2W")
            #expect(cluster.last?.name == "  64W")
            #expect(rail.first?.name == " 0.250W")
            #expect(PowerHistogram.binWatts("   2W") == 2)
            #expect(PowerHistogram.binWatts("  64W") == 64)
            #expect(PowerHistogram.binWatts(" 0.250W") == 0.25)
            #expect(PowerHistogram.binWatts(" 8.000W") == 8)
            for label in ["IDLE", "V0P5", "W", "1", "-1W", "nanW", "infW", ""] {
                #expect(PowerHistogram.binWatts(label) == nil, Comment(rawValue: label))
            }
        }

        /// 72 MHz over 2^14. The load arm gave 111,999 readings in 25.4845 s.
        @Test
        func testTheCadenceIsTheOneMeasured() throws {
            let cadence: Double = PowerHistogram.samplesPerSecond
            #expect(cadence == 4394.53125)
            let measured: Double = 111_999.0 / 25.4845
            let strayed: Double = abs(measured - cadence) / cadence
            #expect(strayed < 0.001)
        }

        /// A cluster that is on for the whole second: 4482 readings, nearly all of them in
        /// the 16 to 18 W bin.
        @Test
        func testABusyClusterReadsTheMiddleOfItsBins() throws {
            let busy = StudioPower.states(step: 2, [5: 1, 6: 145, 7: 268, 8: 4064, 9: 4])
            let estimate = try #require(PowerHistogram.sampledWatts(states: busy, seconds: StudioPower.loadSeconds))
            #expect(estimate.samples == 4482)
            // 11, 13, 15, 17 and 19 W, by their counts.
            let bins: [(middle: Double, readings: Double)] = [(11, 1), (13, 145), (15, 268), (17, 4064), (19, 4)]
            var weighted: Double = 0
            for bin in bins { weighted += bin.middle * bin.readings }
            let slots: Double = PowerHistogram.samplesPerSecond * StudioPower.loadSeconds
            let byHand: Double = weighted / slots
            #expect(abs(estimate.watts - byHand) < 1e-9)
            #expect(abs(estimate.watts - 16.7858) < 0.0001)
        }

        /// A cluster that is mostly off gives few readings and little power: 232 readings in
        /// a second is about a twentieth of the cadence.
        @Test
        func testAClusterThatIsMostlyOffReadsInProportion() throws {
            let quiet = StudioPower.states(step: 2, [0: 225, 2: 1, 3: 6])
            let estimate = try #require(PowerHistogram.sampledWatts(states: quiet, seconds: StudioPower.restSeconds))
            #expect(estimate.samples == 232)
            #expect(abs(estimate.watts - 0.0607) < 0.0001)

            // The mean over the readings there were says what it drew while it was on.
            let whileOn = try #require(PowerHistogram.meanWatts(states: quiet, firstBinAsZero: false))
            #expect(whileOn > 2)

            let off = try #require(PowerHistogram.sampledWatts(states: StudioPower.states(step: 2, [:]), seconds: 1))
            #expect(off == PowerHistogram.Estimate(watts: 0, samples: 0))
        }

        /// The one check against a counter this machine still advances: graphics, over the
        /// same second. `GPU Energy` moved 184,373,030 nJ.
        @Test
        func testTheEstimateTracksTheOneLiveCounter() throws {
            let graphics = StudioPower.states(step: 4, [0: 191, 1: 94])
            let counted: Double = 184_373_030e-9 / StudioPower.restSeconds
            let estimate = try #require(PowerHistogram.sampledWatts(states: graphics, seconds: StudioPower.restSeconds))
            #expect(abs(counted - 0.1808) < 0.0001)
            #expect(abs(estimate.watts - 0.2111) < 0.0001)
            let ratio: Double = estimate.watts / counted
            #expect(ratio >= 1.0)
            #expect(ratio <= 1.25)

            // The mean with the first bin as zero, over the same second, is 14 times the counter.
            let mean = try #require(PowerHistogram.meanWatts(states: graphics, firstBinAsZero: true))
            #expect(abs(mean - 2.6386) < 0.0001)
            let meanRatio: Double = mean / counted
            #expect(meanRatio > 10)
        }

        @Test
        func testMoreReadingsThanTheCadenceAllowsIsRefused() throws {
            // 4394.5 a second, and 5 % of grace: 4614.
            #expect(PowerHistogram.sampledWatts(states: StudioPower.states(step: 2, [8: 4600]), seconds: 1) != nil)
            #expect(PowerHistogram.sampledWatts(states: StudioPower.states(step: 2, [8: 4700]), seconds: 1) == nil)
        }

        @Test
        func testNoEstimateWithoutRisingBinsOrAUsableInterval() throws {
            let busy = StudioPower.states(step: 2, [8: 100])
            #expect(PowerHistogram.sampledWatts(states: busy, seconds: 0) == nil)
            #expect(PowerHistogram.sampledWatts(states: busy, seconds: -1) == nil)
            #expect(PowerHistogram.sampledWatts(states: busy, seconds: .infinity) == nil)

            let single: [(name: String, residency: UInt64)] = [("2W", 5)]
            let falling: [(name: String, residency: UInt64)] = [("4W", 5), ("2W", 5)]
            let fromZero: [(name: String, residency: UInt64)] = [("0W", 5), ("2W", 5)]
            let notBins: [(name: String, residency: UInt64)] = [("IDLE", 5), ("V0P5", 5)]
            for states in [single, falling, fromZero, notBins] {
                #expect(PowerHistogram.sampledWatts(states: states, seconds: 1) == nil)
            }
        }

        @Test
        func testNoMeanWithoutBinsOrResidency() throws {
            let single: [(name: String, residency: UInt64)] = [("2W", 1)]
            let notBins: [(name: String, residency: UInt64)] = [("IDLE", 1), ("V0P5", 1)]
            let mixed: [(name: String, residency: UInt64)] = [("2W", 1), ("DOWN", 1)]
            #expect(PowerHistogram.meanWatts(states: single, firstBinAsZero: false) == nil)
            #expect(PowerHistogram.meanWatts(states: notBins, firstBinAsZero: false) == nil)
            #expect(PowerHistogram.meanWatts(states: mixed, firstBinAsZero: false) == nil)
            #expect(PowerHistogram.meanWatts(states: StudioPower.states(step: 2, [:]), firstBinAsZero: true) == nil)
            #expect(PowerHistogram.meanWatts(states: [], firstBinAsZero: false) == nil)
        }
    }
}
