import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §13.5 items 1 (wrapped counter), 3 (short interval), 4 (long gap) and 9
    /// (unavailable propagation) for the network provider. The rate arithmetic is a static pure
    /// function so all of this runs without touching a network interface.
    final class NetworkProviderTests {
        private func counters(
            bytesIn: UInt64 = 0, bytesOut: UInt64 = 0,
            packetsIn: UInt64 = 0, packetsOut: UInt64 = 0
        ) -> NetworkProvider.Counters {
            var c = NetworkProvider.Counters()
            c.bytesIn = bytesIn
            c.bytesOut = bytesOut
            c.packetsIn = packetsIn
            c.packetsOut = packetsOut
            c.primaryInterface = "en0"
            c.primaryBytesIn = bytesIn
            c.primaryBytesOut = bytesOut
            return c
        }

        @Test
        func testRatesDivideTheDeltaByElapsedSeconds() throws {
            let sample = NetworkProvider.rates(
                previous: counters(bytesIn: 1000, bytesOut: 500),
                current: counters(bytesIn: 3000, bytesOut: 1500),
                seconds: 2
            )
            #expect(sample?.bytesInPerSecond == 1000)
            #expect(sample?.bytesOutPerSecond == 500)
        }

        @Test
        func testCumulativeTotalsAreReportedUnchanged() throws {
            // §5.4.4 compares these against `netstat -ib`, so they must be the raw counter, not
            // a delta.
            let sample = NetworkProvider.rates(
                previous: counters(bytesIn: 1000),
                current: counters(bytesIn: 3000),
                seconds: 1
            )
            #expect(sample?.totalBytesIn == 3000)
            #expect(sample?.primaryBytesIn == 3000)
            #expect(sample?.primaryInterface == "en0")
        }

        /// §5.0.4 and §5.4.3: `if_data` counters are 32-bit on some interface types and wrap in
        /// about 34 s at 1 Gb/s. A decrease must produce one `.warming`, never a huge rate.
        @Test
        func testWrappedByteCounterIsRejected() throws {
            #expect(NetworkProvider.rates(
                previous: counters(bytesIn: 4_294_967_000),
                current: counters(bytesIn: 12_000),
                seconds: 1
            ) == nil)
        }

        @Test
        func testWrappedPacketCounterIsRejected() throws {
            #expect(NetworkProvider.rates(
                previous: counters(packetsIn: 5000),
                current: counters(packetsIn: 10),
                seconds: 1
            ) == nil)
        }

        @Test
        func testZeroElapsedIsRejectedRatherThanDividedBy() throws {
            #expect(NetworkProvider.rates(
                previous: counters(bytesIn: 0),
                current: counters(bytesIn: 100),
                seconds: 0
            ) == nil)
        }

        @Test
        func testIdleIntervalReportsZeroNotWarming() throws {
            let sample = NetworkProvider.rates(
                previous: counters(bytesIn: 1000),
                current: counters(bytesIn: 1000),
                seconds: 1
            )
            #expect(sample?.bytesInPerSecond == 0, Comment(rawValue: "no traffic is a real reading of zero"))
        }

        // MARK: - Live provider (§13.5 items 3 and 4)

        /// §5.0.3: the first sample of a delta provider establishes the baseline only.
        @Test
        func testFirstSampleWarms() throws {
            var provider = NetworkProvider()
            guard case .warming = provider.sample() else {
                Issue.record(Comment(rawValue: "first sample must be .warming")); return
            }
        }

        /// §13.5 item 3 / §5.0.3 rule 3: two samples closer than 50 ms must not divide by a
        /// near-zero denominator.
        @Test
        func testSecondSampleTakenImmediatelyDoesNotDivideByNearZero() throws {
            var provider = NetworkProvider()
            _ = provider.sample()
            switch provider.sample() {
            case .warming:
                break // acceptable: no held value yet
            case .value(let sample, _):
                #expect(sample.bytesInPerSecond.isFinite)
                #expect(sample.bytesInPerSecond < 1e12, Comment(rawValue: "a near-zero denominator would produce an absurd rate"))
            case .unavailable(let reason):
                Issue.record(Comment(rawValue: "getifaddrs should be available: \(reason)"))
            }
        }

        /// The walk must succeed on any Mac — `getifaddrs` is public and always present, and at
        /// minimum `lo0` exists (which the provider then skips per §5.4.2).
        @Test
        func testCountersReadFromTheRealMachine() throws {
            let counters = try #require(NetworkProvider.readCounters(), Comment(rawValue: "getifaddrs failed"))
            #expect(!(counters.primaryInterface.isEmpty), Comment(rawValue: "a machine with any active interface names a primary"))
            #expect(counters.bytesIn + counters.bytesOut > 0)
        }

        // MARK: - §5.4.1's 64-bit counters

        private func interface(
            _ name: String, bytesIn: UInt64, bytesOut: UInt64, loopback: Bool = false
        ) -> NetworkInterface {
            NetworkInterface(name: name, isUp: true, isLoopback: loopback, linkBitsPerSecond: 0,
                             bytesIn: bytesIn, bytesOut: bytesOut, packetsIn: bytesIn / 1000,
                             packetsOut: bytesOut / 1000, errorsIn: 1, errorsOut: 2)
        }

        @Test
        func testCompositionSumsEveryCountedInterfaceAndNamesThePrimary() throws {
            let counters = NetworkProvider.compose(interfaces: [
                interface("lo0", bytesIn: 9_000_000, bytesOut: 9_000_000, loopback: true),
                interface("en0", bytesIn: 1_000, bytesOut: 2_000),
                interface("en7", bytesIn: 50_000, bytesOut: 70_000),
                interface("awdl0", bytesIn: 0, bytesOut: 0),
            ])
            #expect(counters.bytesIn == 51_000)
            #expect(counters.bytesOut == 72_000)
            #expect(counters.errorsIn == 2, "the silent interface contributes nothing, errors included")
            #expect(counters.errorsOut == 4)
            #expect(counters.primaryInterface == "en7")
            #expect(counters.primaryBytesIn == 50_000)
            #expect(counters.primaryBytesOut == 70_000)
        }

        /// A counter that is 64 bits wide crosses 2^32 between two samples and the rate is an
        /// ordinary number, not one re-warm.
        @Test
        func testACounterCrossingFourGigabytesIsAnOrdinaryRate() throws {
            let wrapPoint = UInt64(UInt32.max)
            let before = NetworkProvider.compose(interfaces: [interface("en7", bytesIn: wrapPoint - 500_000_000, bytesOut: 10)])
            let after = NetworkProvider.compose(interfaces: [interface("en7", bytesIn: wrapPoint + 750_000_000, bytesOut: 10)])
            let sample = try #require(NetworkProvider.rates(previous: before, current: after, seconds: 1))
            #expect(sample.bytesInPerSecond == 1_250_000_000)
            #expect(sample.totalBytesIn == wrapPoint + 750_000_000)
        }

        /// §5.4.5: the counter this process is handed is truncated to 32 bits, so at 10 Gb/s
        /// it wraps about every 3.4 seconds. With the totals carried, the wrap is an ordinary
        /// rate and the busiest interface is still the primary one after it.
        @Test
        func testATruncatedCounterWrapIsAnOrdinaryRateOnceTotalsAreCarried() throws {
            let modulus = NetworkInterfaceReader.byteCounterModulus
            let start = ContinuousClock().now
            var totals = InterfaceByteTotals()
            func reading(wired: UInt64, tunnel: UInt64) -> [NetworkInterface] {
                [
                    NetworkInterface(name: "en0", isUp: true, isLoopback: false, linkBitsPerSecond: 10_000_000_000,
                                     bytesIn: wired, bytesOut: 2_048, packetsIn: 10, packetsOut: 10,
                                     errorsIn: 0, errorsOut: 0),
                    NetworkInterface(name: "utun3", isUp: true, isLoopback: false, linkBitsPerSecond: 0,
                                     bytesIn: tunnel, bytesOut: 1_024, packetsIn: 5, packetsOut: 5,
                                     errorsIn: 0, errorsOut: 0),
                ]
            }

            let first = totals.extend(reading(wired: modulus - 200_000_000, tunnel: 2_000_000_000), at: start)
            let second = totals.extend(reading(wired: 100_000_000, tunnel: 2_000_000_000),
                                       at: start.advanced(by: .milliseconds(250)))
            let before = NetworkProvider.compose(interfaces: first)
            let after = NetworkProvider.compose(interfaces: second)

            let sample = try #require(NetworkProvider.rates(previous: before, current: after, seconds: 0.25))
            #expect(sample.bytesInPerSecond == 1_200_000_000)
            #expect(before.primaryInterface == "en0")
            #expect(after.primaryInterface == "en0", "the raw counter fell below the tunnel's; the carried total did not")
        }

        @Test
        func testCompositionNeverTrapsOnHugeCounters() throws {
            let counters = NetworkProvider.compose(interfaces: [
                interface("en0", bytesIn: UInt64.max, bytesOut: UInt64.max),
                interface("en1", bytesIn: UInt64.max, bytesOut: 5),
            ])
            #expect(!counters.primaryInterface.isEmpty)
        }

        @Test
        func testCompositionOfNothingNamesNoPrimary() throws {
            let counters = NetworkProvider.compose(interfaces: [interface("lo0", bytesIn: 5, bytesOut: 5, loopback: true)])
            #expect(counters == NetworkProvider.Counters())
        }

        /// The fallback walk still answers on a real machine and still skips loopback.
        @Test
        func testTheThirtyTwoBitFallbackStillReads() throws {
            let fallback = try #require(NetworkProvider.readCounters32(), Comment(rawValue: "getifaddrs failed"))
            #expect(fallback.primaryInterface != "lo0")
        }

        /// §5.4.2: loopback is excluded from the summed rates.
        @Test
        func testLoopbackIsExcluded() throws {
            let counters = try #require(NetworkProvider.readCounters())
            #expect(counters.primaryInterface != "lo0")
        }
    }
}
