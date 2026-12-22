import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §5.4.5, §13.5 item 14.
    final class NetworkInterfaceReaderTests {
        private func interface(
            _ name: String, loopback: Bool = false, link: UInt64 = 0, bytesIn: UInt64, bytesOut: UInt64
        ) -> NetworkInterface {
            NetworkInterface(
                name: name, isUp: true, isLoopback: loopback, linkBitsPerSecond: link,
                bytesIn: bytesIn, bytesOut: bytesOut, packetsIn: 0, packetsOut: 0, errorsIn: 0, errorsOut: 0
            )
        }

        @Test
        func testRatesPerInterfaceBusiestFirstWithIdentities() throws {
            let previous = [
                interface("en0", link: 10_000_000_000, bytesIn: 1_000, bytesOut: 1_000),
                interface("en1", link: 1_200_000_000, bytesIn: 500, bytesOut: 500),
            ]
            let current = [
                interface("en0", link: 10_000_000_000, bytesIn: 3_000, bytesOut: 1_000),
                interface("en1", link: 1_200_000_000, bytesIn: 20_500, bytesOut: 4_500),
            ]

            let rates = NetworkInterfaceReader.rates(
                previous: previous, current: current, seconds: 2,
                identities: ["en0": NetworkInterfaceIdentity(displayName: "Ethernet", kind: "Ethernet")]
            )

            #expect(rates.map(\.name) == ["en1", "en0"])
            #expect(rates[0].bytesInPerSecond == 10_000)
            #expect(rates[0].bytesOutPerSecond == 2_000)
            #expect(rates[0].label == "en1")
            #expect(rates[1].bytesInPerSecond == 1_000)
            #expect(rates[1].label == "Ethernet (en0)")
            #expect(rates[1].kind == "Ethernet")
            #expect(rates[1].linkBitsPerSecond == 10_000_000_000)
        }

        /// §5.4.2: loopback is never counted, and neither is an interface silent since boot.
        @Test
        func testLoopbackAndSilentInterfacesAreNotCounted() throws {
            let previous = [
                interface("lo0", loopback: true, bytesIn: 100, bytesOut: 100),
                interface("en0", bytesIn: 100, bytesOut: 100),
                interface("en5", bytesIn: 0, bytesOut: 0),
            ]
            let current = [
                interface("lo0", loopback: true, bytesIn: 900, bytesOut: 900),
                interface("en0", bytesIn: 300, bytesOut: 100),
                interface("en5", bytesIn: 0, bytesOut: 0),
            ]

            let rates = NetworkInterfaceReader.rates(previous: previous, current: current, seconds: 1)

            #expect(rates.map(\.name) == ["en0"])
        }

        /// A counter that really is 64 bits wide (an Apple platform binary gets those) is an
        /// ordinary number past 2^32.
        @Test
        func testCountersPastThirtyTwoBitsDoNotWrap() throws {
            let wrap = UInt64(UInt32.max)
            let previous = [interface("en0", bytesIn: wrap - 1_000, bytesOut: 0)]
            let current = [interface("en0", bytesIn: wrap + 1_249_999_000, bytesOut: 0)]

            let rates = NetworkInterfaceReader.rates(previous: previous, current: current, seconds: 1)

            // 1.25 GB in one second is a saturated 10 Gb/s link.
            #expect(rates.first?.bytesInPerSecond == 1_250_000_000)
        }

        /// §5.0.4: an interface that appeared this interval, or whose counter went
        /// backwards, gets no rate this interval.
        @Test
        func testNewAndResetInterfacesAreLeftOutForOneInterval() throws {
            let previous = [interface("en0", bytesIn: 5_000, bytesOut: 5_000)]
            let current = [interface("en0", bytesIn: 100, bytesOut: 5_000), interface("en7", bytesIn: 50, bytesOut: 50)]

            #expect(NetworkInterfaceReader.rates(previous: previous, current: current, seconds: 1).isEmpty)
        }

        /// §5.4.5: what this process is actually handed. The byte counter is truncated to 32
        /// bits, so a busy link takes it past 2^32 and back to a small number. One wrap the
        /// link could have carried is read through, as the rate it was.
        @Test
        func testATruncatedCounterIsReadThroughOneWrap() throws {
            let modulus = NetworkInterfaceReader.byteCounterModulus
            let tenGigabit: UInt64 = 10_000_000_000
            let previous = [interface("en0", link: tenGigabit, bytesIn: modulus - 250_000_000, bytesOut: 4_096)]
            let current = [interface("en0", link: tenGigabit, bytesIn: 1_000_000_000, bytesOut: 8_192)]

            let rates = NetworkInterfaceReader.rates(previous: previous, current: current, seconds: 1)

            #expect(rates.count == 1)
            #expect(rates.first?.bytesInPerSecond == 1_250_000_000)
            #expect(rates.first?.bytesOutPerSecond == 4_096)
        }

        /// A fall that one wrap does not explain is a reset, and a reset has no rate: more
        /// than the link could carry, a link that states no rate, a counter that was already
        /// past 32 bits, or an interval long enough for two wraps.
        @Test
        func testAFallThatIsNotOneWrapIsNotGivenARate() throws {
            let modulus = NetworkInterfaceReader.byteCounterModulus
            let gigabit: UInt64 = 1_000_000_000
            let tenGigabit: UInt64 = 10_000_000_000

            let tooMuch = NetworkInterfaceReader.byteDelta(
                previous: 3_000_000_000, current: 100_000, linkBitsPerSecond: gigabit, seconds: 1)
            #expect(tooMuch == nil)

            let noLinkRate = NetworkInterfaceReader.byteDelta(
                previous: modulus - 1_024, current: 2_048, linkBitsPerSecond: 0, seconds: 1)
            #expect(noLinkRate == nil)

            let alreadyWide = NetworkInterfaceReader.byteDelta(
                previous: modulus + 5_000, current: 1_024, linkBitsPerSecond: tenGigabit, seconds: 1)
            #expect(alreadyWide == nil)

            let twoWrapsPossible = NetworkInterfaceReader.byteDelta(
                previous: modulus - 1_024, current: 2_048, linkBitsPerSecond: tenGigabit, seconds: 5)
            #expect(twoWrapsPossible == nil)

            let oneWrap = NetworkInterfaceReader.byteDelta(
                previous: modulus - 1_024, current: 2_048, linkBitsPerSecond: gigabit, seconds: 0.25)
            #expect(oneWrap == 3_072)

            let ordinary = NetworkInterfaceReader.byteDelta(
                previous: 1_000, current: 5_000, linkBitsPerSecond: 0, seconds: 1)
            #expect(ordinary == 4_000)
        }

        /// The totals a sum is built from keep rising through a wrap, restart on a reset, and
        /// forget an interface that went away.
        @Test
        func testCarriedTotalsRiseThroughAWrapAndRestartOnAReset() throws {
            let modulus = NetworkInterfaceReader.byteCounterModulus
            let tenGigabit: UInt64 = 10_000_000_000
            let start = ContinuousClock().now
            var totals = InterfaceByteTotals()

            let first = totals.extend(
                [interface("en0", link: tenGigabit, bytesIn: modulus - 200_000_000, bytesOut: 1_024)], at: start)
            #expect(first.first?.bytesIn == modulus - 200_000_000)

            let second = totals.extend(
                [interface("en0", link: tenGigabit, bytesIn: 100_000_000, bytesOut: 2_048)],
                at: start.advanced(by: .milliseconds(250)))
            #expect(second.first?.bytesIn == modulus + 100_000_000)
            #expect(second.first?.bytesOut == 2_048)

            let third = totals.extend(
                [interface("en0", link: tenGigabit, bytesIn: 150_000_000, bytesOut: 4_096)],
                at: start.advanced(by: .milliseconds(500)))
            #expect(third.first?.bytesIn == modulus + 150_000_000)

            // Three gigabytes cannot fall away in a quarter of a second on this link: a reset.
            let reset = totals.extend(
                [interface("en0", link: tenGigabit, bytesIn: 1_024, bytesOut: 1_024)],
                at: start.advanced(by: .milliseconds(750)))
            #expect(reset.first?.bytesIn == 1_024)
            #expect(reset.first?.bytesOut == 1_024)

            // An interface that left the list starts again from its own reading when it returns.
            let gone = totals.extend([], at: start.advanced(by: .milliseconds(1_000)))
            #expect(gone.isEmpty)
            let back = totals.extend(
                [interface("en0", link: tenGigabit, bytesIn: 9_216, bytesOut: 9_216)],
                at: start.advanced(by: .milliseconds(1_250)))
            #expect(back.first?.bytesIn == 9_216)
        }

        @Test
        func testZeroIntervalYieldsNoRates() throws {
            let interfaces = [interface("en0", bytesIn: 1, bytesOut: 1)]
            #expect(NetworkInterfaceReader.rates(previous: interfaces, current: interfaces, seconds: 0).isEmpty)
        }

        /// A malformed buffer ends the walk; it never loops and never reads past the end.
        @Test
        func testParseSurvivesEmptyAndMalformedBuffers() throws {
            #expect(NetworkInterfaceReader.parse([], length: 0).isEmpty)
            #expect(NetworkInterfaceReader.parse([UInt8](repeating: 0, count: 512), length: 512).isEmpty)
            #expect(NetworkInterfaceReader.parse([0xFF, 0xFF, 0x05], length: 3).isEmpty)
            // A stated length longer than the buffer that holds it.
            #expect(NetworkInterfaceReader.parse([UInt8](repeating: 0xFF, count: 64), length: 4096).isEmpty)
        }

        /// The name read out of each routing message is the name the kernel gives for the
        /// same index. This is the one check of the `sockaddr_dl` layout the reader relies
        /// on, so it runs against the real table and never falls back.
        @Test
        func testLiveNamesReadFromTheMessageMatchTheKernelsOwn() throws {
            let table = try #require(NetworkInterfaceReader.readTable())
            let embedded = NetworkInterfaceReader.parse(
                table.buffer, length: table.length, embeddedNames: true,
                nameForIndex: { (_: UInt32) -> String? in nil })
            let asked = NetworkInterfaceReader.parse(table.buffer, length: table.length, embeddedNames: false)

            #expect(!embedded.isEmpty)
            #expect(embedded.map(\.name) == asked.map(\.name))
        }

        /// A message with no name the reader can use is named by the kernel instead.
        @Test
        func testEmbeddedNameRejectsWhatIsNotAPlainName() throws {
            // sdl_len, sdl_family (AF_LINK is 18), sdl_index x2, sdl_type, sdl_nlen, sdl_alen, sdl_slen, data.
            let good: [UInt8] = [20, 18, 4, 0, 6, 3, 6, 0, 0x65, 0x6E, 0x30, 1, 2, 3, 4, 5, 6, 0, 0, 0]
            let name = good.withUnsafeBytes { NetworkInterfaceReader.embeddedName($0, at: 0, end: good.count) }
            #expect(name == "en0")

            let wrongFamily: [UInt8] = [20, 2, 4, 0, 6, 3, 6, 0, 0x65, 0x6E, 0x30, 0]
            let family = wrongFamily.withUnsafeBytes { NetworkInterfaceReader.embeddedName($0, at: 0, end: wrongFamily.count) }
            #expect(family == nil)

            let unprintable: [UInt8] = [20, 18, 4, 0, 6, 3, 6, 0, 0x65, 0x00, 0x30, 0]
            let control = unprintable.withUnsafeBytes { NetworkInterfaceReader.embeddedName($0, at: 0, end: unprintable.count) }
            #expect(control == nil)

            let truncated: [UInt8] = [20, 18, 4, 0, 6, 9, 6, 0, 0x65, 0x6E]
            let short = truncated.withUnsafeBytes { NetworkInterfaceReader.embeddedName($0, at: 0, end: truncated.count) }
            #expect(short == nil)

            let empty: [UInt8] = []
            let none = empty.withUnsafeBytes { NetworkInterfaceReader.embeddedName($0, at: 0, end: 0) }
            #expect(none == nil)
        }

        /// The live table agrees with `getifaddrs` about which interfaces exist, and every
        /// Mac has a loopback interface.
        @Test
        func testLiveReadFindsTheLoopbackInterface() throws {
            let interfaces = try #require(NetworkInterfaceReader.readInterfaces())

            #expect(!interfaces.isEmpty)
            #expect(interfaces.contains { $0.isLoopback && $0.name.hasPrefix("lo") })
            #expect(Set(interfaces.map(\.name)).count == interfaces.count)
        }
    }
}
