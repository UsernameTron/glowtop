import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    final class EnergyScoreTests {
        @Test
        func testMaximumIsRelativeEvenForTinyOrTiedReadings() throws {
            #expect(ProcessProvider.energyImpact(deltas: [1: 1, 2: 1]) == [1: 100, 2: 100])
            let scores = ProcessProvider.energyImpact(deltas: [1: 2, 2: 1, 3: 0])
            #expect(scores == [1: 100, 2: 50, 3: 0])
            #expect(scores.values.reduce(0, +) > 100)
            #expect(ProcessProvider.energyImpact(deltas: [1: 0, 2: 0]).isEmpty)
        }

        @Test
        func testScoreHasNoPercentSignAndDistinguishesZeroFromUnknown() throws {
            #expect(EnergyScore.text(100) == "100")
            #expect(EnergyScore.text(12.3) == "12.3")
            #expect(EnergyScore.text(0) == "0")
            #expect(EnergyScore.text(nil) == Format.unknown)
            #expect(EnergyScore.text(.nan) == Format.unknown)
            #expect(!(EnergyScore.text(100).contains("%")))
        }

        @Test
        func testStaleAndUnavailableAreNeverCurrentScores() throws {
            #expect(EnergyScore.text(100, state: .stalled) == "100 · stale")
            #expect(EnergyScore.text(100, state: .warming) == Format.unknown)
            #expect(EnergyScore.text(100, state: .unavailable(reason: "permission denied")) == Format.unknown)
            #expect(EnergyScore.help(100, state: .unavailable(reason: "permission denied")).contains("permission denied"))
        }

        @Test
        func testFilteringDoesNotRenormalizeAndStateReachesPresentation() throws {
            let sample = ProcessSample(rows: [
                ProcessRow(pid: 1, name: "largest", cpuPercent: 0, residentBytes: 0, threadCount: 1, energyImpact: 100),
                ProcessRow(pid: 2, name: "half", cpuPercent: 0, residentBytes: 0, threadCount: 1, energyImpact: 50)
            ], totalCount: 2, inspectableCount: 2, enumerationMilliseconds: 1)
            let filtered = ProcessesModel.project(sample, sort: .energy, ascending: false, search: "half")
            #expect(filtered.rows.map(\.energyText) == ["50"])
            let stale = ProcessesModel.project(sample, sort: .energy, ascending: false, search: "half", state: .stalled)
            #expect(stale.rows.map(\.energyText) == ["50 · stale"])
            #expect(stale.rows[0].energyHelp.contains("Last recorded score"))
            #expect(stale.rows[0].energyHelp.contains("not battery percentage or watts"))
        }
    }
}
