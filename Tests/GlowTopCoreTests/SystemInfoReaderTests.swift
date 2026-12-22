import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §9.2's parsers, all pure and run from fixture inputs -- no sysctl, no IOKit, no
    /// live process in this file.
    final class SystemInfoReaderTests {
        // MARK: - Kernel version

        @Test
        func testKernelVersionIsFirstLineOnly() throws {
            let raw = "Darwin Kernel Version 25.6.0: Mon Jul 1 00:00:00 PDT 2026\n" +
                "root:xnu-1234.56.7~1/RELEASE_ARM64_T6031\n"
            #expect(SystemInfoReader.firstLine(raw) == "Darwin Kernel Version 25.6.0: Mon Jul 1 00:00:00 PDT 2026")
        }

        // MARK: - Uptime

        @Test
        func testUptimeFromFixtureBoottime() throws {
            let now = Date(timeIntervalSince1970: 1_000_000)
            let boot = now.addingTimeInterval(-3700) // 1h 1m 40s ago
            #expect(SystemInfoReader.uptimeText(bootDate: boot, now: now) == "1h 1m")
        }

        // MARK: - Core split

        /// §9.2's "Total cores" row is the topology's own text (§5.1.4): the classic pair
        /// reads as it always did, and a chip with other tiers is named as macOS names it.
        @Test
        func testCoreSplitRendersSpecString() throws {
            let classic = HardwareTopology.legacy(logicalCores: 14, performanceCores: 10)
            #expect(classic.coreSplitText == "14 (10 performance, 4 efficiency)")

            let studio = HardwareTopology.make(
                logicalCores: 18,
                levels: [
                    .init(name: "Super", logicalCores: 6, coresPerCluster: 6),
                    .init(name: "Performance", logicalCores: 12, coresPerCluster: 6),
                ],
                deviceTree: []
            )
            #expect(studio.coreSplitText == "18 (6 super, 12 performance)")
        }

        // MARK: - Swap (§5.2.3's existing composition, passed in rather than re-read)

        @Test
        func testSwapParsesFromFixtureXswUsage() throws {
            var reader = SystemInfoReader()
            let memory = MemorySample(
                resident: 0, reclaimable: 0, free: 0, total: 100, active: 0, wired: 0,
                compressed: 0, swapUsed: 123_456_789, pageSize: 16384,
                inactive: 0, purgeable: 0, speculative: 0, cached: 0
            )
            let live = reader.liveRows(memory: memory, health: [], frameRate: nil)
            let swapRow = live.memoryAndStorage.first(where: { $0.label == "Swap used" })
            #expect(swapRow?.value == Format.bytes(123_456_789))
        }

        // MARK: - §9.2's Frame rate row

        @Test
        func testFrameRateTextTruncatesAgeAndRoundsRate() throws {
            let sampledAt = Date(timeIntervalSince1970: 1_000_000)
            #expect(SystemInfoReader.frameRateText(fps: 99.94, sampledAt: sampledAt,
                                               now: sampledAt.addingTimeInterval(14.6)) == "99.9 fps · Summary, 14 s ago")
        }

        @Test
        func testFrameRateTextUsesDurationFormatPastOneMinute() throws {
            let sampledAt = Date(timeIntervalSince1970: 1_000_000)
            #expect(SystemInfoReader.frameRateText(fps: 60, sampledAt: sampledAt,
                                               now: sampledAt.addingTimeInterval(75)) == "60.0 fps · Summary, 1m 15s ago")
        }

        /// The row that proves "render what is available" rather than "render nothing": with no
        /// memory sample yet, the three memory rows read `—` and Uptime still populates.
        @Test
        func testLiveRowsRenderWithoutMemorySample() throws {
            var reader = SystemInfoReader()
            let live = reader.liveRows(memory: nil, health: [], frameRate: nil)

            for label in ["Memory allocation", "Swap used"] {
                let row = live.memoryAndStorage.first(where: { $0.label == label })
                #expect(row?.value == Format.unknown, Comment(rawValue: "\(label) should read \(Format.unknown)"))
                #expect(row?.colorToken == nil, Comment(rawValue: "\(label) should carry no colour when there is no reading"))
            }

            let frameRate = live.glowTop.first(where: { $0.label == "Frame rate" })
            #expect(frameRate?.value == Format.unknown)

            #expect(live.uptime.value != Format.unknown, Comment(rawValue: "Uptime does not depend on the memory sample and must still render"))
        }

        @Test
        func testMissingPressureRowIsExplicitlyUnknownRatherThanHealthy() throws {
            var reader = SystemInfoReader()
            let live = reader.liveRows(memory: nil, health: [], frameRate: nil)
            let pressure = live.memoryAndStorage.first { $0.label == "Memory pressure" }
            #expect(pressure?.value == "Waiting for memory reading")
            #expect(pressure?.colorToken == "textDisabled")
        }

        // MARK: - Providers row

        @Test
        func testProvidersTextCountsHealthyAndUnavailable() throws {
            let health: [ProviderHealth] = [
                ProviderHealth(id: .cpu, state: .live),
                ProviderHealth(id: .gpu, state: .unavailable(reason: "private APIs disabled")),
            ]
            #expect(SystemInfoReader.providersText(health) == "1 healthy · 1 unavailable")
            #expect(SystemInfoReader.providersTooltip(health) == "gpu: private APIs disabled")
        }
    }
}
