import Foundation
import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// Simulated counters and a controlled clock. These tests do not certify private hardware.
    final class TelemetryTimingTests {
        private func channel(_ value: Int64) -> IOReportChannel {
            .init(group: "Energy Model", subGroup: "", name: "ANE", unit: "mJ", states: [], value: value)
        }

        @Test
        func testFailedReadClearsBothCounterAndTimestampBaseline() throws {
            let now = ContinuousClock().now
            var values: [Int?] = [100, nil, 500, 510]
            var released: [Int] = []
            let sampler = IOReportDeltaSampler(
                read: { values.removeFirst() },
                delta: { [self] first, last in [channel(Int64(last - first))] },
                release: { released.append($0) }
            )
            guard case .warming = sampler.sample(at: now, effectiveInterval: .seconds(1)) else {
                Issue.record(Comment(rawValue: "first counter must establish a baseline")); return
            }
            guard case .failure = sampler.sample(at: now.advanced(by: .seconds(1)), effectiveInterval: .seconds(1)) else {
                Issue.record(Comment(rawValue: "failed read must be unavailable, not warming")); return
            }
            #expect(released == [100])
            guard case .warming = sampler.sample(at: now.advanced(by: .seconds(2)), effectiveInterval: .seconds(1)) else {
                Issue.record(Comment(rawValue: "recovery must establish a new baseline")); return
            }
            guard case .value(let channels, let start, let end) = sampler.sample(
                at: now.advanced(by: .seconds(3)), effectiveInterval: .seconds(1)
            ) else { Issue.record(Comment(rawValue: "second recovery sample must produce a delta")); return }
            #expect(channels.first?.value == 10)
            #expect(start == now.advanced(by: .seconds(2)))
            #expect(end == now.advanced(by: .seconds(3)))
        }

        @Test
        func testFailedDeltaAlsoRequiresANewBaseline() throws {
            let now = ContinuousClock().now
            var values = [1, 2, 20, 30]
            var fail = true
            let sampler = IOReportDeltaSampler(
                read: { values.removeFirst() },
                delta: { [self] first, last in
                    if fail { fail = false; return nil }
                    return [channel(Int64(last - first))]
                },
                release: { _ in }
            )
            _ = sampler.sample(at: now, effectiveInterval: .seconds(1))
            guard case .failure = sampler.sample(at: now.advanced(by: .seconds(1)), effectiveInterval: .seconds(1)) else {
                Issue.record(Comment(rawValue: "delta failure must remain visible")); return
            }
            guard case .warming = sampler.sample(at: now.advanced(by: .seconds(2)), effectiveInterval: .seconds(1)) else {
                Issue.record(Comment(rawValue: "must rebaseline after a delta failure")); return
            }
            guard case .value(let channels, let start, _) = sampler.sample(
                at: now.advanced(by: .seconds(3)), effectiveInterval: .seconds(1)
            ) else { Issue.record(Comment(rawValue: "recovery delta missing")); return }
            #expect(channels.first?.value == 10)
            #expect(start == now.advanced(by: .seconds(2)))
        }

        @Test
        func testTooSoonReadDoesNotMoveTheBaseline() throws {
            let now = ContinuousClock().now
            var value = 0
            let sampler = IOReportDeltaSampler(
                read: { value += 10; return value },
                delta: { [self] first, last in [channel(Int64(last - first))] },
                release: { _ in }
            )
            _ = sampler.sample(at: now, effectiveInterval: .seconds(1))
            _ = sampler.sample(at: now.advanced(by: .milliseconds(10)), effectiveInterval: .seconds(1))
            #expect(value == 10, Comment(rawValue: "too-soon calls must not read or advance counters"))
            guard case .value(let channels, let start, _) = sampler.sample(
                at: now.advanced(by: .seconds(1)), effectiveInterval: .seconds(1)
            ) else { Issue.record(Comment(rawValue: "valid window missing")); return }
            #expect(start == now)
            #expect(channels.first?.value == 10)
        }

        @Test
        func testOccludedTenSecondEnergyWindowIsValidButSleepGapRewarms() throws {
            let now = ContinuousClock().now
            var value = 0
            let sampler = IOReportDeltaSampler(
                read: { value += 10; return value },
                delta: { [self] first, last in [channel(Int64(last - first))] },
                release: { _ in }
            )
            _ = sampler.sample(at: now, effectiveInterval: .seconds(10))
            guard case .value = sampler.sample(at: now.advanced(by: .seconds(10)), effectiveInterval: .seconds(10)) else {
                Issue.record(Comment(rawValue: "ordinary occluded cadence is valid")); return
            }
            guard case .warming = sampler.sample(at: now.advanced(by: .seconds(31)), effectiveInterval: .seconds(10)) else {
                Issue.record(Comment(rawValue: "a gap over twice the schedule must rebaseline")); return
            }
            sampler.reset()
            guard case .warming = sampler.sample(at: now.advanced(by: .seconds(32)), effectiveInterval: .seconds(1)) else {
                Issue.record(Comment(rawValue: "cadence change reset must establish a fresh baseline")); return
            }
        }

        @Test
        func testStalenessUsesEffectiveScheduleAndNeverRefreshesReusedValues() throws {
            let now = ContinuousClock().now
            var slot = MetricStore.Slot<Double>(.seconds(1))
            slot.store(.value(2, timestamp: now))
            slot.store(.value(2, timestamp: now))
            #expect(slot.frame(effectiveInterval: .seconds(10), now: now.advanced(by: .seconds(19))).state == .live)
            #expect(slot.frame(effectiveInterval: .seconds(10), now: now.advanced(by: .seconds(21))).state == .stalled)
            #expect(slot.frame(now: now.advanced(by: .seconds(3))).state == .stalled)
            #expect(slot.frame().sampledAt == now)
        }

        @Test
        func testHistoryPreservesGapsAndDoesNotRepeatReusedSamples() throws {
            let now = ContinuousClock().now
            var history = RingBuffer<TimestampedObservation<Double>>(capacity: 4)
            #expect(MetricStore.appendObservation(.init(observedAt: now, value: 0, state: .live), to: &history))
            #expect(!(MetricStore.appendObservation(.init(observedAt: now, value: 0, state: .live), to: &history)))
            let gap = TimestampedObservation<Double>(.unavailable(reason: "permission denied"),
                                                    attemptedAt: now.advanced(by: .seconds(1)))
            #expect(MetricStore.appendObservation(gap, to: &history))
            #expect(history.elements.count == 2)
            #expect(history.elements[0].value == 0)
            #expect(history.elements[1].value == nil)
            #expect(history.elements[1].state == .unavailable(reason: "permission denied"))
        }

        @Test
        func testUnsampledTimeInsertsAStaleGapBeforeRecovery() throws {
            let now = ContinuousClock().now
            var history = RingBuffer<TimestampedObservation<Double>>(capacity: 8)
            MetricStore.appendObservation(.init(observedAt: now, value: 0.2, state: .live),
                                          to: &history, interval: .seconds(1))
            MetricStore.appendObservation(.init(observedAt: now.advanced(by: .seconds(5)), value: 0.3, state: .live),
                                          to: &history, interval: .seconds(1))
            #expect(history.elements.count == 3)
            #expect(history.elements[1].state == .stalled)
            #expect(history.elements[1].value == nil)
            #expect(history.elements[1].observedAt == now.advanced(by: .seconds(2)))
        }

        @Test
        func testVisibleChartsKeepFailedReadGapsThroughRecovery() async throws {
            let store = MetricStore()
            let now = ContinuousClock().now
            let cpu = CPUSample(perCore: [0.2], total: 0.2, user: 0.1, system: 0.1, idle: 0.8,
                                nice: 0, logicalCount: 1, performanceCores: 1, efficiencyCores: 0)
            let memory = MemorySample(resident: 60, reclaimable: 30, free: 10, total: 100,
                                      active: 40, wired: 10, compressed: 10, swapUsed: 0, pageSize: 1,
                                      inactive: 30, purgeable: 0, speculative: 0, cached: 0, pressureLevel: 1)
            let disk = DiskSample(readBytesPerSecond: 10, writeBytesPerSecond: 20,
                                  readOpsPerSecond: 1, writeOpsPerSecond: 1, busyPercent: 10,
                                  totalBytesRead: 100, totalBytesWritten: 200, deviceCount: 1)
            let network = NetworkSample(bytesInPerSecond: 10, bytesOutPerSecond: 20,
                                        packetsInPerSecond: 1, packetsOutPerSecond: 1,
                                        totalBytesIn: 100, totalBytesOut: 200, errorsIn: 0, errorsOut: 0,
                                        primaryInterface: "fixture", primaryAddress: nil,
                                        primaryBytesIn: 100, primaryBytesOut: 200)
            let gpu = GPUSample(utilization: 0.2, source: "fixture", uncertain: false,
                                chipName: nil, coreCount: nil, idleStateName: nil)
            for index in 0..<3 {
                let at = now.advanced(by: .milliseconds((index - 2) * 250))
                let failed = index == 1
                await store.ingest(cpu: failed ? .unavailable(reason: "fixture") : .value(cpu, timestamp: at),
                                   memory: failed ? .unavailable(reason: "fixture") : .value(memory, timestamp: at),
                                   attemptedAt: at)
                await store.ingest(disk: failed ? .warming : .value(disk, timestamp: at),
                                   network: failed ? .unavailable(reason: "fixture") : .value(network, timestamp: at),
                                   attemptedAt: at)
                await store.ingest(gpu: failed ? .warming : .value(gpu, timestamp: at),
                                   frequency: .warming, attemptedAt: at)
            }
            let frames = await store.summaryFrames()
            let model = SummaryModel.project(frames)
            let charts = [model.cpuOverview.series, model.memory.series, model.tiles[0].series,
                          model.tiles[1].series, model.tiles[3].series]
            for chart in charts {
                #expect(!(chart.isEmpty))
                for series in chart {
                    #expect(series.values.count == 3)
                    #expect(series.values[0].isFinite)
                    #expect(series.values[1].isNaN)
                    #expect(series.values[2].isFinite)
                }
            }
        }

        @Test
        func testCachedFrequencyDoesNotAdvanceHistoryAndFailuresRemainGaps() async throws {
            let store = MetricStore()
            let now = ContinuousClock().now
            let cluster = ClusterFrequency(
                name: "PCPU", label: "P", coreCount: 1,
                states: [.init(name: "V0", megahertz: 1000, residencyFraction: 1, isIdle: false)],
                averageMegahertz: 1000, maxMegahertz: 1000, tableSource: "fixture", missingTableKey: nil
            )
            let value = FrequencySample(performanceMegahertz: 1000, maxMegahertz: 1000,
                                        fraction: 1, stateCount: 1, tableSource: "fixture", clusters: [cluster])
            await store.ingest(gpu: .warming, frequency: .value(value, timestamp: now), attemptedAt: now)
            await store.ingest(gpu: .warming, frequency: .value(value, timestamp: now),
                               attemptedAt: now.advanced(by: .milliseconds(500)))
            var frames = await store.summaryFrames()
            #expect(frames.clusterHistory.first?.residency.count == 1)
            await store.ingest(gpu: .warming, frequency: .unavailable(reason: "fixture"),
                               attemptedAt: now.advanced(by: .seconds(1)))
            await store.ingest(gpu: .warming, frequency: .value(value, timestamp: now.advanced(by: .seconds(2))),
                               attemptedAt: now.advanced(by: .seconds(2)))
            frames = await store.summaryFrames()
            let history = frames.clusterHistory[0]
            #expect(history.residency.count == 3)
            #expect(history.residency[1][0].isNaN)
            #expect(history.averageMegahertz[1].isNaN)
            #expect(PowerFreqModel.histogramShares(history.residency, stateCount: 1) == [1])
        }
    }
}
