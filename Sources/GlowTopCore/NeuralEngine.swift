import Foundation

/// SPEC.md §5.6.4: "the core count in the footer comes from the SoC identification, not from
/// IOReport". IOReport carries no Neural Engine core count on any Mac, so the count is a
/// table keyed on the chip's brand string. One table: the Summary tile's footer and System
/// Info's row read the same rows, so they cannot disagree.
public enum NeuralEngine {
    /// Longer variant names come before their shorter prefix (`M4 Pro` before `M4`): the
    /// brand string of an M4 Pro contains both. A chip that is not listed has no entry, on
    /// purpose. A count is never guessed from a family name.
    static let coreCounts: [(chip: String, cores: Int)] = [
        ("M1 Ultra", 32), ("M1 Max", 16), ("M1 Pro", 16), ("M1", 16),
        ("M2 Ultra", 32), ("M2 Max", 16), ("M2 Pro", 16), ("M2", 16),
        ("M3 Ultra", 32), ("M3 Max", 16), ("M3 Pro", 16), ("M3", 16),
        ("M4 Max", 16), ("M4 Pro", 16), ("M4", 16),
        ("M5 Max", 16),
    ]

    /// `nil` for a chip the table does not list.
    public static func coreCount(chipName: String?) -> Int? {
        guard let chipName else { return nil }
        return coreCounts.first { chipName.contains($0.chip) }?.cores
    }

    /// The Summary tile's footer. A chip the table does not know still names the part it
    /// is measuring; it only leaves the count out.
    public static func footer(chipName: String?) -> String {
        guard chipName != nil else { return "" }
        guard let cores = coreCount(chipName: chipName) else { return "Apple Neural Engine" }
        return "Apple Neural Engine · \(cores) cores"
    }
}
