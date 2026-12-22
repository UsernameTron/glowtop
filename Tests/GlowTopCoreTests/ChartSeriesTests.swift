import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §4.4, §4.5, §4.6, §6.6. Phase-03 sub-step 1.3.
    final class ChartSeriesTests {
        private let plot = PlotRect(x: 100, y: 50, width: 600, height: 150)

        // MARK: - Axis

        @Test
        func testPercentAxisMapsZeroToBottomAndHundredToTop() throws {
            #expect(abs((ChartAxis.percent.normalise(0)) - (0)) <= (1e-9))
            #expect(abs((ChartAxis.percent.normalise(50)) - (0.5)) <= (1e-9))
            #expect(abs((ChartAxis.percent.normalise(100)) - (1)) <= (1e-9))
        }

        @Test
        func testCelsiusAxisMapsOneHundredTenToTop() throws {
            #expect(abs((ChartAxis.celsius.normalise(0)) - (0)) <= (1e-9))
            #expect(abs((ChartAxis.celsius.normalise(55)) - (0.5)) <= (1e-9))
            #expect(abs((ChartAxis.celsius.normalise(110)) - (1)) <= (1e-9))
        }

        /// Unclamped, a 154 °C reading normalises to 1.4 and draws into the neighbouring card,
        /// where it is read as the neighbour's data.
        @Test
        func testValueAboveAxisMaxClampsRatherThanOverrunsPlot() throws {
            #expect(abs((ChartAxis.celsius.normalise(154)) - (1)) <= (1e-9))
            #expect(abs((ChartAxis.percent.normalise(1400)) - (1)) <= (1e-9))
            #expect(abs((ChartAxis.percent.normalise(-12)) - (0)) <= (1e-9))
        }

        @Test
        func testZeroWidthAxisReturnsZeroRatherThanNaN() throws {
            #expect(ChartAxis(min: 5, max: 5).normalise(5) == 0)
        }

        // MARK: - Point mapping

        @Test
        func testFullBufferSpansThePlotEdgeToEdge() throws {
            let d = SeriesDescriptor(values: Array(repeating: 0, count: 600), axis: .percent,
                                     colorToken: "accentCPU", lineWidth: 1.5, capacity: 600)
            let points = ChartSeries.points(d, in: plot)
            #expect(abs((points.first!.x) - (100)) <= (1e-9))
            #expect(abs((points.last!.x) - (700)) <= (1e-9))
        }

        /// §3.6 item 3: charts fill left-to-right as history accumulates. Indexing x against
        /// `values.count` instead of `capacity` draws a fully-populated chart four seconds after
        /// launch — a lie about its own time base, and one that looks right.
        @Test
        func testShortHistoryPlotsAgainstTheRightEdgeNotStretched() throws {
            let d = SeriesDescriptor(values: Array(repeating: 0, count: 10), axis: .percent,
                                     colorToken: "accentCPU", lineWidth: 1.5, capacity: 600)
            let points = ChartSeries.points(d, in: plot)
            let step = 600.0 / 599.0
            #expect(points.count == 10)
            #expect(abs((points.first!.x) - (100 + step * 590)) <= (1e-9))
            #expect(abs((points.last!.x) - (700)) <= (1e-9))
        }

        @Test
        func testYIsBottomLeftOriginSoHigherValuesSitHigher() throws {
            let d = SeriesDescriptor(values: [0, 100], axis: .percent,
                                     colorToken: "accentCPU", lineWidth: 1.5, capacity: 2)
            let points = ChartSeries.points(d, in: plot)
            #expect(abs((points[0].y) - (50)) <= (1e-9), Comment(rawValue: "0 % sits at the bottom of a bottom-left rect"))
            #expect(abs((points[1].y) - (200)) <= (1e-9), Comment(rawValue: "100 % sits at its top"))
        }

        /// §6.6 rule 4: the offset advances continuously and each point keeps its measured value.
        @Test
        func testScrollOffsetShiftsExactlyOneSampleWidthPerInterval() throws {
            let d = SeriesDescriptor(values: Array(repeating: 42, count: 600), axis: .percent,
                                     colorToken: "accentCPU", lineWidth: 1.5, capacity: 600)
            let width = ChartSeries.sampleWidth(in: plot, capacity: 600)
            #expect(abs((width) - (600.0 / 599.0)) <= (1e-9))

            let atRest = ChartSeries.points(d, in: plot)
            let halfway = ChartSeries.points(d, in: plot, scrollOffset: width * 0.5)
            let full = ChartSeries.points(d, in: plot, scrollOffset: width)

            #expect(abs((atRest.last!.x - halfway.last!.x) - (width * 0.5)) <= (1e-9))
            #expect(abs((atRest.last!.x - full.last!.x) - (width)) <= (1e-9))
            #expect(atRest.last!.y == halfway.last!.y, Comment(rawValue: "the value does not interpolate — only x moves"))
        }

        @Test
        func testEmptySeriesPlotsNothingRatherThanCrashing() throws {
            let d = SeriesDescriptor(values: [], axis: .percent, colorToken: "accentCPU",
                                     lineWidth: 1.5, capacity: 600)
            #expect(ChartSeries.points(d, in: plot).isEmpty)
        }

        // MARK: - Auto scale

        /// Without the floor, an idle interface's 40 B/s of background chatter plots at full
        /// height and an idle network looks saturated.
        @Test
        func testAutoScaleFloorsAtOneKilobytePerSecond() throws {
            let d = SeriesDescriptor(values: [12, 40, 8], axis: .percent, colorToken: "accentNetwork",
                                     lineWidth: 1.5, capacity: 240)
            #expect(abs((ChartSeries.autoScale([d]).max) - (1024)) <= (1e-9))
        }

        @Test
        func testAutoScaleRoundsToOneTwoOrFive() throws {
            #expect(abs((ChartSeries.niceCeiling(1)) - (1)) <= (1e-9))
            #expect(abs((ChartSeries.niceCeiling(1.4)) - (2)) <= (1e-9))
            #expect(abs((ChartSeries.niceCeiling(3)) - (5)) <= (1e-9))
            #expect(abs((ChartSeries.niceCeiling(6)) - (10)) <= (1e-9))
            #expect(abs((ChartSeries.niceCeiling(12_000)) - (20_000)) <= (1e-9))
            #expect(ChartSeries.niceCeiling(0) == 0)
        }

        @Test
        func testAutoScaleTakesThePeakAcrossEverySeries() throws {
            let read = SeriesDescriptor(values: [1_000_000], axis: .percent, colorToken: "accentDisk",
                                        lineWidth: 1.5, capacity: 240)
            let write = SeriesDescriptor(values: [3_000_000], axis: .percent, colorToken: "accentDisk",
                                         lineWidth: 1.5, capacity: 240)
            #expect(abs((ChartSeries.autoScale([read, write]).max) - (5_000_000)) <= (1e-9))
        }

        /// Descriptors carry token names so phase-05's editor can repaint every chart. A hex
        /// literal here is a colour the theme system cannot reach.
        @Test
        func testDescriptorsCarryTokenNamesNotColours() throws {
            let source = try? String(
                contentsOfFile: #filePath.replacingOccurrences(
                    of: "Tests/GlowTopCoreTests/ChartSeriesTests.swift",
                    with: "Sources/GlowTopCore/ChartSeries.swift"
                ),
                encoding: .utf8
            )
            #expect(source != nil)
            #expect(!(source!.contains("#39FF14")), Comment(rawValue: "ChartSeries.swift must carry no hex colours"))
        }
    }
}
