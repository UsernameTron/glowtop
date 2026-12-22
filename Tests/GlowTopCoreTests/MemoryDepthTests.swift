import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §5.2.5 and §5.5.6 (§13.5 item 16): paging and swap rates, the compressor's
    /// ratio, and the process list ranked by footprint. All from fixtures: none of this
    /// needs a machine that is swapping.
    final class MemoryDepthTests {
        private typealias Counters = MemoryProvider.PagingCounters

        private func counters(_ pageIns: UInt64, _ pageOuts: UInt64, _ swapIns: UInt64, _ swapOuts: UInt64) -> Counters {
            Counters(pageIns: pageIns, pageOuts: pageOuts, swapIns: swapIns, swapOuts: swapOuts)
        }

        @Test
        func testRatesArePagesTimesPageSizeOverSeconds() throws {
            let activity = try #require(MemoryProvider.activity(
                previous: counters(100, 200, 300, 400), current: counters(150, 200, 310, 1400),
                seconds: 2, pageSize: 16384))
            // Pages times 16384 bytes, over 2 seconds.
            #expect(activity.pageInBytesPerSecond == 409_600)
            #expect(activity.pageOutBytesPerSecond == 0)
            #expect(activity.swapInBytesPerSecond == 81_920)
            #expect(activity.swapOutBytesPerSecond == 8_192_000)
            #expect(activity.swapBytesPerSecond == 8_273_920)
            #expect(activity.isSwapping)
        }

        @Test
        func testACounterThatWentBackwardsIsNotANegativeRate() {
            #expect(MemoryProvider.activity(previous: counters(10, 10, 10, 10), current: counters(10, 10, 9, 10),
                                            seconds: 1, pageSize: 16384) == nil)
            #expect(MemoryProvider.activity(previous: counters(1, 1, 1, 1), current: counters(2, 2, 2, 2),
                                            seconds: 0, pageSize: 16384) == nil)
        }

        @Test
        func testAFewStrayPagesAreNotSwapping() throws {
            let quiet = try #require(MemoryProvider.activity(
                previous: counters(0, 0, 0, 0), current: counters(0, 0, 1, 1), seconds: 1, pageSize: 16384))
            #expect(!quiet.isSwapping, "two pages in a second is under the quiet line")
        }

        @Test
        func testTheFirstSecondCarriesNoActivityAndTheSampleIsNotDelayed() throws {
            var provider = MemoryProvider(total: 64 << 30, pageSize: 16384)
            let start = ContinuousClock().now
            let first = provider.rollActivity(counters(0, 0, 0, 0), at: start)
            #expect(first == nil)
            // Inside the window the baseline stays where it is.
            let early = provider.rollActivity(counters(500, 0, 0, 0), at: start.advanced(by: .milliseconds(500)))
            #expect(early == nil)
            // Bound first: a mutating call cannot sit inside the expectation itself.
            let second = provider.rollActivity(counters(1000, 0, 0, 2000), at: start.advanced(by: .seconds(1)))
            let rolled = try #require(second)
            #expect(rolled.pageInBytesPerSecond == 16_384_000)
            #expect(rolled.swapOutBytesPerSecond == 32_768_000)
            // Held between rolls, so ten samples a second do not report ten different rates.
            let held = provider.rollActivity(counters(1001, 0, 0, 2000), at: start.advanced(by: .milliseconds(1500)))
            #expect(held == rolled)
            // The next window differences against the reading that closed the last one.
            let third = provider.rollActivity(counters(1000, 0, 0, 2500), at: start.advanced(by: .seconds(2)))
            let next = try #require(third)
            #expect(next.swapOutBytesPerSecond == 8_192_000)
            #expect(next.pageInBytesPerSecond == 0)
        }

        @Test
        func testAGapLongerThanOneIntervalRestartsInsteadOfAveragingAcrossIt() throws {
            var provider = MemoryProvider(total: 64 << 30, pageSize: 16384)
            let start = ContinuousClock().now
            _ = provider.rollActivity(counters(0, 0, 0, 0), at: start)
            _ = provider.rollActivity(counters(0, 0, 0, 100), at: start.advanced(by: .seconds(1)))
            // A minute asleep: the counters moved, and nobody knows when.
            let afterGap = provider.rollActivity(counters(0, 0, 0, 900_000), at: start.advanced(by: .seconds(61)))
            #expect(afterGap == nil)
            // The reading after the gap is the new baseline, and the one after that is a rate.
            let afterBaseline = provider.rollActivity(counters(0, 0, 0, 900_010), at: start.advanced(by: .seconds(62)))
            let resumed = try #require(afterBaseline)
            #expect(resumed.swapOutBytesPerSecond == 163_840)
        }

        @Test
        func testCompressorRatio() {
            #expect(MemoryProvider.compressorRatio(uncompressedPages: 3000, compressorPages: 1000) == 3)
            #expect(MemoryProvider.compressorRatio(uncompressedPages: 0, compressorPages: 0) == nil)
            #expect(MemoryProvider.compressorRatio(uncompressedPages: 10, compressorPages: 0) == nil)
            #expect(MemoryProvider.compressorRatio(uncompressedPages: 900, compressorPages: 1000) == nil,
                    "fewer pages in than the compressor occupies: the two counts were not read together")
        }

        @Test
        func testTheLiveSampleCarriesARatioThatMakesSenseOrNone() throws {
            var provider = MemoryProvider()
            let snapshot = provider.sample()
            let sample = try #require(snapshot.payload)
            if let ratio = sample.compressorRatio { #expect(ratio >= 1) }
            #expect(sample.activity == nil, "a first sample has no baseline to difference against")
        }

        // MARK: Ranking

        private func row(_ pid: Int32, resident: UInt64, footprint: UInt64?) -> ProcessRow {
            ProcessRow(pid: pid, name: "Process \(pid)", cpuPercent: nil, residentBytes: resident,
                       threadCount: 1, footprintBytes: footprint)
        }

        private func frame<T: Sendable>(_ current: T?, state: MetricState = .live) -> MetricStore.Frame<T> {
            .init(previous: nil, current: current, sampledAt: current == nil ? nil : ContinuousClock().now,
                  interval: .seconds(1), state: state)
        }

        private func memory(activity: MemoryActivity? = nil, ratio: Double? = nil) -> MemorySample {
            MemorySample(resident: 80, reclaimable: 15, free: 5, total: 100,
                         active: 40, wired: 20, compressed: 20, swapUsed: 7, pageSize: 1,
                         inactive: 10, purgeable: 0, speculative: 5, cached: 8,
                         pressureLevel: 1, activity: activity, compressorRatio: ratio)
        }

        private func sample(_ rows: [ProcessRow]) -> ProcessSample {
            ProcessSample(rows: rows, totalCount: rows.count, inspectableCount: rows.count, enumerationMilliseconds: 1)
        }

        @Test
        func testAProcessPushedOutOfRAMStillRanksByItsRealSize() {
            // The model server holds 40 units, almost all compressed or swapped: its resident
            // size is the smallest on the list and its footprint the largest.
            let rows = [row(1, resident: 2, footprint: 40), row(2, resident: 30, footprint: 31),
                        row(3, resident: 25, footprint: 20), row(4, resident: 5, footprint: 6)]
            let model = MemoryInsightsModel.project(memory: frame(memory()), processes: frame(sample(rows)))
            #expect(model.processMeasure == .footprint)
            #expect(model.largestProcesses.map(\.pid) == [1, 2, 3])
            #expect(model.largestProcesses.map(\.residentBytes) == [40, 31, 20])
            #expect(model.largestProcesses.first?.residentText == "40 B")
            #expect(model.processMeasure.note(stale: false) == "Relative memory footprint · not additive")
            #expect(model.processMeasure.spokenName == "memory footprint")
        }

        @Test
        func testFootprintAndResidentAreNeverMixedInOneList() {
            // One readable footprint: the list is that one row, not a footprint ranked against
            // its neighbours' resident sizes.
            let mixed = [row(1, resident: 90, footprint: nil), row(2, resident: 10, footprint: 12)]
            let ranking = MemoryInsightsModel.rankedByMemory(mixed)
            #expect(ranking.measure == .footprint)
            #expect(ranking.rows.map(\.pid) == [2])

            let none = [row(1, resident: 90, footprint: nil), row(2, resident: 10, footprint: nil)]
            let fallback = MemoryInsightsModel.rankedByMemory(none)
            #expect(fallback.measure == .resident)
            #expect(fallback.rows.map(\.pid) == [1, 2])
            #expect(MemoryMeasure.resident.note(stale: false) == "Relative resident memory · not additive")
            #expect(MemoryMeasure.resident.note(stale: true) == "Last RSS reading · not additive")
        }

        @Test
        func testMemoryBytesPrefersTheFootprint() {
            #expect(row(1, resident: 5, footprint: 9).memoryBytes == 9)
            #expect(row(1, resident: 5, footprint: nil).memoryBytes == 5)
        }

        @Test
        func testTheSwapCaptionCarriesTheRateOnlyWhileSwapping() {
            let busy = MemoryActivity(pageInBytesPerSecond: 0, pageOutBytesPerSecond: 0,
                                      swapInBytesPerSecond: 1_048_576, swapOutBytesPerSecond: 12_582_912)
            let quiet = MemoryActivity(pageInBytesPerSecond: 5_000_000, pageOutBytesPerSecond: 0,
                                       swapInBytesPerSecond: 0, swapOutBytesPerSecond: 100)
            let empty = sample([])
            #expect(MemoryInsightsModel.project(memory: frame(memory(activity: busy)), processes: frame(empty)).swapLabel
                    == "Swap · 13 MB/s")
            #expect(MemoryInsightsModel.project(memory: frame(memory(activity: quiet)), processes: frame(empty)).swapLabel
                    == "Swap", "paging from files is not swap, and a hundred bytes a second is not activity")
            #expect(MemoryInsightsModel.project(memory: frame(memory()), processes: frame(empty)).swapLabel == "Swap")
        }

        @Test
        func testDepthLinesNameWhatTheyMeasureAndTheFiveLargest() {
            let activity = MemoryActivity(pageInBytesPerSecond: 2048, pageOutBytesPerSecond: 0,
                                          swapInBytesPerSecond: 0, swapOutBytesPerSecond: 3_145_728)
            let rows = (1...7).map { row(Int32($0), resident: 1, footprint: UInt64($0) * 1024) }
            let lines = MemoryInsightsModel.depthLines(memory: memory(activity: activity, ratio: 2.84),
                                                       processes: sample(rows))
            let text = lines.joined(separator: "\n\n")
            #expect(text.contains("Wired: 20 B."))
            #expect(text.contains("holding about 2.8 times the memory it occupies"))
            #expect(text.contains("Swap activity: 3 MB/s out, 0 B/s in. Paging: 0 B/s out, 2 KB/s in."))
            #expect(text.contains("Largest by memory footprint"))
            #expect(text.contains("1. Process 7 7 KB"))
            #expect(text.contains("5. Process 3 3 KB"))
            #expect(!text.contains("Process 2 "), "five, not seven")
            #expect(text.contains("not additive"))

            let waiting = MemoryInsightsModel.depthLines(memory: memory(), processes: nil).joined(separator: "\n")
            #expect(waiting.contains("waiting for a second reading"))
            #expect(!waiting.contains("Largest by"))
            #expect(MemoryInsightsModel.depthLines(memory: nil, processes: nil).isEmpty)
        }
    }
}
