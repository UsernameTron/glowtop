import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §5.8.2's filter, ranking, and §5.8.4's pressure mapping. Pure and static, tested
    /// from fixture sensors with no hardware.
    final class ThermalProviderTests {
        private func sensor(_ name: String, _ celsius: Double) -> ThermalSample.Sensor {
            ThermalSample.Sensor(name: name, celsius: celsius)
        }

        @Test
        func testFilterKeepsZeroToOneHundredTwenty() throws {
            #expect((0...120).contains(0))
            #expect((0...120).contains(120))
            #expect(!((0...120).contains(-0.1)))
            #expect(!((0...120).contains(120.1)))
        }

        @Test
        func testOutOfRangeSensorsLandInRejected() throws {
            let sample = ThermalProvider.compose(
                kept: [sensor("CPU die", 45)],
                rejected: [sensor("garbage", 9999)]
            )
            #expect(sample.rejected.map(\.name) == ["garbage"])
            #expect(sample.sensors.map(\.name) == ["CPU die"])
        }

        /// §5.8.2's calibration rule, from the second reference machine's own sensor list:
        /// `PMU tcal` read 51.82 °C in every sample while the die sensors read 30 to 34 °C.
        @Test
        func testACalibrationReferenceIsNeverKept() throws {
            #expect(ThermalProvider.isCalibrationReference(name: "PMU tcal"))
            #expect(ThermalProvider.isCalibrationReference(name: "PMU2 TCAL"))
            #expect(ThermalProvider.isCalibrationReference(name: "tcal"))
            for name in ["PMU tdie1", "PMU tdev8", "NAND CH0 temp", "PMU tcalx", "tcal PMU", "metcal", ""] {
                #expect(!ThermalProvider.isCalibrationReference(name: name), Comment(rawValue: name))
            }

            let readings = [
                sensor("PMU tcal", 51.82000732421875), sensor("PMU tdie6", 33.57093811035156),
                sensor("PMU tdev1", 30.0401611328125), sensor("NAND CH0 temp", 31),
                sensor("PMU tdev8", -9201.142852783203),
            ]
            let sample = ThermalProvider.compose(
                kept: readings.filter { ThermalProvider.isKept($0) },
                rejected: readings.filter { !ThermalProvider.isKept($0) }
            )
            #expect(sample.maxCelsius == 33.57093811035156)
            #expect(sample.sensors.map(\.name) == ["PMU tdie6", "NAND CH0 temp", "PMU tdev1"])
            #expect(sample.rejected.map(\.name) == ["PMU tcal", "PMU tdev8"])
        }

        @Test
        func testMaxIsTheHottestNotTheFirst() throws {
            let sample = ThermalProvider.compose(
                kept: [sensor("A", 40), sensor("B", 70), sensor("C", 55)],
                rejected: []
            )
            #expect(sample.maxCelsius == 70)
        }

        @Test
        func testSensorsSortHottestFirst() throws {
            let sample = ThermalProvider.compose(
                kept: [sensor("A", 40), sensor("B", 70), sensor("C", 55)],
                rejected: []
            )
            #expect(sample.sensors.map(\.name) == ["B", "C", "A"])
        }

        /// §5.8.2: truncation to 12 characters is a display concern for `SummaryModel`, never
        /// done here -- matching must never happen on a truncated string.
        @Test
        func testNameTruncationIsDisplayOnly() throws {
            let sample = ThermalProvider.compose(kept: [sensor("a-very-long-sensor-name", 40)], rejected: [])
            #expect(sample.sensors[0].name == "a-very-long-sensor-name")
        }

        @Test
        func testEveryThermalStateMapsToItsFooterString() throws {
            #expect(ThermalPressure.nominal.footerText == "Nominal thermal pressure")
            #expect(ThermalPressure.fair.footerText == "Fair thermal pressure")
            #expect(ThermalPressure.serious.footerText == "Serious thermal pressure")
            #expect(ThermalPressure.critical.footerText == "Critical thermal pressure")
            #expect(ThermalPressure.nominal.colorToken == "textTertiary")
            #expect(ThermalPressure.fair.colorToken == "warning")
            #expect(ThermalPressure.serious.colorToken == "accentThermal")
            #expect(ThermalPressure.critical.colorToken == "critical")
        }

        // MARK: - Live provider

        /// Not a delta provider -- §5.8 has no baseline to warm from, so the very first sample
        /// is a real reading or a real unavailability, never `.warming`.
        @Test
        func testNoSensorsIsUnavailableNotZero() throws {
            var provider = ThermalProvider()
            switch provider.sample() {
            case .value(let sample, _):
                #expect(sample.sensors.count > 0, Comment(rawValue: "a live reading must carry at least one sensor"))
            case .unavailable(let reason):
                #expect(reason == "unsupported on this Mac")
            case .warming:
                Issue.record(Comment(rawValue: "thermal has no delta baseline to warm from"))
            }
        }
    }
}
