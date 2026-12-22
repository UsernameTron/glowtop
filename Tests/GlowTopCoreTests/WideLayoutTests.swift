import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §3.1: the window's size on a first launch, from the screen it opens on.
    final class WindowSizingTests {
        private func frame(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> PlotRect? {
            WindowSizing.firstLaunchFrame(visibleFrame: PlotRect(x: x, y: y, width: width, height: height))
        }

        @Test
        func testA5KDisplayOpensWideEnoughForTheWideSummary() throws {
            let opened = try #require(frame(0, 0, 2560, 1415))
            #expect(opened == PlotRect(x: 256, y: 71, width: 2048, height: 1273))
        }

        @Test
        func testA6KDisplayStopsAtTheHeightCap() throws {
            let opened = try #require(frame(0, 0, 3008, 1667))
            #expect(opened == PlotRect(x: 301, y: 83, width: 2406, height: 1500))
        }

        @Test
        func testALaptopPanelKeepsTheDefaultSize() throws {
            let opened = try #require(frame(0, 0, 1512, 944))
            #expect(opened == PlotRect(x: 36, y: 22, width: 1440, height: 900))
        }

        @Test
        func testAScreenSmallerThanTheDefaultIsNeverOverfilled() throws {
            let opened = try #require(frame(0, 0, 1280, 775))
            #expect(opened == PlotRect(x: 0, y: 0, width: 1280, height: 775))
        }

        @Test
        func testASecondDisplayKeepsItsOwnOrigin() throws {
            let opened = try #require(frame(2560, -200, 1920, 1055))
            #expect(opened == PlotRect(x: 2752, y: -147, width: 1536, height: 949))
        }

        @Test
        func testAVeryLargeDisplayStopsAtBothCaps() throws {
            let opened = try #require(frame(0, 0, 5120, 2855))
            #expect(opened == PlotRect(x: 1280, y: 677, width: 2560, height: 1500))
        }

        @Test
        func testAnUnusableScreenFrameGivesNoFrame() {
            #expect(frame(0, 0, 0, 900) == nil)
            #expect(frame(0, 0, 1440, -1) == nil)
            #expect(frame(0, 0, Double.nan, 900) == nil)
            #expect(frame(0, 0, Double.infinity, 900) == nil)
            #expect(frame(Double.nan, 0, 1440, 900) == nil)
        }
    }

    /// SPEC.md §4.3.2: the per-core strip's marks, clustered.
    final class CoreStripLayoutTests {
        @Test
        func testEighteenCoresReadAsThreeSetsOfSix() {
            let strip = CoreStripLayout.make(width: 470, groupSizes: [6, 6, 6])
            #expect(strip.cellWidth == 23)
            let expected: [Double] = [0, 25, 50, 75, 100, 125,
                                      161, 186, 211, 236, 261, 286,
                                      322, 347, 372, 397, 422, 447]
            #expect(strip.offsets == expected)
            // The last mark ends exactly at the strip's right edge.
            #expect(expected[17] + strip.cellWidth == 470)
        }

        @Test
        func testTenAndFourKeepOneWideGapBetweenThem() {
            let strip = CoreStripLayout.make(width: 470, groupSizes: [10, 4])
            #expect(strip.cellWidth == 31)
            let expected: [Double] = [0, 33, 66, 99, 132, 165, 198, 231, 264, 297,
                                      340, 373, 406, 439]
            #expect(strip.offsets == expected)
            #expect(expected[13] + strip.cellWidth == 470)
        }

        @Test
        func testOneClusterSpreadsTheSpareWidthBetweenItsMarks() {
            let strip = CoreStripLayout.make(width: 100, groupSizes: [8])
            #expect(strip.cellWidth == 10.5)
            #expect(strip.offsets.count == 8)
            #expect(strip.offsets[0] == 0)
            let end = strip.offsets[7] + strip.cellWidth
            #expect(abs(end - 100) < 0.000001)
            for (earlier, later) in zip(strip.offsets, strip.offsets.dropFirst()) {
                let gap = later - earlier - strip.cellWidth
                #expect(gap >= CoreStripLayout.cellGap)
                #expect(gap < CoreStripLayout.groupGap, "one cluster has no wide gap")
            }
        }

        @Test
        func testMoreCoresThanTheWidthHoldsGivesUpTheClusterGaps() {
            let strip = CoreStripLayout.make(width: 470, groupSizes: [16, 16, 16, 16])
            #expect(strip.cellWidth == 5.375)
            #expect(strip.offsets.count == 64)
            #expect(strip.offsets[1] == 7.375)
            #expect(strip.offsets[16] == 118, "no wider gap where the second cluster starts")
            #expect(strip.offsets[63] + strip.cellWidth == 470)
        }

        @Test
        func testTheMarkWidthMovesInHalfPointSteps() {
            // A window dragged a little wider keeps the same marks; the clusters move apart.
            let narrow = CoreStripLayout.make(width: 470, groupSizes: [6, 6, 6])
            let wider = CoreStripLayout.make(width: 472, groupSizes: [6, 6, 6])
            #expect(narrow.cellWidth == wider.cellWidth)
            #expect(wider.offsets[6] == 162)
            #expect(wider.offsets[17] + wider.cellWidth == 472)
            // Two points more and the marks are half a point wider.
            let next = CoreStripLayout.make(width: 474, groupSizes: [6, 6, 6])
            #expect(next.cellWidth == 23.5)
            let widest = CoreStripLayout.make(width: 1520, groupSizes: [6, 6, 6])
            #expect(widest.cellWidth == 81.5)
        }

        @Test
        func testNothingToDrawGivesAnEmptyStrip() {
            #expect(CoreStripLayout.make(width: 470, groupSizes: []) == CoreStripLayout(cellWidth: 0, offsets: []))
            #expect(CoreStripLayout.make(width: 470, groupSizes: [0, 0]).offsets.isEmpty)
            #expect(CoreStripLayout.make(width: 0, groupSizes: [6, 6]).offsets.isEmpty)
            #expect(CoreStripLayout.make(width: -5, groupSizes: [6]).offsets.isEmpty)
            #expect(CoreStripLayout.make(width: Double.nan, groupSizes: [6]).offsets.isEmpty)
        }

        @Test
        func testAnEmptyClusterIsNotAGap() {
            let withEmpty = CoreStripLayout.make(width: 470, groupSizes: [6, 0, 6])
            let without = CoreStripLayout.make(width: 470, groupSizes: [6, 6])
            #expect(withEmpty == without)
        }

        @Test
        func testRunsFollowTheDisplayOrderNotTheKernelOrder() {
            // The second reference machine as its reference describes it: the super cores
            // carry the highest kernel indices and are drawn first.
            let groups: [[Int]] = [Array(0..<6), Array(6..<12), Array(12..<18)]
            let order: [Int] = Array(12..<18) + Array(0..<12)
            #expect(CoreStripLayout.runs(order: order, groups: groups) == [6, 6, 6])
            // The first reference machine: ten, then four.
            let classic: [[Int]] = [Array(0..<10), Array(10..<14)]
            #expect(CoreStripLayout.runs(order: Array(0..<14), groups: classic) == [10, 4])
        }

        @Test
        func testRunsWithNoTopologyAreOneRun() {
            #expect(CoreStripLayout.runs(order: Array(0..<8), groups: []) == [8])
            #expect(CoreStripLayout.runs(order: [], groups: [[0, 1]]) == [])
        }

        @Test
        func testRunsBreakWhereverTheClusterChanges() {
            let groups: [[Int]] = [[0, 1], [2, 3]]
            #expect(CoreStripLayout.runs(order: [0, 2, 1, 3], groups: groups) == [1, 1, 1, 1])
            // A core no cluster names is a run of its own kind.
            #expect(CoreStripLayout.runs(order: [0, 1, 2], groups: [[0, 1]]) == [2, 1])
        }
    }
}
