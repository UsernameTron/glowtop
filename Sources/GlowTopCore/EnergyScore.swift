import Foundation

/// SPEC.md §4.11: a comparison within one process update, never battery consumption.
public enum EnergyScore {
    public static let title = "Energy score"
    public static let legend = "100 is the highest measured process this update."
    public static let explanation = "Compares the energy increase macOS reported for readable processes during the latest sample interval, normally about one second. A score of 50 is half the highest measured increase. This is not battery percentage or watts. Scores can change when other processes change; filtering the list does not change the scale."
    public static let missingExplanation = "No relative score is available: the reading may be unsupported, waiting for a second sample, or all measured increases may be zero."

    public static func text(_ score: Double?, state: MetricState = .live) -> String {
        guard state == .live || state == .stalled,
              let score, score.isFinite, (0...100).contains(score) else { return Format.unknown }
        let rounded = String(format: "%.1f", score)
        let value = rounded.hasSuffix(".0") ? String(rounded.dropLast(2)) : rounded
        return state == .stalled ? "\(value) · stale" : value
    }

    public static func help(_ score: Double?, state: MetricState) -> String {
        let availability: String
        switch state {
        case .live: availability = score == nil ? missingExplanation : legend
        case .warming: availability = "Waiting for a new energy reading."
        case .stalled: availability = "Last recorded score; readings have stopped updating."
        case .unavailable(let reason): availability = "Energy score unavailable: \(reason)."
        }
        return "\(availability) \(explanation)"
    }
}
