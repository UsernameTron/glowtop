import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §13.5 item 7: "every row of §4.9's table is a test case."
    final class FormattingTests {
        @Test
        func testPercentage() throws {
            #expect(Format.percent(points: 0) == "0.0%")
            #expect(Format.percent(points: 7.3) == "7.3%")
            #expect(Format.percent(points: 100) == "100.0%")
            #expect(Format.percent(fraction: 0.073) == "7.3%")
            #expect(Format.percent(fraction: 1.0) == "100.0%")
        }

        /// §5.5.2: a process saturating all 14 cores reads 1400 % and the UI shows it unchanged.
        @Test
        func testPercentageDoesNotClampAboveOneHundred() throws {
            #expect(Format.percent(points: 1400) == "1400.0%")
        }

        @Test
        func testByteSizes() throws {
            #expect(Format.bytes(512 * 1024) == "512 KB")
            #expect(Format.bytes(UInt64(18.4 * 1024 * 1024 * 1024)) == "18.4 GB")
            #expect(Format.bytes(128 * 1024 * 1024 * 1024) == "128 GB")
        }

        @Test
        func testByteSizesBelowGigabyteCarryNoDecimal() throws {
            #expect(Format.bytes(0) == "0 B")
            #expect(Format.bytes(999) == "999 B")
            #expect(Format.bytes(4 * 1024 * 1024) == "4 MB")
        }

        /// §4.9 is explicit that base-1024 with KB/MB/GB labels is deliberate, chosen to match
        /// Activity Monitor on the same screen. 1024 bytes is 1 KB here, never 1.024 KB.
        @Test
        func testByteSizesAreBaseTenTwentyFourNotBaseOneThousand() throws {
            #expect(Format.bytes(1024) == "1 KB")
            #expect(Format.bytes(1000) == "1000 B")
        }

        @Test
        func testByteRates() throws {
            #expect(Format.byteRate(948) == "948 B/s")
            #expect(Format.byteRate(12.4 * 1024 * 1024) == "12.4 MB/s")
        }

        /// "auto-scaled to keep 1–999 in the mantissa" (§4.9).
        @Test
        func testByteRateMantissaStaysInRange() throws {
            #expect(Format.byteRate(0) == "0 B/s")
            #expect(Format.byteRate(1023) == "1023 B/s")
            #expect(Format.byteRate(1024) == "1 KB/s")
            #expect(Format.byteRate(3.1 * 1024 * 1024 * 1024) == "3.1 GB/s")
        }

        @Test
        func testTemperatureUsesANonBreakingSpace() throws {
            #expect(Format.temperature(celsius: 37.5) == "37.5\u{00A0}°C")
            #expect(!(Format.temperature(celsius: 37.5).contains(" ")), Comment(rawValue: "must not contain a plain space"))
        }

        @Test
        func testPower() throws {
            #expect(Format.power(watts: 8.4) == "8.4 W")
            #expect(Format.power(watts: 0) == "0.0 W")
        }

        @Test
        func testFrequency() throws {
            #expect(Format.frequency(megahertz: 600) == "600 MHz")
            #expect(Format.frequency(megahertz: 4050) == "4.05 GHz")
        }

        /// The boundary §4.9 names: below 1000 is MHz, at or above is GHz.
        @Test
        func testFrequencyBoundary() throws {
            #expect(Format.frequency(megahertz: 999) == "999 MHz")
            #expect(Format.frequency(megahertz: 1000) == "1.00 GHz")
        }

        @Test
        func testDuration() throws {
            #expect(Format.duration(seconds: 100_800) == "1d 4h")
            #expect(Format.duration(seconds: 15_120) == "4h 12m")
            #expect(Format.duration(seconds: 750) == "12m 30s")
            #expect(Format.duration(seconds: 30.4) == "30.4s")
        }

        @Test
        func testDurationBoundaries() throws {
            #expect(Format.duration(seconds: 0) == "0.0s")
            #expect(Format.duration(seconds: 59.9) == "59.9s")
            #expect(Format.duration(seconds: 60) == "1m 0s")
            #expect(Format.duration(seconds: 3600) == "1h 0m")
            #expect(Format.duration(seconds: 86_400) == "1d 0h")
        }

        @Test
        func testCountGroupsWithThinSpacesAboveNineThousandNineHundredNinetyNine() throws {
            #expect(Format.count(1138) == "1138")
            #expect(Format.count(12_400) == "12\u{2009}400")
        }

        @Test
        func testCountGroupingBoundary() throws {
            #expect(Format.count(9999) == "9999")
            #expect(Format.count(10_000) == "10\u{2009}000")
            #expect(Format.count(1_234_567) == "1\u{2009}234\u{2009}567")
        }

        @Test
        func testUnknownIsAnEmDash() throws {
            #expect(Format.unknown == "—")
        }

        /// A monitor that reads `18,4 GB` in one locale and `18.4 GB` in another has two
        /// presentations of one number; §4.9 is one set of rules applied everywhere.
        @Test
        func testFormattingIsLocaleIndependent() throws {
            #expect(Format.bytes(UInt64(18.4 * 1024 * 1024 * 1024)) == "18.4 GB")
            #expect(Format.percent(points: 7.3) == "7.3%")
            #expect(!(Format.bytes(128 * 1024 * 1024 * 1024).contains(",")))
        }

        /// Link speeds are quoted base 1000, unlike every byte figure in §4.9.
        @Test
        func testLinkSpeedIsBase1000AndDropsATrailingZero() throws {
            #expect(Format.linkSpeed(bitsPerSecond: 10_000_000_000) == "10 Gb/s")
            #expect(Format.linkSpeed(bitsPerSecond: 2_500_000_000) == "2.5 Gb/s")
            #expect(Format.linkSpeed(bitsPerSecond: 1_000_000_000) == "1 Gb/s")
            #expect(Format.linkSpeed(bitsPerSecond: 866_700_000) == "866.7 Mb/s")
            #expect(Format.linkSpeed(bitsPerSecond: 100_000_000) == "100 Mb/s")
            #expect(Format.linkSpeed(bitsPerSecond: 56_000) == "56 kb/s")
            #expect(Format.linkSpeed(bitsPerSecond: 300) == "300 b/s")
        }

        @Test
        func testFanSpeedIsWholeRevolutions() throws {
            #expect(Format.fanSpeed(rpm: 1319.6) == "1320 rpm")
            #expect(Format.fanSpeed(rpm: 0) == "0 rpm")
            #expect(Format.fanSpeed(rpm: -3) == "0 rpm")
        }
    }
}
