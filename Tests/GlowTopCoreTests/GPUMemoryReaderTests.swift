import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §5.6.8, §13.5 item 12.
    final class GPUMemoryReaderTests {
        private let gibibyte: UInt64 = 1 << 30

        @Test
        func testInUseAgainstTheMetalLimit() throws {
            let sample = try #require(GPUMemoryReader.compose(
                statistics: [GPUMemoryReader.inUseKey: 12 * gibibyte, GPUMemoryReader.allocatedKey: 14 * gibibyte],
                limitBytes: 48 * gibibyte, limitOverrideMegabytes: 0
            ))

            #expect(sample.inUseBytes == 12 * gibibyte)
            #expect(sample.allocatedBytes == 14 * gibibyte)
            #expect(sample.limitBytes == 48 * gibibyte)
            #expect(abs((sample.fractionOfLimit ?? -1) - 0.25) <= 0.0001)
            #expect(sample.headroomBytes == 36 * gibibyte)
            // Zero is the system default, not an override.
            #expect(sample.limitOverrideMegabytes == nil)
        }

        @Test
        func testARaisedLimitIsReportedAsAnOverride() throws {
            let sample = try #require(GPUMemoryReader.compose(
                statistics: [GPUMemoryReader.inUseKey: gibibyte], limitBytes: 56 * gibibyte,
                limitOverrideMegabytes: 57_344
            ))

            #expect(sample.limitOverrideMegabytes == 57_344)
        }

        /// The GPU can hold more than Metal advises. The fraction says how far past the
        /// figure it is, and the headroom is zero, never a negative number wrapped into a
        /// huge one.
        @Test
        func testOverTheLimitReadsPastOneAndLeavesNoHeadroom() throws {
            let sample = try #require(GPUMemoryReader.compose(
                statistics: [GPUMemoryReader.inUseKey: 50 * gibibyte], limitBytes: 48 * gibibyte,
                limitOverrideMegabytes: nil
            ))

            #expect(sample.fractionOfLimit == 50.0 / 48.0)
            #expect(sample.headroomBytes == 0)
            #expect(sample.overLimitBytes == 2 * gibibyte)
        }

        /// §5.6.8: `iogpu.wired_limit_mb` can change while the app runs. The limit is read
        /// again when it does, and only then.
        @Test
        func testTheLimitIsReadAgainOnlyWhenTheOverrideChanges() throws {
            var limit = GPUMemoryLimit()
            var reads = 0
            var advised: UInt64? = 48 * gibibyte
            let read: () -> UInt64? = {
                reads += 1
                return advised
            }

            let first = limit.current(wiredLimitMegabytes: nil, read: read)
            let again = limit.current(wiredLimitMegabytes: nil, read: read)
            #expect(first == 48 * gibibyte)
            #expect(again == 48 * gibibyte)
            #expect(reads == 1)

            advised = 56 * gibibyte
            let raised = limit.current(wiredLimitMegabytes: 57_344, read: read)
            let raisedAgain = limit.current(wiredLimitMegabytes: 57_344, read: read)
            #expect(raised == 56 * gibibyte)
            #expect(raisedAgain == 56 * gibibyte)
            #expect(reads == 2)

            advised = 48 * gibibyte
            let cleared = limit.current(wiredLimitMegabytes: nil, read: read)
            #expect(cleared == 48 * gibibyte)
            #expect(reads == 3)

            // A Mac with no Metal device is asked once, not once a second.
            var none = GPUMemoryLimit()
            var asked = 0
            let absent: () -> UInt64? = {
                asked += 1
                return nil
            }
            let missing = none.current(wiredLimitMegabytes: nil, read: absent)
            let stillMissing = none.current(wiredLimitMegabytes: nil, read: absent)
            #expect(missing == nil)
            #expect(stillMissing == nil)
            #expect(asked == 1)
        }

        /// No Metal device: the reading still ships, with no fraction and no headroom
        /// rather than a share of a guessed limit.
        @Test
        func testNoLimitMeansNoFraction() throws {
            let missing = try #require(GPUMemoryReader.compose(
                statistics: [GPUMemoryReader.inUseKey: gibibyte], limitBytes: nil, limitOverrideMegabytes: nil
            ))
            #expect(missing.limitBytes == nil)
            #expect(missing.fractionOfLimit == nil)
            #expect(missing.headroomBytes == nil)

            let zero = try #require(GPUMemoryReader.compose(
                statistics: [GPUMemoryReader.inUseKey: gibibyte], limitBytes: 0, limitOverrideMegabytes: nil
            ))
            #expect(zero.limitBytes == nil)
            #expect(zero.fractionOfLimit == nil)
        }

        /// Without the in-use key there is no reading; the allocated figure is not promoted
        /// into its place.
        @Test
        func testMissingInUseKeyYieldsNothing() throws {
            #expect(GPUMemoryReader.compose(
                statistics: [GPUMemoryReader.allocatedKey: gibibyte], limitBytes: 48 * gibibyte,
                limitOverrideMegabytes: nil
            ) == nil)
            #expect(GPUMemoryReader.compose(statistics: [:], limitBytes: nil, limitOverrideMegabytes: nil) == nil)
        }

        @Test
        func testSampleNeverTrapsOnThisMachine() throws {
            switch GPUMemoryReader.sample() {
            case .value(let sample, _):
                if let fraction = sample.fractionOfLimit {
                    #expect(fraction >= 0)
                    #expect(fraction.isFinite)
                }
            case .unavailable(let reason):
                #expect(!reason.isEmpty)
            case .warming:
                Issue.record("GPUMemoryReader has no delta state and must never warm")
            }
        }
    }
}
