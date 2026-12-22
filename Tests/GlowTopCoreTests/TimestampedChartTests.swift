import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    final class TimestampedChartTests {
        private let rect = PlotRect(x: 8, y: 8, width: 600, height: 100)

        private func series(_ values: [Double], capacity: Double = 100) -> SeriesDescriptor {
            .init(values: values, axis: ChartAxis(min: 0, max: capacity), colorToken: "accentMemory",
                  lineWidth: 2, fill: .gradient(topOpacity: 0.2), capacity: 600)
        }

        @Test func testNormalAndReducedCadenceUseTheSameElapsedTimeScale() {
            for ages in [[2.0, 1.9, 1.8], [2.0, 1.0, 0.0]] {
                let points = ChartSeries.timestampedPoints(series([50, 50, 50]), in: rect,
                                                          window: ChartTimeWindow(sampleAges: ages))
                #expect(points.count == 3)
                for (point, age) in zip(points, ages) {
                    #expect(abs(point.x - (608 - age * 10)) < 1e-8)
                    #expect(point.y == 58)
                }
            }
        }

        @Test func testStartupDoesNotStretchAndOldOrFutureObservationsAreExcluded() {
            let points = ChartSeries.timestampedPoints(series([10, 20, 30, 40]), in: rect,
                window: ChartTimeWindow(sampleAges: [61, 1, 0, -1]))
            #expect(points.count == 2)
            #expect(points[0].x == 598 && points[1].x == 608)
            #expect(points[0].y == 28 && points[1].y == 38)
        }

        @Test func testMissingReadingsAndSamplerStallsSplitTheTraceWithoutInventingValues() {
            let points = ChartSeries.timestampedPoints(series([30, .nan, 40, 80]), in: rect,
                window: ChartTimeWindow(sampleAges: [10, 9, 8, 0]))
            #expect(points.count == 5)
            #expect(points[1].y.isNaN)
            #expect(points[3].x.isNaN && points[3].y.isNaN)
            #expect(points[4].y == 88)
        }

        @Test func testInvalidCapacityAndMismatchedTimestampsDoNotProduceAPlot() {
            #expect(ChartSeries.timestampedPoints(series([1], capacity: 0), in: rect,
                                                  window: ChartTimeWindow(sampleAges: [0])).isEmpty)
            #expect(ChartSeries.timestampedPoints(series([1, 2]), in: rect,
                                                  window: ChartTimeWindow(sampleAges: [0])).isEmpty)
        }

        @Test func testAllocationUsesPhysicalCapacityAndClampsOnlyAtPlotBounds() {
            let points = ChartSeries.timestampedPoints(series([0, 50, 100, 150]), in: rect,
                window: ChartTimeWindow(sampleAges: [3, 2, 1, 0]))
            #expect(points.map(\.y) == [8, 58, 108, 108])
        }
    }
}
