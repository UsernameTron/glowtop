import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// Deterministic simulations of OS pressure states; these do not induce pressure on the Mac.
    final class MemoryInterpretationTests {
        private func sample(_ pressure: Int?, allocated: UInt64 = 95, reason: String? = nil) -> MemorySample {
            MemorySample(resident: allocated, reclaimable: 3, free: 2, total: 100,
                         active: allocated, wired: 0, compressed: 0, swapUsed: 80, pageSize: 1,
                         inactive: 3, purgeable: 0, speculative: 0, cached: 3,
                         pressureLevel: pressure, pressureUnavailableReason: reason)
        }

        @Test
        func testSubstantialAllocationAndExistingSwapWithNormalPressureAreComfortable() throws {
            let reading = MemoryInterpretation(sample: sample(1), frameState: .live)
            #expect(reading.state == .comfortable)
            #expect(reading.headline == "Memory is comfortable")
            #expect(reading.verdict.colorToken == reading.colorToken)
            #expect(reading.suggestion == "")
        }

        @Test
        func testRecognizedWarningAndCriticalShareTextColorAndProportionateGuidance() throws {
            let warning = MemoryInterpretation(sample: sample(2), frameState: .live)
            let critical = MemoryInterpretation(sample: sample(4), frameState: .live)
            #expect(warning.headline == "Memory is under pressure")
            #expect(warning.verdict.colorToken == "warning")
            #expect(warning.suggestion.contains("If your Mac feels slow"))
            #expect(critical.headline == "Memory pressure is high")
            #expect(critical.verdict.colorToken == "critical")
            #expect(critical.suggestion.contains("may help"))
        }

        @Test
        func testMissingAndUnknownPressureNeverBecomeHealthyFromAllocation() throws {
            for raw in [nil, 0, 3, 8, -1] as [Int?] {
                for allocated in [UInt64(0), 95] {
                    let reading = MemoryInterpretation(sample: sample(raw, allocated: allocated), frameState: .live)
                    #expect(reading.state == .unknown)
                    #expect(!(reading.state.isKnown))
                    #expect(reading.colorToken == "textDisabled")
                }
            }
        }

        @Test
        func testRetainedValuesDoNotOverrideMissingStaleOrPermissionStates() throws {
            let payload = sample(1)
            #expect(MemoryInterpretation(sample: payload, frameState: .stalled).state == .stale)
            #expect(MemoryInterpretation(sample: payload, frameState: .warming).state == .warming)
            let denied = MemoryInterpretation(sample: payload, frameState: .unavailable(reason: "permission denied"))
            #expect(denied.state == .unavailable)
            #expect(denied.badge == "Permission denied")
            #expect(denied.explanation.contains("permission denied"))
        }

        @Test
        func testTransitionRecoveryAndHistoricalColorsUseEachRecordedState() throws {
            let now = ContinuousClock().now
            let values: [Int?] = [1, 2, 4, 1, nil]
            let observations: [TimestampedObservation<MemorySample>] = values.enumerated().map {
                .init(observedAt: now.advanced(by: .seconds($0.offset)), value: sample($0.element), state: .live)
            }
            let history = MemoryInterpretation.history(observations)
            #expect(history.map(\.state) == [.comfortable, .warning, .critical, .comfortable, .unknown])
            #expect(history.map(\.colorToken) == ["textSecondary", "warning", "critical", "textSecondary", "textDisabled"])
            let recovered = MemoryInterpretation.history(observations + [
                .init(observedAt: now.advanced(by: .seconds(5)), value: sample(1), state: .live)
            ])
            #expect(Array(recovered.prefix(history.count)) == history)
        }

        @Test
        func testHistoricalMissingSampleIsAGapNotNormalPressure() throws {
            let point = TimestampedObservation<MemorySample>(observedAt: ContinuousClock().now,
                                                            value: nil, state: .unavailable(reason: "unsupported"))
            #expect(MemoryInterpretation.history([point]).first?.state == .unavailable)
        }

        @Test
        func testSystemInfoUsesTheSamePressureAndFreshnessInterpretation() throws {
            var reader = SystemInfoReader()
            for (raw, state) in [(1, MetricState.live), (2, .live), (4, .live), (1, .stalled)] {
                let payload = sample(raw)
                let expected = MemoryInterpretation(sample: payload, frameState: state)
                let rows = reader.liveRows(memory: payload, health: [], frameRate: nil, memoryState: state)
                let actual = rows.memoryAndStorage.first { $0.label == "Memory pressure" }
                #expect(actual?.value == expected.headline)
                #expect(actual?.colorToken == expected.colorToken)
            }
        }

        @Test
        func testTimeWindowExcludesOldActivityAndUsesElapsedIntervals() throws {
            let now = ContinuousClock().now
            let observations: [TimestampedObservation<Double>] = [
                .init(observedAt: now.advanced(by: .seconds(-20)), value: 1, state: .live),
                .init(observedAt: now.advanced(by: .seconds(-5)), value: 0.4, state: .live),
                .init(observedAt: now, value: 0.2, state: .live)
            ]
            #expect(abs((try #require(ActivityWindow.mean(observations, endingAt: now, interval: .seconds(5)))) - (0.3)) <= (0.0001))
        }

        @Test
        func testMissingActivityDoesNotBecomeZeroOrExtendEarlierBusyWork() throws {
            let now = ContinuousClock().now
            let observations: [TimestampedObservation<Double>] = [
                .init(observedAt: now.advanced(by: .seconds(-20)), value: 1, state: .live),
                .init(observedAt: now.advanced(by: .seconds(-1)), value: nil, state: .unavailable(reason: "unreadable"))
            ]
            #expect(ActivityWindow.mean(observations, endingAt: now, interval: .seconds(1)) == nil)
        }
    }
}
