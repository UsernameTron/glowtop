import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §6.3's batched reader, §6.2's occlusion scaling, §6.8's pause, §3.5's ⌘R, and
    /// §5.10's ten-provider health list. Phase-03 sub-step 1.2.
    final class SummaryFramesTests {
        @Test
        func testSummaryFramesReturnsEveryMetricInOneActorHop() async throws {
            let store = MetricStore()
            await store.start()
            try? await Task.sleep(for: .milliseconds(350))
            let frames = await store.summaryFrames()
            await store.stop()

            #expect(frames.cpu.state == .live)
            #expect(frames.memory.state == .live)
            #expect(frames.cpuTotal.count > 0)
            #expect(frames.cpuTotal.count == frames.cpuSystem.count, Comment(rawValue: "§4.4 plots both against one time base"))
            #expect(frames.generation > 0)
            #expect(frames.health.count == 10)
        }

        /// §5.10, after 3.1: all ten providers report their slot's real state. On a fresh,
        /// unstarted store every slot defaults to `.warming` (`Slot`'s own default) -- never the
        /// retired `notBuiltReason`, which `health()` no longer hardcodes for any of the five.
        @Test
        func testHealthReportsTenProvidersFromRealState() async throws {
            let store = MetricStore()
            let health = await store.health()

            #expect(health.count == ProviderID.allCases.count)
            #expect(health.map(\.id) == ProviderID.allCases)
            #expect(health.allSatisfy { $0.state != .unavailable(reason: MetricStore.notBuiltReason) }, Comment(rawValue: "no provider may still report the retired notBuilt reason"))
        }

        /// CPU/GPU energy can be live when ANE is absent. Channel availability is separate.
        @Test
        func testNpuAvailabilityDoesNotMirrorALiveEnergySlot() throws {
            let missing = EnergySample(watts: 1, cpuWatts: 1, gpuWatts: nil, aneWatts: nil,
                                       contributingChannels: ["CPU Energy"])
            #expect(missing.aneState(parent: .live) == .unavailable(reason: "ANE channel unavailable"))
            #expect(missing.aneState(parent: .warming) == .warming)
            #expect(missing.aneState(parent: .stalled) == .stalled)
            let zero = EnergySample(watts: 1, cpuWatts: 1, gpuWatts: nil, aneWatts: 0,
                                    contributingChannels: ["CPU Energy", "ANE"])
            #expect(zero.aneState(parent: .live) == .live)
        }

        @Test
        func testGpuHistoryCapacityIsOneHundredTwenty() async throws {
            let store = MetricStore()
            let capacity = await store.gpuHistory.capacity
            #expect(capacity == 120, Comment(rawValue: "60 s at 500 ms"))
        }

        @Test
        func testEnergyHistoryCapacityIsSixty() async throws {
            let store = MetricStore()
            let capacity = await store.energyHistory.capacity
            #expect(capacity == 60, Comment(rawValue: "60 s at 1 s"))
        }

        /// This Mac carries well over four thermal sensors (§13.6's sensor-list row), so the top
        /// four hottest fix the temperature series' identity.
        @Test
        func testTemperatureHistoryIsFourBuffersOfSixty() async throws {
            let store = MetricStore()
            await store.start()
            try? await Task.sleep(for: .milliseconds(2200))
            let history = await store.temperatureHistory
            let names = await store.temperatureNames
            await store.stop()

            #expect(names.count == 4)
            #expect(history.count == 4)
            #expect(history.allSatisfy { $0.capacity == 60 })
        }

        /// The failure this sub-step is written to prevent: re-ranking the top four every sample
        /// would let two sensors trading places swap which history line is which.
        @Test
        func testTemperatureNamesFixOnFirstLiveSampleAndSurviveReordering() throws {
            func sensor(_ name: String, _ celsius: Double) -> ThermalSample.Sensor {
                ThermalSample.Sensor(name: name, celsius: celsius)
            }

            let first = ThermalSample(
                sensors: [sensor("tdie1", 50), sensor("tdie2", 48), sensor("tdie3", 40),
                         sensor("tdie4", 35), sensor("tdie5", 20)],
                maxCelsius: 50, rejected: []
            )
            let names = MetricStore.temperatureIdentity(current: [], sample: first)
            #expect(names == ["tdie1", "tdie2", "tdie3", "tdie4"])

            // Same four sensors, reordered by rank under load -- identity must not rebuild.
            let reordered = ThermalSample(
                sensors: [sensor("tdie4", 55), sensor("tdie1", 50), sensor("tdie2", 45),
                         sensor("tdie3", 30), sensor("tdie5", 20)],
                maxCelsius: 55, rejected: []
            )
            #expect(MetricStore.temperatureIdentity(current: names, sample: reordered) == names, Comment(rawValue: "re-ranking must not swap which line is which"))

            // A tracked sensor drops out of the matched set -- identity rebuilds.
            let dropped = ThermalSample(
                sensors: [sensor("tdie2", 45), sensor("tdie3", 30), sensor("tdie5", 20)],
                maxCelsius: 45, rejected: []
            )
            #expect(MetricStore.temperatureIdentity(current: names, sample: dropped) != names)
        }

        /// §6.8: resuming discards every provider's delta baseline, so the first post-resume CPU
        /// frame is warming. A pause that kept the baselines would produce a "utilization"
        /// averaged across a period during which nothing was measured.
        @Test
        func testPauseThenResumeReWarmsDeltaProviders() async throws {
            let store = MetricStore()
            await store.start()
            try? await Task.sleep(for: .milliseconds(300))
            let live = await store.cpuFrame().state
            #expect(live == .live)

            await store.pause()
            await store.resume()
            try? await Task.sleep(for: .milliseconds(150))
            let rewarmed = await store.cpuFrame().state
            #expect(rewarmed == .warming, Comment(rawValue: "§5.0.3: a fresh provider's first sample has no baseline"))
            await store.stop()
        }

        /// §3.5's ⌘R must feel immediate. `stop()` awaits each loop out of its body, and
        /// `Task.sleep(until:)` returns at once on cancellation, so the only wait is an
        /// in-flight `sample()`.
        @Test
        func testForceSampleReturnsUnderOneHundredMilliseconds() async throws {
            let store = MetricStore()
            await store.start()
            try? await Task.sleep(for: .milliseconds(200))

            let started = ContinuousClock().now
            await store.forceSample()
            let elapsed = started.duration(to: ContinuousClock().now)
            await store.stop()

            #expect(elapsed < .milliseconds(100), Comment(rawValue: "⌘R blocked for \(elapsed)"))
        }

        /// §6.2 / §4.11. Occlusion slows the loops without restarting them. Delta sources
        /// explicitly rebaseline when their cadence changes, then recover at the new cadence.
        @Test
        func testOccludedScalesTheFastLoopToOneHertz() async throws {
            let store = MetricStore()
            await store.start()
            try? await Task.sleep(for: .milliseconds(300))
            await store.setOccluded(true)
            try? await Task.sleep(for: .milliseconds(100))

            let before = await store.snapshotGeneration()
            try? await Task.sleep(for: .milliseconds(600))
            let after = await store.snapshotGeneration()
            var changed = await store.cpuFrame()
            let rebaselineDeadline = ContinuousClock.now.advanced(by: .seconds(2))
            while changed.state != .warming && ContinuousClock.now < rebaselineDeadline {
                try await Task.sleep(for: .milliseconds(10))
                changed = await store.cpuFrame()
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            var recovered = changed
            while recovered.state != .live && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
                recovered = await store.cpuFrame()
            }
            await store.stop()

            #expect(after - before <= 2, Comment(rawValue: "600 ms at 1 Hz is at most 1 pass, not 6"))
            #expect(changed.interval == .seconds(1))
            #expect(changed.state == .warming, "the first sample at the new cadence establishes a baseline")
            #expect(recovered.state == .live, "delta sampling must recover at the occluded cadence")
            #expect(recovered.sampledAt != changed.sampledAt, "recovery must produce a new measurement")
        }

        /// §6.2's divisor applies to `samples(tick:)`, which every loop calls -- including the
        /// 500 ms GPU/frequency loop this sub-step adds. An implementation that only throttled
        /// the original three loops would leave the GPU tile sampling at full rate while occluded.
        @Test
        func testOccludedScalesEveryLoopIncludingGpu() async throws {
            let store = MetricStore()
            await store.start()
            try? await Task.sleep(for: .milliseconds(1100)) // GPU's 500 ms loop has reached .value
            await store.setOccluded(true)
            try? await Task.sleep(for: .milliseconds(100))

            let before = await store.gpuHistory.count
            try? await Task.sleep(for: .milliseconds(2500)) // ~5 more samples at 500 ms, unoccluded
            let after = await store.gpuHistory.count
            await store.stop()

            #expect(after - before <= 1, Comment(rawValue: "occlusion must divide the GPU loop's rate too, not just the fast one"))
        }

        @Test
        func testUnoccludingRestoresTheTenHertzRate() async throws {
            let store = MetricStore()
            await store.setOccluded(true)
            await store.start()
            try? await Task.sleep(for: .milliseconds(200))
            await store.setOccluded(false)
            try? await Task.sleep(for: .milliseconds(100))

            let before = await store.snapshotGeneration()
            try? await Task.sleep(for: .milliseconds(500))
            let after = await store.snapshotGeneration()
            await store.stop()

            #expect(after - before >= 3, Comment(rawValue: "back to 100 ms ticks"))
        }

        @Test
        func testCpuSystemHistoryFillsAtTenHertz() async throws {
            let store = MetricStore()
            await store.start()
            try? await Task.sleep(for: .milliseconds(400))
            let frames = await store.summaryFrames()
            await store.stop()

            #expect(frames.cpuSystem.count >= 2)
            #expect(frames.cpuSystem.first?.isNaN == true, "the initial warming sample stays a chart gap")
            #expect(frames.cpuSystem.contains { $0.isFinite }, "live samples must follow the baseline gap")
            #expect(frames.cpuSystem.allSatisfy { $0.isNaN || ($0 >= 0 && $0 <= 1) }, Comment(rawValue: "§5.1.3 carries valid samples as 0-1 fractions; §4.11 preserves gaps"))
        }

        /// §3.3. Nothing suspends in phase-03 — Summary is exempt and is the only live pane —
        /// but the setter exists so phase-04 has somewhere to hang suspension.
        @Test
        func testActivePaneIsStoredAndDefaultsToSummary() async throws {
            let store = MetricStore()
            let initial = await store.activePane
            #expect(initial == .summary)
            await store.setActivePane(.processes)
            let changed = await store.activePane
            #expect(changed == .processes)
        }
    }
}
