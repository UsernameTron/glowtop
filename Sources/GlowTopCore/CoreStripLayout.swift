import Foundation

/// SPEC.md §4.3.2: where each mark of the per-core strip sits, for a strip of a given
/// width. Pure arithmetic, so the rule is tested without a window.
///
/// Cores are drawn in clusters: a small gap between two cores of one cluster, a larger one
/// between clusters, so eighteen marks read as three sets of six and not as one row of
/// eighteen. The strip always spans the full width it is given. Doubles, as everywhere in
/// Core: nothing here imports CoreGraphics.
public struct CoreStripLayout: Sendable, Equatable {
    /// The gap between two marks of one cluster.
    public static let cellGap: Double = 2
    /// The gap between two clusters.
    public static let groupGap: Double = 10
    /// Below this, cluster gaps are given up so the marks keep what width there is.
    public static let minimumCellWidth: Double = 8

    /// Every mark is this wide.
    public let cellWidth: Double
    /// Per display position: the mark's left edge, from the strip's left edge.
    public let offsets: [Double]

    public init(cellWidth: Double, offsets: [Double]) {
        self.cellWidth = cellWidth
        self.offsets = offsets
    }

    /// The strip for `groupSizes` clusters in display order.
    ///
    /// The mark's width is rounded down to half a point, so a window being dragged wider
    /// asks for a new mark only every few points and the marks stay on pixel boundaries at
    /// 2x. What rounding leaves over goes to the cluster gaps, or to the gaps between
    /// marks when there is one cluster.
    public static func make(width: Double, groupSizes: [Int]) -> CoreStripLayout {
        let sizes = groupSizes.filter { $0 > 0 }
        let count = sizes.reduce(0, +)
        guard count > 0, width.isFinite, width > 0 else {
            return CoreStripLayout(cellWidth: 0, offsets: [])
        }
        let cells = Double(count)
        let outerGaps = Double(sizes.count - 1)
        let innerGaps = Double(count - sizes.count)
        var gapInside = cellGap
        var gapBetween = groupGap

        let free = width - innerGaps * cellGap - outerGaps * groupGap
        var cell = (free / cells * 2).rounded(.down) / 2
        if cell < minimumCellWidth {
            // More cores than the width holds with cluster gaps: every gap is the small
            // one and the marks share what is left, as the strip did before clusters.
            gapBetween = cellGap
            cell = Swift.max(1, (width - (cells - 1) * cellGap) / cells)
        } else {
            let used = cells * cell + innerGaps * cellGap + outerGaps * groupGap
            let spare = Swift.max(0, width - used)
            if outerGaps > 0 {
                gapBetween += spare / outerGaps
            } else if innerGaps > 0 {
                gapInside += spare / innerGaps
            }
        }

        var offsets: [Double] = []
        offsets.reserveCapacity(count)
        var x: Double = 0
        for (group, size) in sizes.enumerated() {
            for position in 0..<size {
                offsets.append(x)
                x += cell
                if position < size - 1 { x += gapInside }
            }
            if group < sizes.count - 1 { x += gapBetween }
        }
        return CoreStripLayout(cellWidth: cell, offsets: offsets)
    }

    /// The sizes of the runs of neighbouring cores that share a cluster, walking `order`
    /// (display position to kernel index). `groups` is §5.1.4's cluster list. A core no
    /// cluster names is in a run of its own kind, so a Mac whose topology could not be read
    /// gets one run holding every core.
    public static func runs(order: [Int], groups: [[Int]]) -> [Int] {
        var groupOf: [Int: Int] = [:]
        for (index, cores) in groups.enumerated() {
            for core in cores { groupOf[core] = index }
        }
        var sizes: [Int] = []
        var last = Int.min
        for core in order {
            let group = groupOf[core] ?? -1
            if group == last, !sizes.isEmpty {
                sizes[sizes.count - 1] += 1
            } else {
                sizes.append(1)
                last = group
            }
        }
        return sizes
    }
}
