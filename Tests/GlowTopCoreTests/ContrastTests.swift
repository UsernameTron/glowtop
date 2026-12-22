import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §7.5's 4.5:1 check. Known ratios first, then the measured verdicts for the three
    /// shipped presets recorded as assertions — §7.5 warns and does not block, so the shipped
    /// palettes failing their own check is a fact to pin down here, not a reason to brighten them.
    final class ContrastTests {
        @Test
        func testWhiteOnBlackIs21To1() throws {
            #expect(abs((Contrast.ratio("#FFFFFF", "#000000")!) - (21.0)) <= (0.05))
        }

        @Test
        func testOrderDoesNotMatter() throws {
            #expect(Contrast.ratio("#FFFFFF", "#000000") == Contrast.ratio("#000000", "#FFFFFF"))
        }

        @Test
        func testUnparseableInputYieldsNil() throws {
            #expect(Contrast.ratio("not-a-color", "#000000") == nil)
            #expect(!(Contrast.meetsAA("not-a-color", on: "#000000")))
        }

        /// A known boundary pair: `#767676` on white sits right at 4.5:1 (a commonly-cited WCAG
        /// example), asserted with enough slack for the piecewise transfer function's own rounding.
        @Test
        func testKnownBoundaryPairSitsNear4Point5To1() throws {
            let ratio = Contrast.ratio("#767676", "#FFFFFF")!
            #expect(abs((ratio) - (4.5)) <= (0.05))
        }

        // MARK: - The three shipped presets, measured rather than assumed

        @Test
        func testNeonTextTertiaryAndTextDisabledFailAgainstBackground() throws {
            let neon = Theme.neon
            #expect(!(Contrast.meetsAA(neon.textTertiary, on: neon.background)))
            #expect(!(Contrast.meetsAA(neon.textDisabled, on: neon.background)))
        }

        @Test
        func testClassicGreenTextTertiaryAndTextDisabledFailAgainstBackground() throws {
            let green = Theme.classicGreen
            #expect(!(Contrast.meetsAA(green.textTertiary, on: green.background)))
            #expect(!(Contrast.meetsAA(green.textDisabled, on: green.background)))
        }

        /// Amber Retro's `textTertiary` was chosen to clear 4.5:1 — `textDisabled` was not,
        /// deliberately, same as Neon's and Classic Green's: `—` and `···` are meant to recede.
        @Test
        func testAmberRetroTextTertiaryClearsButTextDisabledDoesNot() throws {
            let amber = Theme.amberRetro
            #expect(Contrast.meetsAA(amber.textTertiary, on: amber.background))
            #expect(!(Contrast.meetsAA(amber.textDisabled, on: amber.background)))
        }

        @Test
        func testAllThreePresetsTextPrimaryClearsAgainstBackground() throws {
            for (name, theme) in Theme.allPresets {
                #expect(Contrast.meetsAA(theme.textPrimary, on: theme.background), Comment(rawValue: name))
            }
        }
    }
}
