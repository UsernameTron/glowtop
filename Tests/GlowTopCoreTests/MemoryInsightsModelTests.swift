import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    final class MemoryInsightsModelTests {
        private func memory(swap: UInt64? = 0, pressure: Int? = 1) -> MemorySample {
            MemorySample(resident: 80, reclaimable: 15, free: 5, total: 100,
                         active: 40, wired: 20, compressed: 20, swapUsed: swap, pageSize: 1,
                         inactive: 10, purgeable: 0, speculative: 5, cached: 8,
                         pressureLevel: pressure)
        }

        private func frame<T: Sendable>(_ current: T?, state: MetricState = .live) -> MetricStore.Frame<T> {
            .init(previous: nil, current: current, sampledAt: current == nil ? nil : ContinuousClock().now,
                  interval: .seconds(1), state: state)
        }

        private func processes(_ entries: [(Int32, UInt64)]) -> ProcessSample {
            let rows = entries.map {
                ProcessRow(pid: $0.0, name: "Process \($0.0)", cpuPercent: nil,
                           residentBytes: $0.1, threadCount: 1)
            }
            return ProcessSample(rows: rows, totalCount: rows.count + 50,
                                 inspectableCount: rows.count, enumerationMilliseconds: 1)
        }

        @Test
        func testLargestProcessesUseResidentMemoryAndPIDBreaksTies() {
            let sample = processes([(20, 3), (9, 80), (3, 80), (1, 80), (10, 90)])
            let model = MemoryInsightsModel.project(memory: frame(memory()), processes: frame(sample))
            #expect(model.largestProcesses.map(\.pid) == [10, 1, 3])
            #expect(model.largestProcesses.map(\.residentText) == ["90 B", "80 B", "80 B"])
            #expect(model.largestProcesses.map(\.residentBytes) == [90, 80, 80])
            let expectedFractions: [Double] = [1, 8.0 / 9.0, 8.0 / 9.0]
            #expect(model.processBarFractions == expectedFractions)
            #expect(model.processStatusText.isEmpty)
            #expect(model.largestProcesses.count < sample.totalCount)
        }

        @Test func testProcessBarsRemainEmptyForGenuineZeroAndKeepPhysicalCapacitySeparate() {
            let model = MemoryInsightsModel.project(memory: frame(memory()), processes: frame(processes([(1, 0), (2, 0)])))
            #expect(model.processBarFractions == [0, 0])
            #expect(model.physicalCapacity == 100)
            #expect(model.largestProcesses.map(\.residentText) == ["0 B", "0 B"])
            let stale = MemoryInsightsModel.project(memory: frame(memory(), state: .stalled), processes: frame(processes([])))
            #expect(stale.physicalCapacity == 100)
        }

        @Test func testCapacityBarNestsCompressionInsideAllocation() {
            let model = MemoryInsightsModel.project(memory: frame(memory()), processes: frame(processes([])))
            #expect(model.allocatedBytes == 80)
            #expect(model.compressedBytes == 20)
            #expect(model.allocatedAmountText == "80 B")
            #expect(model.capacitySegments?.allocated == 0.8)
            #expect(model.capacitySegments?.compressed == 0.2)
        }

        @Test func testCapacityBarPreservesZeroAndRejectsImpossibleComposition() {
            func insight(_ allocated: UInt64?, _ compressed: UInt64?, _ total: UInt64?) -> MemoryInsightsModel {
                .init(allocatedText: "Unavailable", compressedText: "Unavailable", reclaimableText: "Unavailable",
                      swapText: "Unavailable", suggestion: "", largestProcesses: [], processState: .live,
                      physicalCapacity: total, allocatedBytes: allocated, compressedBytes: compressed)
            }
            #expect(insight(0, 0, 100).capacitySegments?.allocated == 0)
            #expect(insight(0, 0, 100).capacitySegments?.compressed == 0)
            #expect(insight(10, 5, 0).capacitySegments == nil)
            #expect(insight(101, 20, 100).capacitySegments == nil)
            #expect(insight(40, 41, 100).capacitySegments == nil)
            #expect(insight(nil, 0, 100).capacitySegments == nil)
            #expect(insight(80, nil, 100).capacitySegments == nil)
        }

        @Test func testCapacityAvailabilityFollowsMemoryFreshness() {
            for state in [MetricState.warming, .unavailable(reason: "read failed")] {
                let model = MemoryInsightsModel.project(memory: frame(memory(), state: state), processes: frame(processes([])))
                #expect(model.allocatedBytes == nil)
                #expect(model.compressedBytes == nil)
                #expect(model.capacitySegments == nil)
            }
            let stale = MemoryInsightsModel.project(memory: frame(memory(), state: .stalled), processes: frame(processes([])))
            #expect(stale.allocatedBytes == 80)
            #expect(stale.capacitySegments?.compressed == 0.2)
        }

        @Test
        func testStaleProcessesRetainTheirRowsWithAVisibleStaleLabel() {
            let sample = processes([(3, 80), (1, 90)])
            let model = MemoryInsightsModel.project(memory: frame(memory()),
                                                    processes: frame(sample, state: .stalled))
            #expect(model.largestProcesses.map(\.pid) == [1, 3])
            #expect(model.processState == .stalled)
            #expect(model.processStatusText == "Last reading · stale")
        }

        @Test
        func testWarmingAndUnavailableProcessFramesDoNotPresentRetainedRowsAsCurrent() {
            let sample = processes([(1, 90)])
            for state in [MetricState.warming, .unavailable(reason: "unreadable")] {
                let model = MemoryInsightsModel.project(memory: frame(memory()),
                                                        processes: frame(sample, state: state))
                #expect(model.largestProcesses.isEmpty)
                #expect(!model.processStatusText.isEmpty)
                #expect(model.processState == CardState(state))
                #expect(model.allocatedText == "80 B / 100 B")
            }
        }

        @Test
        func testMissingAndEmptyProcessSamplesHaveDifferentExplicitStates() {
            let missing = MemoryInsightsModel.project(memory: frame(memory()),
                                                      processes: frame(nil as ProcessSample?))
            #expect(missing.processState.isUnavailable)
            #expect(missing.processStatusText == "Processes unavailable")
            let empty = MemoryInsightsModel.project(memory: frame(memory()), processes: frame(processes([])))
            #expect(empty.processState == .live)
            #expect(empty.processStatusText == "No readable processes")
        }

        @Test
        func testUnavailableMemoryDoesNotHideCurrentProcessReadingsOrExposeRetainedQuantities() {
            let sample = processes([(1, 90)])
            let unavailable = MemoryInsightsModel.project(
                memory: frame(memory(), state: .unavailable(reason: "unreadable")), processes: frame(sample))
            #expect(unavailable.allocatedText == "Unavailable")
            #expect(unavailable.compressedText == "Unavailable")
            #expect(unavailable.reclaimableText == "Unavailable")
            #expect(unavailable.swapText == "Unavailable")
            #expect(unavailable.largestProcesses.map(\.pid) == [1])
            let warming = MemoryInsightsModel.project(memory: frame(memory(), state: .warming),
                                                      processes: frame(sample))
            #expect(warming.allocatedText == "Waiting")
            let stale = MemoryInsightsModel.project(memory: frame(memory(), state: .stalled),
                                                    processes: frame(sample))
            #expect(stale.allocatedText == "80 B / 100 B")
            #expect(stale.suggestion == "Refresh readings with ⌘R.")
        }

        @Test
        func testZeroSwapAndFailedSwapRemainDifferentAcrossPresentationDetailsAndSystemInfo() {
            for (swap, expected) in [(UInt64(0), "0 B"), (nil, "Unavailable")] as [(UInt64?, String)] {
                let sample = memory(swap: swap)
                let model = MemoryInsightsModel.project(memory: frame(sample), processes: frame(processes([])))
                #expect(model.swapText == expected)
                let interpretation = MemoryInterpretation(sample: sample, frameState: .live)
                let details = interpretation.details(sample: sample, sampledAt: nil, now: ContinuousClock().now)
                #expect(details.contains("swap used: \(expected)"))
                #expect(details.contains("Compressed memory is included in allocation"))
                #expect(details.contains("not guaranteed free capacity"))
                var reader = SystemInfoReader()
                let rows = reader.liveRows(memory: sample, health: [], frameRate: nil)
                #expect(rows.memoryAndStorage.first { $0.label == "Swap used" }?.value == expected)
                #expect(interpretation.state == .comfortable)
            }
        }

        @Test
        func testSwapSerializationAcceptsExistingNumbersMissingValuesAndNull() throws {
            let encoder = JSONEncoder()
            let decoder = JSONDecoder()
            let numeric = memory(swap: 123)
            let oldNumericShape = try encoder.encode(numeric)
            #expect(try decoder.decode(MemorySample.self, from: oldNumericShape).swapUsed == 123)
            var object = try #require(JSONSerialization.jsonObject(with: oldNumericShape) as? [String: Any])
            object.removeValue(forKey: "swapUsed")
            let absent = try JSONSerialization.data(withJSONObject: object)
            #expect(try decoder.decode(MemorySample.self, from: absent).swapUsed == nil)
            object["swapUsed"] = NSNull()
            let null = try JSONSerialization.data(withJSONObject: object)
            #expect(try decoder.decode(MemorySample.self, from: null).swapUsed == nil)
            let unavailable = memory(swap: nil)
            #expect(try decoder.decode(MemorySample.self, from: encoder.encode(unavailable)) == unavailable)
        }

        @Test
        func testPressureSuggestionsArePreservedWithoutInferringHealthFromAllocation() {
            for pressure in [1, 2, 4] {
                let sample = memory(swap: 100, pressure: pressure)
                let model = MemoryInsightsModel.project(memory: frame(sample), processes: frame(processes([])))
                #expect(model.suggestion == MemoryInterpretation(sample: sample, frameState: .live).suggestion)
            }
        }
    }
}
