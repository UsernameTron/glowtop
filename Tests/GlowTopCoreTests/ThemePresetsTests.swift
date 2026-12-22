import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §7.2's Classic Green column and the phase-05 plan's Amber Retro table, transcribed
    /// by hand into `ThemePresets.swift` — the exact defect shape `ThemeTests` already guards
    /// against for Neon, one preset over.
    final class ThemePresetsTests {
        private static let allThemes: [(name: String, theme: Theme)] = Theme.allPresets

        @Test
        func testEveryPresetCarriesEveryTokenAsSevenCharacterUppercaseHex() throws {
            for (name, theme) in Self.allThemes {
                for (token, value) in zip(Theme.allTokenNames, theme.allColorValues) {
                    #expect(value.count == 7, Comment(rawValue: "\(name).\(token) is \(value)"))
                    #expect(value.hasPrefix("#"), Comment(rawValue: "\(name).\(token) is \(value)"))
                    #expect(value.dropFirst().allSatisfy { $0.isHexDigit && ($0.isNumber || $0.isUppercase) }, Comment(rawValue: "\(name).\(token) is \(value) — hex is written uppercase"))
                }
            }
        }

        /// The plan's "Amber Retro, defined" table, row for row.
        @Test
        func testAmberRetroMatchesThePlanTable() throws {
            let amber = Theme.amberRetro
            #expect(amber.background == "#0F0B00")
            #expect(amber.sidebarBackground == "#140E00")
            #expect(amber.cardBackground == "#1A1200")
            #expect(amber.cardBorder == "#3A2A00")
            #expect(amber.gridline == "#2A1E00")
            #expect(amber.textPrimary == "#FFB000")
            #expect(amber.textSecondary == "#C88600")
            #expect(amber.textTertiary == "#A87000")
            #expect(amber.textDisabled == "#7A5200")
            #expect(amber.accentCPU == "#FFB000")
            #expect(amber.accentMemory == "#FFB000")
            #expect(amber.accentDisk == "#FFB000")
            #expect(amber.accentNetwork == "#FFB000")
            #expect(amber.accentEnergy == "#FFB000")
            #expect(amber.accentGPU == "#FFB000")
            #expect(amber.accentNPU == "#FFB000")
            #expect(amber.accentThermal == "#FFB000")
            #expect(amber.accentKernel == "#B37A00")
            #expect(amber.accentClock == "#FFB000")
            #expect(amber.warning == "#FFD60A")
            #expect(amber.critical == "#FF453B")
            #expect(amber.statusDegraded == "#FF9F0A")
            #expect(abs((amber.glowOpacity) - (0.70)) <= (0.0001))
            #expect(abs((amber.glowRadius) - (8.0)) <= (0.0001))
        }

        /// §7.2's Classic Green column.
        @Test
        func testClassicGreenMatchesSection72() throws {
            let green = Theme.classicGreen
            #expect(green.background == "#000000")
            #expect(green.textPrimary == "#33FF33")
            #expect(green.accentCPU == "#33FF33")
            #expect(green.accentMemory == "#33FF33")
            #expect(green.accentKernel == "#1F7A1F")
            #expect(green.warning == "#FFD60A")
            #expect(green.critical == "#FF453B")
            #expect(abs((green.glowOpacity) - (0.75)) <= (0.0001))
            #expect(abs((green.glowRadius) - (8.0)) <= (0.0001))
        }

        /// The alarm tokens stay red/yellow/orange in every preset — a thermal alarm rendered in
        /// the palette's own colour is not an alarm.
        @Test
        func testAlarmTokensAreIdenticalAcrossAllPresets() throws {
            for (name, theme) in Self.allThemes {
                #expect(theme.warning == "#FFD60A", Comment(rawValue: "\(name).warning"))
                #expect(theme.critical == "#FF453B", Comment(rawValue: "\(name).critical"))
                #expect(theme.statusDegraded == "#FF9F0A", Comment(rawValue: "\(name).statusDegraded"))
            }
        }

        /// The one-chart separability rule: the kernel series must stay distinguishable from
        /// utilization even in a monochrome preset.
        @Test
        func testAccentKernelDiffersFromAccentCPUInEveryPreset() throws {
            for (name, theme) in Self.allThemes {
                #expect(theme.accentKernel != theme.accentCPU, Comment(rawValue: name))
            }
        }

        @Test
        func testAllPresetsListsMenuOrder() throws {
            #expect(Theme.allPresets.map(\.name) == ["Neon", "Classic Green", "Amber Retro"])
        }
    }
}
