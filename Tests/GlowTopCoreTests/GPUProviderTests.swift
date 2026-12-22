import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §5.6.1, §5.6.2, §5.6.5. The idle-share arithmetic and the idle-state matching rule
    /// are static pure functions, so they are tested from fixture arrays with no GPU.
    final class GPUProviderTests {
        @Test
        func testUtilizationIsOneMinusIdleShare() throws {
            let result = try #require(GPUProvider.utilization(idleResidencyDelta: 40, totalResidencyDelta: 100))
            #expect(abs((result.value) - (0.6)) <= (0.0001))
            #expect(result.uncertain == false)
        }

        @Test
        func testZeroTotalResidencyReturnsNil() throws {
            #expect(GPUProvider.utilization(idleResidencyDelta: 0, totalResidencyDelta: 0) == nil)
        }

        @Test
        func testNegativeResidencyDeltaReturnsNil() throws {
            #expect(GPUProvider.utilization(idleResidencyDelta: -5, totalResidencyDelta: 100) == nil)
            #expect(GPUProvider.utilization(idleResidencyDelta: 5, totalResidencyDelta: -100) == nil)
        }

        /// §5.6.5: a result outside 0...1 is clamped, not rejected, and marked `uncertain`.
        @Test
        func testOutOfRangeClampsAndMarksUncertain() throws {
            // Idle residency exceeding total is impossible on real hardware but must not crash
            // or produce a value outside 0...1.
            let result = GPUProvider.utilization(idleResidencyDelta: 150, totalResidencyDelta: 100)
            #expect(result?.value == 0)
            #expect(result?.uncertain == true)
        }

        /// §5.6.2: the idle state is matched by name, never assumed to be index 0 -- this Mac's
        /// own `GPU Performance States` channel puts it there (`OFF`), but a hardcoded index reads
        /// wrong the moment an SoC's table starts with an active state.
        @Test
        func testIdleStateMatchedByNameNotIndex() throws {
            let states: [(name: String, residency: UInt64)] = [
                ("P1", 10), ("P2", 20), ("IDLE", 70),
            ]
            let result = try #require(GPUProvider.gpuUtilization(states: states))
            #expect(result.idleStateName == "IDLE")
            #expect(abs((result.value) - (0.3)) <= (0.0001))
        }

        @Test
        func testFallsBackToIndexZeroWhenNoNameMatches() throws {
            #expect(GPUProvider.idleStateIndex(names: ["P1", "P2", "P3"]) == 0)
        }

        // MARK: - Live provider

        @Test
        func testFirstSampleWarms() throws {
            var provider = GPUProvider()
            guard case .warming = provider.sample() else {
                Issue.record(Comment(rawValue: "first sample of a delta provider must be .warming (§5.0.3)")); return
            }
        }
    }
}
