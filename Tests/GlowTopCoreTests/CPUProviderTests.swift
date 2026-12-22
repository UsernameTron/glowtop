import Darwin
import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §13.5 items 1-3.
    final class CPUProviderTests {
        /// [user, system, idle, nice] in CPU_STATE_* order.
        private func core(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32 = 0) -> [UInt32] {
            var states = [UInt32](repeating: 0, count: Int(CPU_STATE_MAX))
            states[Int(CPU_STATE_USER)] = user
            states[Int(CPU_STATE_SYSTEM)] = system
            states[Int(CPU_STATE_IDLE)] = idle
            states[Int(CPU_STATE_NICE)] = nice
            return states
        }

        @Test
        func testAllIdleReadsZero() throws {
            let before = [core(user: 100, system: 50, idle: 1000)]
            let after = [core(user: 100, system: 50, idle: 1100)]

            let delta = CPUProvider.utilization(previous: before, current: after)

            #expect(delta?.perCore == [0.0])
            #expect(abs((delta?.total ?? -1) - (0.0)) <= (0.0001))
        }

        @Test
        func testFullyBusyReadsOne() throws {
            let before = [core(user: 100, system: 50, idle: 1000)]
            let after = [core(user: 200, system: 50, idle: 1000)]

            let delta = CPUProvider.utilization(previous: before, current: after)

            #expect(delta?.perCore == [1.0])
            #expect(abs((delta?.total ?? -1) - (1.0)) <= (0.0001))
        }

        @Test
        func testThirtySeventyUserIdleSplit() throws {
            let before = [core(user: 0, system: 0, idle: 0)]
            let after = [core(user: 30, system: 0, idle: 70)]

            let delta = CPUProvider.utilization(previous: before, current: after)

            #expect(abs((delta?.perCore.first ?? -1) - (0.30)) <= (0.0001))
            #expect(abs((delta?.user ?? -1) - (0.30)) <= (0.0001))
            #expect(abs((delta?.idle ?? -1) - (0.70)) <= (0.0001))
        }

        /// SPEC.md §5.1.2: the aggregate is tick-weighted, not the mean of the per-core
        /// figures. A busy core that accumulated more ticks must pull the total toward it.
        @Test
        func testAggregateIsTickWeightedNotTheMeanOfPerCore() throws {
            let before = [core(user: 0, system: 0, idle: 0), core(user: 0, system: 0, idle: 0)]
            // Core 0: 100 busy of 100 ticks. Core 1: 0 busy of 900 ticks.
            let after = [core(user: 100, system: 0, idle: 0), core(user: 0, system: 0, idle: 900)]

            let delta = CPUProvider.utilization(previous: before, current: after)

            #expect(delta?.perCore ?? [] == [1.0, 0.0])
            // Mean of perCore would be 0.5; the tick-weighted figure is 100/1000.
            #expect(abs((delta?.total ?? -1) - (0.10)) <= (0.0001))
        }

        /// SPEC.md §5.0.4: a decreasing unsigned counter is a wrap, not negative work.
        @Test
        func testWrappedCounterIsRejected() throws {
            let before = [core(user: 4_294_967_200, system: 0, idle: 0)]
            let after = [core(user: 40, system: 0, idle: 100)]

            #expect(CPUProvider.utilization(previous: before, current: after) == nil)
        }

        @Test
        func testZeroLengthIntervalIsRejected() throws {
            let ticks = [core(user: 100, system: 50, idle: 1000)]

            #expect(CPUProvider.utilization(previous: ticks, current: ticks) == nil)
        }

        @Test
        func testCoreCountChangeIsRejected() throws {
            let before = [core(user: 0, system: 0, idle: 0)]
            let after = [core(user: 10, system: 0, idle: 90), core(user: 10, system: 0, idle: 90)]

            #expect(CPUProvider.utilization(previous: before, current: after) == nil)
        }

        @Test
        func testSharesSumToOne() throws {
            let before = [core(user: 0, system: 0, idle: 0, nice: 0)]
            let after = [core(user: 25, system: 15, idle: 55, nice: 5)]

            let delta = CPUProvider.utilization(previous: before, current: after)
            let sum = (delta?.user ?? 0) + (delta?.system ?? 0) + (delta?.idle ?? 0) + (delta?.nice ?? 0)

            #expect(abs((sum) - (1.0)) <= (0.001))
        }

        /// SPEC.md §5.1.5: perCore length must equal hw.logicalcpu exactly.
        @Test
        func testCoreCountMatchesSysctl() throws {
            let expected = try #require(Sysctl.integer("hw.logicalcpu"))
            var provider = CPUProvider()

            _ = provider.sample()          // establishes the delta baseline
            Thread.sleep(forTimeInterval: 0.15)
            let snapshot = provider.sample()

            let sample = try #require(snapshot.payload, Comment(rawValue: "second sample should produce a value"))
            #expect(sample.perCore.count == expected)
            #expect(sample.logicalCount == expected)
            #expect(sample.performanceCores + sample.efficiencyCores == expected)
        }

        /// SPEC.md §5.0.3: below 50 ms the tick delta approaches zero; the provider must not
        /// divide by a near-zero denominator.
        @Test
        func testSampleTakenTooSoonDoesNotProduceNonsense() throws {
            var provider = CPUProvider()
            _ = provider.sample()
            Thread.sleep(forTimeInterval: 0.15)
            _ = provider.sample()

            let immediate = provider.sample()   // no sleep: well under 50 ms

            if let sample = immediate.payload {
                #expect(sample.total >= 0)
                #expect(sample.total <= 1)
                for value in sample.perCore {
                    #expect(value >= 0)
                    #expect(value <= 1)
                }
            }
        }

        @Test
        func testFirstSampleIsWarming() throws {
            var provider = CPUProvider()

            guard case .warming = provider.sample() else {
                Issue.record(Comment(rawValue: "first sample must be .warming — it only establishes a baseline")); return
            }
        }

        @Test
        func testLiveSampleStaysInRange() throws {
            var provider = CPUProvider()
            _ = provider.sample()
            Thread.sleep(forTimeInterval: 0.15)

            let sample = try #require(provider.sample().payload)

            #expect(sample.total >= 0)
            #expect(sample.total <= 1)
            #expect(!(sample.perCore.contains { $0 < 0 || $0 > 1 }))
        }
    }
}
