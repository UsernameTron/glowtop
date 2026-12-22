import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §5.11, §13.5 item 11.
    final class FanReaderTests {
        private func compose(_ keys: [String: Double]) -> Result<FanSample, FanReader.Failure> {
            FanReader.compose(read: { keys[$0] })
        }

        /// The wire structure must match the kernel's 80-byte layout exactly, or every read
        /// is garbage. This is the test that fails first on a toolchain that lays it out
        /// differently.
        @Test
        func testWireStructureMatchesTheKernelLayout() throws {
            #expect(MemoryLayout<SMCKeyData>.size == 80)
            #expect(MemoryLayout<SMCKeyData>.offset(of: \.vers) == 4)
            #expect(MemoryLayout<SMCKeyData>.offset(of: \.pLimitData) == 12)
            #expect(MemoryLayout<SMCKeyData>.offset(of: \.keyInfo) == 28)
            #expect(MemoryLayout<SMCKeyData>.offset(of: \.result) == 40)
            #expect(MemoryLayout<SMCKeyData>.offset(of: \.status) == 41)
            #expect(MemoryLayout<SMCKeyData>.offset(of: \.data8) == 42)
            #expect(MemoryLayout<SMCKeyData>.offset(of: \.data32) == 44)
            #expect(MemoryLayout<SMCKeyData>.offset(of: \.bytes) == 48)
            #expect(SMCKeyData.layoutIsValid)
        }

        @Test
        func testKeyAndTypeCodes() throws {
            #expect(SMCConnection.fourCharacterCode("FNum") == 0x464E_756D)
            #expect(SMCConnection.fourCharacterCode("F0Ac") == 0x4630_4163)
            #expect(SMCConnection.fourCharacterCode("Fan") == nil)
            #expect(SMCConnection.fourCharacterCode("TooLong") == nil)
            #expect(SMCConnection.typeName(0x666C_7420) == "flt ")
            #expect(SMCConnection.typeName(0x7569_3820) == "ui8 ")
        }

        @Test
        func testNumberDecoding() throws {
            // 1200.0 as a little-endian IEEE 754 single: 0x44960000.
            #expect(SMCConnection.decodeNumber(type: "flt ", bytes: [0x00, 0x00, 0x96, 0x44]) == 1200)
            // 1200 as big-endian unsigned 14.2 fixed point: 4800 / 4.
            #expect(SMCConnection.decodeNumber(type: "fpe2", bytes: [0x12, 0xC0]) == 1200)
            #expect(SMCConnection.decodeNumber(type: "ui8 ", bytes: [2]) == 2)
            #expect(SMCConnection.decodeNumber(type: "ui16", bytes: [0x04, 0xB0]) == 1200)
            #expect(SMCConnection.decodeNumber(type: "ui32", bytes: [0x00, 0x00, 0x04, 0xB0]) == 1200)
            // A NaN is not a speed.
            #expect(SMCConnection.decodeNumber(type: "flt ", bytes: [0x00, 0x00, 0xC0, 0x7F]) == nil)
            // Wrong length for the type, and a type this reader does not know.
            #expect(SMCConnection.decodeNumber(type: "flt ", bytes: [0x00, 0x00]) == nil)
            #expect(SMCConnection.decodeNumber(type: "ch8*", bytes: [0x41]) == nil)
        }

        @Test
        func testTwoFansWithAndWithoutARange() throws {
            let result = compose([
                "FNum": 2,
                "F0Ac": 1200, "F0Mn": 1000, "F0Mx": 3000,
                "F1Ac": 2000,
            ])

            let sample = try result.get()
            #expect(sample.fans.count == 2)
            #expect(sample.fans[0].rpm == 1200)
            #expect(abs((sample.fans[0].fractionOfRange ?? -1) - 0.1) <= 0.0001)
            #expect(sample.fans[1].minimumRPM == nil)
            // No stated range: never a percentage of a guessed one.
            #expect(sample.fans[1].fractionOfRange == nil)
            #expect(sample.rejected.isEmpty)
            #expect(sample.maxRPM == 2000)
            #expect(abs((sample.maxFractionOfRange ?? -1) - 0.1) <= 0.0001)
        }

        @Test
        func testFractionClampsOutsideTheStatedRange() throws {
            #expect(FanReader.fraction(rpm: 500, minimum: 1000, maximum: 3000) == 0)
            #expect(FanReader.fraction(rpm: 3500, minimum: 1000, maximum: 3000) == 1)
            #expect(FanReader.fraction(rpm: 1500, minimum: 2000, maximum: 2000) == nil)
            #expect(FanReader.fraction(rpm: 1500, minimum: nil, maximum: 3000) == nil)
        }

        /// A Mac that reports zero fans has none; that is the machine, not a fault.
        @Test
        func testZeroFansIsUnsupportedNotMissing() throws {
            #expect(compose(["FNum": 0]) == .failure(FanReader.Failure(reason: "unsupported on this Mac")))
        }

        /// A count no Mac could have is refused before it is turned into an integer, which
        /// would trap on a number that large.
        @Test
        func testAnImpossibleFanCountIsRefusedNotConverted() throws {
            let refused: Result<FanSample, FanReader.Failure> = .failure(FanReader.Failure(reason: "value out of range"))
            #expect(compose(["FNum": 1e30]) == refused)
            #expect(compose(["FNum": .infinity]) == refused)
            #expect(compose(["FNum": -1]) == refused)
            #expect(compose(["FNum": 256]) == refused)
        }

        @Test
        func testMissingCountKeyIsKeyNotPresent() throws {
            #expect(compose([:]) == .failure(FanReader.Failure(reason: "key not present")))
        }

        @Test
        func testCountedFansWithNoSpeedKeyIsKeyNotPresent() throws {
            #expect(compose(["FNum": 2]) == .failure(FanReader.Failure(reason: "key not present")))
        }

        /// A reading outside the plausible range is a decoding error, not a fast fan. It is
        /// named in `rejected` and the other fan still ships.
        @Test
        func testImplausibleSpeedIsRejectedByIndex() throws {
            let sample = try compose(["FNum": 2, "F0Ac": 250_000, "F1Ac": 1800]).get()

            #expect(sample.fans.map(\.index) == [1])
            #expect(sample.rejected == [0])
        }

        /// §13.7.3: the blackout reaches this reader through the same reason every private
        /// provider gives.
        @Test
        func testSampleNeverTrapsOnThisMachine() throws {
            var reader = FanReader()
            switch reader.sample() {
            case .value(let sample, _):
                #expect(!sample.fans.isEmpty)
                #expect(sample.fans.allSatisfy { FanReader.rpmRange.contains($0.rpm) })
            case .unavailable(let reason):
                #expect(!reason.isEmpty)
            case .warming:
                Issue.record("FanReader has no delta state and must never warm")
            }
        }
    }
}
