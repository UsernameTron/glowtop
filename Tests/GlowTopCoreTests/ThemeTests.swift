import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §7.2. A token typed one hex digit off draws a colour that looks plausible on a
    /// near-black ground and is wrong in every screenshot from then on — the phase-02 defect
    /// shape, in a table of 21 literals transcribed by hand.
    final class ThemeTests {
        @Test
        func testNeonCarriesEveryTokenInSection72() throws {
            let neon = Theme.neon
            // §7.2's Neon column, re-read from the spec rather than from Theme.swift.
            #expect(neon.background == "#0B0B0F")
            #expect(neon.sidebarBackground == "#0E0E13")
            #expect(neon.cardBackground == "#101017")
            #expect(neon.cardBorder == "#1E1E28")
            #expect(neon.gridline == "#1A1A22")
            #expect(neon.textPrimary == "#F2F2F7")
            #expect(neon.textSecondary == "#8A8A99")
            #expect(neon.textTertiary == "#6E6E7E")
            #expect(neon.textDisabled == "#5A5A68")
            #expect(neon.accentCPU == "#39FF14")
            #expect(neon.accentMemory == "#FF2D95")
            #expect(neon.accentDisk == "#39FF14")
            #expect(neon.accentNetwork == "#0A84FF")
            #expect(neon.accentEnergy == "#FFD60A")
            #expect(neon.accentGPU == "#0A84FF")
            #expect(neon.accentNPU == "#FF453B")
            #expect(neon.accentThermal == "#FF9F0A")
            #expect(neon.accentKernel == "#FF453B")
            #expect(neon.accentClock == "#FF3B30")
            #expect(neon.warning == "#FFD60A")
            #expect(neon.critical == "#FF453B")
        }

        @Test
        func testEveryColourTokenIsSevenCharacterHex() throws {
            for (name, value) in zip(Theme.allTokenNames, Theme.neon.allColorValues) {
                #expect(value.count == 7, Comment(rawValue: "\(name) is \(value)"))
                #expect(value.hasPrefix("#"), Comment(rawValue: "\(name) is \(value)"))
                #expect(value.dropFirst().allSatisfy { $0.isHexDigit && ($0.isNumber || $0.isUppercase) }, Comment(rawValue: "\(name) is \(value) — §7.2 writes hex uppercase"))
            }
        }

        @Test
        func testGlowOpacityAndRadiusAreNumbersNotHex() throws {
            #expect(abs((Theme.neon.glowOpacity) - (0.55)) <= (0.0001))
            #expect(abs((Theme.neon.glowRadius) - (6.0)) <= (0.0001))
        }

        /// Catches a token silently dropped in transcription, which otherwise surfaces as a card
        /// drawn in the default colour and reads as a design choice.
        @Test
        func testAllTokenNamesMatchesStoredPropertyCount() throws {
            #expect(Theme.allTokenNames.count == 22)
            #expect(Theme.neon.allColorValues.count == Theme.allTokenNames.count)
            #expect(Set(Theme.allTokenNames).count == 22, Comment(rawValue: "duplicate token name"))
        }

        @Test
        func testSubscriptResolvesTokenNamesAndRejectsUnknownOnes() throws {
            #expect(Theme.neon["accentKernel"] == "#FF453B")
            #expect(Theme.neon["statusDegraded"] == "#FF9F0A", Comment(rawValue: "phase-05 adds this token — §4.7's health colour"))
            #expect(Theme.neon["accentQuantum"] == nil, Comment(rawValue: "no such token"))
        }

        /// §7.2 gives these no token, and inventing one would put a row in phase-05's editor that
        /// the spec never specified.
        @Test
        func testSpecLiteralsAreNotTokens() throws {
            #expect(!(Theme.allTokenNames.contains("sidebarRule")))
            #expect(SpecLiteralColor.sidebarRule != Theme.neon.cardBorder, Comment(rawValue: "§3.2's #1E1E26 is one digit from cardBorder's #1E1E28"))
        }

        @Test
        func testThemeRoundTripsThroughCodable() throws {
            let data = try JSONEncoder().encode(Theme.neon)
            #expect(try JSONDecoder().decode(Theme.self, from: data) == Theme.neon)
        }
    }
}
