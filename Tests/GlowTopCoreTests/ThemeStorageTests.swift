import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §7.4, in full: §13.5 item 8's own list, plus what phase-05 adds to it.
    final class ThemeStorageTests {
        /// A full, valid custom theme where every token is a distinct, non-Neon value, so a test
        /// that drops or corrupts one token can tell whether the *others* survived.
        private func distinctFields() -> [String: Any] {
            var fields: [String: Any] = [:]
            for (index, name) in Theme.allTokenNames.enumerated() {
                fields[name] = String(format: "#%06X", index + 1)
            }
            fields["glowOpacity"] = 0.42
            fields["glowRadius"] = 12.0
            return fields
        }

        @Test
        func testMissingTokenTakesNeonsValue() throws {
            var fields = distinctFields()
            fields.removeValue(forKey: "statusDegraded")
            let data = try JSONSerialization.data(withJSONObject: fields)

            let (theme, presetName) = ThemeStorage.theme(presetName: "Custom", customTokensJSON: data, version: 1)

            #expect(presetName == "Custom")
            #expect(theme.statusDegraded == Theme.neon.statusDegraded, Comment(rawValue: "missing token takes Neon's value"))
            for (index, name) in Theme.allTokenNames.enumerated() where name != "statusDegraded" {
                #expect(theme[name] == String(format: "#%06X", index + 1), Comment(rawValue: "\(name) should survive"))
            }
        }

        @Test
        func testMalformedHexFallsBackWithoutThrowing() throws {
            var fields = distinctFields()
            fields["accentCPU"] = "not-a-color"
            let data = try JSONSerialization.data(withJSONObject: fields)

            let (theme, presetName) = ThemeStorage.theme(presetName: "Custom", customTokensJSON: data, version: 1)

            #expect(presetName == "Custom")
            #expect(theme.accentCPU == Theme.neon.accentCPU, Comment(rawValue: "malformed hex takes Neon's value for that token"))
            #expect(theme.accentMemory == "#00000B", Comment(rawValue: "an unrelated token is unaffected"))
        }

        @Test
        func testUnknownPresetNameYieldsNeon() throws {
            let (theme, presetName) = ThemeStorage.theme(presetName: "Nonexistent", customTokensJSON: nil, version: 1)
            #expect(theme == Theme.neon)
            #expect(presetName == "Neon")
        }

        @Test
        func testMissingPresetNameYieldsNeon() throws {
            let (theme, presetName) = ThemeStorage.theme(presetName: nil, customTokensJSON: nil, version: nil)
            #expect(theme == Theme.neon)
            #expect(presetName == "Neon")
        }

        /// A known preset name ignores `customTokensJSON` — §7.4: custom tokens are written only
        /// when the name is `"Custom"`.
        @Test
        func testKnownPresetNameIgnoresCustomTokensJSON() throws {
            let data = try JSONSerialization.data(withJSONObject: distinctFields())
            let (theme, presetName) = ThemeStorage.theme(
                presetName: "Classic Green", customTokensJSON: data, version: 1
            )
            #expect(theme == Theme.classicGreen)
            #expect(presetName == "Classic Green")
        }

        @Test
        func testCustomRoundTripsLosslessly() throws {
            let data = try JSONSerialization.data(withJSONObject: distinctFields())
            let (theme, presetName) = ThemeStorage.theme(presetName: "Custom", customTokensJSON: data, version: 1)

            #expect(presetName == "Custom")
            for (index, name) in Theme.allTokenNames.enumerated() {
                #expect(theme[name] == String(format: "#%06X", index + 1), Comment(rawValue: name))
            }
            #expect(abs((theme.glowOpacity) - (0.42)) <= (0.0001))
            #expect(abs((theme.glowRadius) - (12.0)) <= (0.0001))
        }

        @Test
        func testFutureVersionYieldsNeon() throws {
            let data = try JSONSerialization.data(withJSONObject: distinctFields())
            let (theme, presetName) = ThemeStorage.theme(
                presetName: "Custom", customTokensJSON: data, version: ThemeStorage.currentVersion + 1
            )
            #expect(theme == Theme.neon, Comment(rawValue: "a future schema version reads as Neon rather than misreading it"))
            #expect(presetName == "Neon")
        }

        @Test
        func testCustomWithMalformedJSONYieldsNeon() throws {
            let data = Data("not json".utf8)
            let (theme, presetName) = ThemeStorage.theme(presetName: "Custom", customTokensJSON: data, version: 1)
            #expect(theme == Theme.neon)
            #expect(presetName == "Neon")
        }

        @Test
        func testCustomWithAbsentJSONYieldsNeon() throws {
            let (theme, presetName) = ThemeStorage.theme(presetName: "Custom", customTokensJSON: nil, version: 1)
            #expect(theme == Theme.neon)
            #expect(presetName == "Neon")
        }

        @Test
        func testUnknownExtraKeyIsIgnored() throws {
            var fields = distinctFields()
            fields["accentQuantum"] = "#FFFFFF"
            let data = try JSONSerialization.data(withJSONObject: fields)

            let (theme, presetName) = ThemeStorage.theme(presetName: "Custom", customTokensJSON: data, version: 1)

            #expect(presetName == "Custom")
            #expect(theme.accentCPU == "#00000A")
        }
    }
}
