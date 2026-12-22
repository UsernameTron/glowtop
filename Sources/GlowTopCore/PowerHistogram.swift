import Foundation

/// SPEC.md §5.6.3. The power-management group's `Energy` histograms: for each CPU cluster,
/// how many of the sampler's readings fell in each of 32 power bins (`2W`, `4W`, up to
/// `64W`; `0.250W` steps for a cluster's SRAM rail).
///
/// On the second reference machine, on macOS 27.2, the `Energy Model` counters did not
/// advance for this project's probe in 50 sampled seconds, and these histograms did. That
/// they can stand in for the counter is how two public monitors (mactop and macmon, both
/// MIT) read macOS 27. The arithmetic here is this project's own and differs from theirs:
/// it was fitted to what that machine printed on 2026-12-22, and §5.6.3 records the fit.
public enum PowerHistogram {
    /// `PMP`, or `PMP` followed by digits: `PMP0` on the second reference machine.
    public static func isManagementGroup(_ group: String) -> Bool {
        guard group.hasPrefix("PMP") else { return false }
        return group.dropFirst(3).allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// A CPU cluster's histogram: one capital letter, `ACC`, digits or none, and ` SRAM` or
    /// not. `PACC`, `MACC0`, `MACC1 SRAM` on the second reference machine; never `AGX`.
    public static func isClusterChannel(name: String) -> Bool {
        var core = Substring(name)
        if core.hasSuffix(" SRAM") { core = core.dropLast(5) }
        let characters = Array(core)
        guard characters.count >= 4,
              characters[0].isASCII, characters[0].isLetter, characters[0].isUppercase,
              String(characters[1...3]) == "ACC"
        else { return false }
        return characters.dropFirst(4).allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// A bin's label in watts: `0.250W` is 0.25, `   1W` is 1. `nil` for any other state name.
    public static func binWatts(_ label: String) -> Double? {
        let trimmed = label.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix("W"), let value = Double(String(trimmed.dropLast())),
              value.isFinite, value >= 0
        else { return nil }
        return value
    }

    /// How often the sampler reads a block that is powered: 72 MHz over 2^14, about
    /// 4394.5 times a second. Measured, not documented: six fully busy cores on the second
    /// reference machine gave 111,999 readings in 25.4845 s, which is 4394.8 a second, and
    /// a block that is off part of the time gives proportionally fewer.
    public static let samplesPerSecond = 72_000_000.0 / 16_384.0

    /// Readings beyond the cadence by more than this mean the cadence is not this Mac's,
    /// and the estimate is refused. One second on the reference machine strayed 0.2 %.
    public static let cadenceTolerance = 0.05

    public struct Estimate: Equatable, Sendable {
        public let watts: Double
        /// How many readings the estimate rests on. None at all is a block that was off.
        public let samples: UInt64

        public init(watts: Double, samples: UInt64) {
            self.watts = watts
            self.samples = samples
        }
    }

    /// Mean power over `seconds`, from one histogram's change over those seconds.
    ///
    /// Each reading counts as the middle of its bin, a label being taken as the bin's upper
    /// edge and the first bin as starting at zero. The sum is divided by the readings a block powered
    /// for the whole interval would have given, not by the readings there were: a block
    /// that was off for nine tenths of a second gives a tenth of the readings and drew a
    /// tenth of the power. Dividing by the readings there were, as the mean above does,
    /// reports what the block drew while it was on.
    ///
    /// `nil` when the states are not rising power bins, the interval is not usable, or
    /// there are more readings than the cadence allows.
    public static func sampledWatts(
        states: [(name: String, residency: UInt64)], seconds: Double
    ) -> Estimate? {
        guard seconds > 0, seconds.isFinite, states.count >= 2 else { return nil }
        var lower = 0.0
        var readings: UInt64 = 0
        var weighted = 0.0
        for state in states {
            guard let upper = binWatts(state.name), upper > lower else { return nil }
            let (sum, overflowed) = readings.addingReportingOverflow(state.residency)
            guard !overflowed else { return nil }
            readings = sum
            weighted += (lower + upper) / 2 * Double(state.residency)
            lower = upper
        }
        let slots = samplesPerSecond * seconds
        guard Double(readings) <= slots * (1 + cadenceTolerance) else { return nil }
        return Estimate(watts: weighted / slots, samples: readings)
    }

    /// The mean of the bin labels over the readings there were. With `firstBinAsZero` the
    /// first bin, where a cluster at rest sits, weighs in at 0 W instead of its label: the
    /// reading the two public monitors take. Printed by `glowtop-probe power-sources` for
    /// comparison and read by nothing else: it is what a block drew while it was on, and
    /// for a block that is mostly off it ran 13 times and more above the one live energy
    /// counter on the reference machine (§5.6.3). `nil` unless there are at least two
    /// states, every one of them a bin, and some residency to weigh.
    public static func meanWatts(
        states: [(name: String, residency: UInt64)], firstBinAsZero: Bool
    ) -> Double? {
        guard states.count >= 2 else { return nil }
        var total = 0.0
        var weighted = 0.0
        for (index, state) in states.enumerated() {
            guard let watts = binWatts(state.name) else { return nil }
            let residency = Double(state.residency)
            total += residency
            if !(firstBinAsZero && index == 0) { weighted += watts * residency }
        }
        return total > 0 ? weighted / total : nil
    }
}
