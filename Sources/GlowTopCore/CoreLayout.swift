import Foundation

/// SPEC.md §5.1.4. How one machine's cores are captioned, grouped and ordered, already
/// worded for the display mode, so no view holds a tier name or a rule about index order.
///
/// Built from a `HardwareTopology` once per projection. Views read it; they never ask
/// "is this index below the performance count", which is the question that was right on
/// one chip and wrong on the next.
public struct CoreLayout: Sendable, Equatable {
    /// One tier's cores, in display order.
    public struct Block: Sendable, Equatable {
        /// `P` in Technical, `Fast` in Simple (§4.10). Empty for cores no tier claims.
        public let word: String
        /// The tier's name as spoken: `performance`. Empty for cores no tier claims.
        public let tierName: String
        /// Kernel indices.
        public let cores: [Int]
        /// The slowest tier of a multi-tier chip is drawn dimmer (§4.3.2).
        public let isDimmed: Bool

        public init(word: String, tierName: String, cores: [Int], isDimmed: Bool) {
            self.word = word
            self.tierName = tierName
            self.cores = cores
            self.isDimmed = isDimmed
        }

        /// `P · 10 cores`: the block caption above a grid of cells.
        public var caption: String {
            let counted = "\(cores.count) \(Format.coreNoun(cores.count))"
            return word.isEmpty ? counted : "\(word) · \(counted)"
        }
    }

    /// One block per tier, fastest first, then one for any core no tier claims.
    public let blocks: [Block]
    /// Clusters in display order, as lists of kernel indices: the unit a strip separates
    /// with a gap.
    public let groups: [[Int]]
    /// Per kernel index: the one-letter caption under a mark.
    public let captions: [String]
    /// Per kernel index: the tier's spoken name.
    public let tierNames: [String]
    /// Per kernel index.
    public let dimmed: [Bool]

    public init(blocks: [Block], groups: [[Int]], captions: [String], tierNames: [String], dimmed: [Bool]) {
        self.blocks = blocks
        self.groups = groups
        self.captions = captions
        self.tierNames = tierNames
        self.dimmed = dimmed
    }

    /// Kernel indices in display order: every block's cores, fastest tier first.
    public var order: [Int] {
        blocks.flatMap(\.cores)
    }

    /// `Core 13, super`: what VoiceOver says for one mark. One-based, as people count.
    public func spokenLabel(core index: Int) -> String {
        let name = tierNames.indices.contains(index) ? tierNames[index] : ""
        return name.isEmpty ? "Core \(index + 1)" : "Core \(index + 1), \(name)"
    }

    /// `10 fast cores · 4 efficient cores`: Simple mode's processor footer.
    public var summaryText: String {
        blocks.filter { !$0.word.isEmpty }
            .map { "\($0.cores.count) \($0.word.lowercased()) \(Format.coreNoun($0.cores.count))" }
            .joined(separator: " · ")
    }

    public init(topology: HardwareTopology, coreCount: Int, mode: DisplayMode) {
        let count = max(0, coreCount)
        let words = mode == .simple ? topology.plainTierWords : topology.tiers.map(\.letter)
        // Simple captions are the plain word's first letter (`F`, `E`). If two words share
        // a letter the caption could not tell them apart, so the Technical letter is kept.
        let simpleLetters = words.map { String($0.prefix(1)).uppercased() }
        let simpleLettersAreDistinct = Set(simpleLetters).count == simpleLetters.count
        let letters = mode == .simple && simpleLettersAreDistinct
            ? simpleLetters : topology.tiers.map(\.letter)

        var captions = [String](repeating: "", count: count)
        var tierNames = [String](repeating: "", count: count)
        var dimmed = [Bool](repeating: false, count: count)
        var claimed = [Bool](repeating: false, count: count)
        var coresByTier = [[Int]](repeating: [], count: topology.tiers.count)
        var groups: [[Int]] = []

        // §5.1.4: an assumed index map on a chip with several tiers is a guess, and a guess
        // is not shown. Every core then gets a mark with no caption and no dimming, in one
        // block, and the tier counts are still said where they are `sysctl`'s.
        let clusters = topology.indexMapIsKnown ? topology.clusters : []
        for cluster in clusters {
            guard let position = topology.tiers.firstIndex(where: { $0.level == cluster.tierLevel }) else { continue }
            let cores = cluster.cores.filter { $0 >= 0 && $0 < count && !claimed[$0] }
            guard !cores.isEmpty else { continue }
            for core in cores {
                claimed[core] = true
                captions[core] = letters[position]
                tierNames[core] = topology.tiers[position].name.lowercased()
                dimmed[core] = cluster.tierLevel == topology.slowestTierLevel
            }
            coresByTier[position].append(contentsOf: cores)
            groups.append(cores)
        }

        var blocks: [Block] = []
        for (position, tier) in topology.tiers.enumerated() where !coresByTier[position].isEmpty {
            blocks.append(Block(
                word: words[position], tierName: tier.name.lowercased(), cores: coresByTier[position],
                isDimmed: tier.level == topology.slowestTierLevel
            ))
        }
        let unclaimed = (0..<count).filter { !claimed[$0] }
        if !unclaimed.isEmpty {
            blocks.append(Block(word: "", tierName: "", cores: unclaimed, isDimmed: false))
            groups.append(unclaimed)
        }

        self.init(blocks: blocks, groups: groups, captions: captions, tierNames: tierNames, dimmed: dimmed)
    }

    /// The layout a model gets when none is supplied: one tier per distinct caption, in order
    /// of first appearance, the last of several dimmed. It reproduces what the views derived
    /// from captions alone before M04, so a model built by hand reads as it always did.
    public init(captions: [String]) {
        var order: [String] = []
        var coresByCaption: [String: [Int]] = [:]
        for (index, caption) in captions.enumerated() {
            if coresByCaption[caption] == nil { order.append(caption) }
            coresByCaption[caption, default: []].append(index)
        }
        let names = ["P": "performance", "F": "performance", "E": "efficiency", "S": "super"]
        let blocks = order.enumerated().map { position, caption in
            Block(
                word: caption, tierName: names[caption] ?? caption.lowercased(),
                cores: coresByCaption[caption] ?? [],
                isDimmed: order.count > 1 && position == order.count - 1
            )
        }
        var tierNames = [String](repeating: "", count: captions.count)
        var dimmed = [Bool](repeating: false, count: captions.count)
        for block in blocks {
            for core in block.cores {
                tierNames[core] = block.tierName
                dimmed[core] = block.isDimmed
            }
        }
        self.init(blocks: blocks, groups: blocks.map(\.cores), captions: captions, tierNames: tierNames, dimmed: dimmed)
    }
}
