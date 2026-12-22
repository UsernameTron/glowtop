import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// The phase-02 additions to §5.2. Total, page size, the sum check and pressure bounds are
    /// already covered by `MemoryProviderTests` in `CoreTypesTests.swift` and are not repeated.
    ///
    /// Memory is an absolute gauge, not a delta, so §13.5's items 3 and 4 do not apply — it never
    /// warms and has no baseline to divide by.
    final class MemoryCompositionTests {
        /// §4.5's timeline stacks Wired, Active, Compressed and Cached/inactive as four separate
        /// bands. Before phase-02 the payload exposed only the lumped `reclaimable`, so the
        /// fourth band could not be drawn at all, and `external_page_count` — named in §5.2.2's
        /// list of eight fields — was never read.
        @Test
        func testTheFourChartSeriesAreIndividuallyAddressable() throws {
            var provider = MemoryProvider()
            let sample = try #require(provider.sample().payload)
            #expect(sample.wired > 0)
            #expect(sample.active > 0)
            #expect(sample.compressed > 0)
            #expect(sample.inactive > 0)
            #expect(sample.cached > 0, Comment(rawValue: "external_page_count, §5.2.2's cached figure"))
        }

        /// §5.2.3 defines reclaimable as exactly these two terms, so the aggregate and its parts
        /// cannot drift apart once both are exposed. `purgeable` is not one of them: it is an
        /// overlay on the active/inactive/speculative queues, reported in the payload and never
        /// summed.
        @Test
        func testReclaimableIsTheSumOfItsTwoParts() throws {
            var provider = MemoryProvider()
            let sample = try #require(provider.sample().payload)
            #expect(sample.reclaimable == sample.inactive + sample.speculative)
        }

        /// What made this a defect rather than a definition: summing `purgeable_count` as a fourth
        /// pool double-counts pages already on the queues, and the only headroom under `hw.memsize`
        /// is the ~0.69 GiB firmware carve-out `vm_statistics64` never reports — so `compose`
        /// refused outright whenever purgeable exceeded it. These five counts sum to exactly
        /// 3_145_728 pages (48 GiB at 16384 bytes) and purgeable rides on top of them. **This test
        /// fails on the pre-fix sum and passes after it.**
        @Test
        func testPurgeableIsAnOverlayNotAPool() throws {
            var stats = vm_statistics64()
            stats.free_count = 60_000            // free_count includes speculative pages
            stats.speculative_count = 12_000
            stats.active_count = 1_300_000
            stats.inactive_count = 1_200_000
            stats.wire_count = 300_000
            stats.compressor_page_count = 285_728
            stats.purgeable_count = 325_000      // an overlay on active/inactive/speculative

            let provider = MemoryProvider(total: 3_145_728 * 16384, pageSize: 16384)
            let sample = try #require(provider.compose(stats), Comment(rawValue: "purgeable is an overlay on the queues; summing it as a pool exceeds total"))
            #expect(sample.reclaimable == sample.inactive + sample.speculative)
            #expect(sample.resident + sample.reclaimable + sample.free <= sample.total)
            #expect(sample.purgeable == 325_000 * 16384, Comment(rawValue: "still reported, just not summed"))
        }

        /// §5.2.3 defines resident as exactly these three terms.
        @Test
        func testResidentIsTheSumOfItsThreeParts() throws {
            var provider = MemoryProvider()
            let sample = try #require(provider.sample().payload)
            #expect(sample.resident == sample.active + sample.wired + sample.compressed)
        }

        @Test
        func testCompositionUsesInjectedPressureAndSwapWithoutLiveSideEffects() throws {
            var stats = vm_statistics64()
            stats.active_count = 10
            let provider = MemoryProvider(total: 100 * 16384, pageSize: 16384)
            let missing = try #require(provider.compose(stats))
            #expect(missing.pressureLevel == nil)
            #expect(missing.swapUsed == nil)
            let zero = try #require(provider.compose(stats, swapUsed: 0))
            #expect(zero.swapUsed == 0)
            let warning = try #require(provider.compose(stats, pressureLevel: 2, swapUsed: 123))
            #expect(warning.pressureLevel == 2)
            #expect(warning.swapUsed == 123)
        }

        /// Memory is a gauge, so unlike CPU, disk and network it must produce a value on its very
        /// first sample rather than warming.
        @Test
        func testFirstSampleIsAValueNotWarming() throws {
            var provider = MemoryProvider()
            guard case .value = provider.sample() else {
                Issue.record(Comment(rawValue: "memory is absolute, not a delta — it must not warm")); return
            }
        }
    }
}
