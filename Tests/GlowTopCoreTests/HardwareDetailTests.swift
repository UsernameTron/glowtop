import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §5.12 (§13.5 item 16): the store's side of the detail readings. The readers
    /// themselves are covered by items 10 to 14; this is what the store does with a pass.
    final class HardwareDetailTests {
        private func fans(_ rpm: Double) -> FanSample {
            FanSample(fans: [FanSample.Fan(index: 0, rpm: rpm, minimumRPM: 1000, maximumRPM: 3000,
                                           fractionOfRange: (rpm - 1000) / 2000)], rejected: [])
        }

        private func gpuMemory(_ bytes: UInt64) -> GPUMemorySample {
            GPUMemorySample(inUseBytes: bytes, allocatedBytes: nil, limitBytes: nil,
                            limitOverrideMegabytes: nil, fractionOfLimit: nil)
        }

        private func pass(rpm: Double?, bytes: UInt64?, at: ContinuousClock.Instant,
                          storage: [StorageDeviceRate]? = nil,
                          interfaces: [NetworkInterfaceRate]? = nil) -> HardwareDetail {
            var fanSnapshot: Snapshot<FanSample> = .unavailable(reason: "unsupported on this Mac")
            if let rpm { fanSnapshot = .value(fans(rpm), timestamp: at) }
            var memorySnapshot: Snapshot<GPUMemorySample> = .unavailable(reason: "key not present")
            if let bytes { memorySnapshot = .value(gpuMemory(bytes), timestamp: at) }
            return HardwareDetail(fans: fanSnapshot, gpuMemory: memorySnapshot,
                                  storage: storage, interfaces: interfaces)
        }

        @Test
        func testAPassAppendsOneEntryPerHistoryAndAFailureIsAGap() async throws {
            let store = MetricStore()
            let now = ContinuousClock().now
            await store.ingest(detail: pass(rpm: 1200, bytes: 100, at: now), attemptedAt: now)
            await store.ingest(detail: pass(rpm: nil, bytes: 200, at: now.advanced(by: .seconds(1))),
                               attemptedAt: now.advanced(by: .seconds(1)))
            let frames = await store.summaryFrames()
            #expect(frames.detail.fanHistory.count == 2)
            #expect(frames.detail.fanHistory.first == 1200)
            #expect(frames.detail.fanHistory.last?.isNaN == true, "a failed read is a gap, never a stopped fan")
            #expect(frames.detail.gpuMemoryHistory == [100, 200])
            #expect(frames.detail.fans.state == .unavailable(reason: "unsupported on this Mac"))
            #expect(frames.detail.gpuMemory.current?.inUseBytes == 200)
        }

        @Test
        func testTimeNobodySampledIsABreakInTheLine() async throws {
            let store = MetricStore()
            let now = ContinuousClock().now
            await store.ingest(detail: pass(rpm: 1200, bytes: 100, at: now), attemptedAt: now)
            // Thirty seconds behind a covered window or a pause, then sampling resumes.
            let later = now.advanced(by: .seconds(30))
            await store.ingest(detail: pass(rpm: 1500, bytes: 300, at: later), attemptedAt: later)
            let history = await store.summaryFrames().detail.fanHistory
            #expect(history.count == 3)
            #expect(history[0] == 1200)
            #expect(history[1].isNaN)
            #expect(history[2] == 1500)
        }

        @Test
        func testAPassWithNoBaselineKeepsTheLastDeviceList() async throws {
            let store = MetricStore()
            let now = ContinuousClock().now
            let device = StorageDevice(bsdName: "disk0", productName: "SSD", interconnect: nil,
                                       location: "Internal", bytesRead: 0, bytesWritten: 0)
            let rate = StorageDeviceRate(device: device, readBytesPerSecond: 10, writeBytesPerSecond: 20)
            let interface = NetworkInterfaceRate(name: "en0", displayName: nil, kind: nil, linkBitsPerSecond: 0,
                                                 bytesInPerSecond: 1, bytesOutPerSecond: 2)
            await store.ingest(detail: pass(rpm: 1200, bytes: 100, at: now, storage: [rate], interfaces: [interface]),
                               attemptedAt: now)
            await store.ingest(detail: pass(rpm: 1200, bytes: 100, at: now.advanced(by: .seconds(1))),
                               attemptedAt: now.advanced(by: .seconds(1)))
            let frames = await store.summaryFrames()
            #expect(frames.detail.storageDevices == [rate])
            #expect(frames.detail.networkInterfaces == [interface])
        }

        @Test
        func testDetailReadingsAreNotCountedAsProviders() async throws {
            let store = MetricStore()
            let now = ContinuousClock().now
            await store.ingest(detail: pass(rpm: nil, bytes: nil, at: now), attemptedAt: now)
            let health = await store.health()
            #expect(health.count == 10, "a Mac with no fans is not a degraded Mac (§4.7)")
        }

        @Test
        func testTheSamplerNeverReportsARateFromOnePass() throws {
            var sampler = HardwareDetailSampler()
            let first = sampler.sample()
            #expect(first.storage == nil, "one reading is a baseline, not a rate")
            #expect(first.interfaces == nil)
            // Whatever this machine is, the two snapshots are a value or a stated reason.
            if case .unavailable(let reason) = first.fans { #expect(!reason.isEmpty) }
            if case .unavailable(let reason) = first.gpuMemory { #expect(!reason.isEmpty) }
        }

        @Test
        func testFramesBuiltByHandWaitInsteadOfFailing() throws {
            #expect(HardwareDetailFrames.none.fans.state == .warming)
            #expect(HardwareDetailFrames.none.gpuMemory.state == .warming)
            #expect(HardwareDetailFrames.none.storageDevices.isEmpty)
        }
    }
}
