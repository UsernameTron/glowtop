import Foundation
import IOKit

/// SPEC.md §5.1.4. The machine's core tiers and clusters, read rather than assumed.
///
/// Two sources. `sysctl`'s `hw.perflevelN.*` keys name each tier and count its cores; the
/// device tree's `/cpus` nodes say which kernel index belongs to which cluster. Until
/// 2026-12 this project knew one machine (10 performance + 4 efficiency) and hardcoded both
/// the two tier names and the order the tiers appear in. A chip whose tiers are "super" and
/// "performance" has no efficiency cores at all, so every label built on that assumption
/// names the wrong thing.
public struct HardwareTopology: Sendable, Codable, Equatable {
    /// One performance level, in `hw.perflevelN` order: level 0 is the fastest tier.
    public struct Tier: Sendable, Codable, Equatable {
        public let level: Int
        /// `hw.perflevelN.name` verbatim, e.g. `Performance`. A fallback name when the key
        /// is absent, so a tier is never unnamed.
        public let name: String
        /// The one-letter caption drawn under a per-core mark, e.g. `P`.
        public let letter: String
        public let logicalCores: Int
        public let clusterCount: Int

        public init(level: Int, name: String, letter: String, logicalCores: Int, clusterCount: Int) {
            self.level = level
            self.name = name
            self.letter = letter
            self.logicalCores = logicalCores
            self.clusterCount = clusterCount
        }
    }

    /// One physical cluster. `cores` are kernel indices, the index space
    /// `host_processor_info` reports in (§5.1.1).
    public struct Cluster: Sendable, Codable, Equatable {
        public let tierLevel: Int
        public let indexInTier: Int
        /// `P` for a tier with one cluster, `P0`/`P1` for a tier with several (§14.1).
        public let label: String
        public let cores: [Int]

        public init(tierLevel: Int, indexInTier: Int, label: String, cores: [Int]) {
            self.tierLevel = tierLevel
            self.indexInTier = indexInTier
            self.label = label
            self.cores = cores
        }
    }

    /// One `sysctl` performance level as read, before any interpretation.
    public struct Level: Sendable, Codable, Equatable {
        public let name: String?
        public let logicalCores: Int
        /// `hw.perflevelN.cpusperl2`: cores sharing one L2 cache, which is one cluster.
        public let coresPerCluster: Int?

        public init(name: String?, logicalCores: Int, coresPerCluster: Int?) {
            self.name = name
            self.logicalCores = logicalCores
            self.coresPerCluster = coresPerCluster
        }
    }

    /// One `/cpus` device-tree node as read, before any interpretation.
    public struct DeviceTreeCPU: Sendable, Codable, Equatable {
        public let logicalCPU: Int
        public let clusterType: String
        public let clusterID: Int

        public init(logicalCPU: Int, clusterType: String, clusterID: Int) {
            self.logicalCPU = logicalCPU
            self.clusterType = clusterType
            self.clusterID = clusterID
        }
    }

    public static let deviceTreeSource = "device-tree"
    public static let assumedSource = "assumed"
    /// A sample with no topology of its own, read by the rule every release before M04 used.
    /// That reading is a definition, not a guess about a machine, so it is not `assumed`.
    public static let legacySource = "legacy"

    public let logicalCores: Int
    /// Fastest first.
    public let tiers: [Tier]
    /// Display order: fastest tier first, then cluster index. One order for every pane, so a
    /// cluster sits in the same place on Summary, Performance and Power & Freq.
    public let clusters: [Cluster]
    /// `device-tree` when the index map was read; `assumed` when it fell back to "fastest
    /// tier first", the pre-2026-12 rule. Reported so that a fallback is never silent.
    public let coreMapSource: String

    public init(logicalCores: Int, tiers: [Tier], clusters: [Cluster], coreMapSource: String) {
        self.logicalCores = logicalCores
        self.tiers = tiers
        self.clusters = clusters
        self.coreMapSource = coreMapSource
    }

    /// Read once per process. Topology cannot change while the machine is running.
    public static let current: HardwareTopology = read()

    public static func read() -> HardwareTopology {
        let logical = Sysctl.integer("hw.logicalcpu") ?? 1
        return make(logicalCores: logical, levels: readLevels(), deviceTree: readDeviceTreeCPUs())
    }

    // MARK: - Lookups

    public func tier(level: Int) -> Tier? {
        tiers.first { $0.level == level }
    }

    /// The tier of each kernel index, `nil` for an index no cluster claims.
    public var tierLevelByCore: [Int?] {
        var levels = [Int?](repeating: nil, count: max(0, logicalCores))
        for cluster in clusters {
            for core in cluster.cores where levels.indices.contains(core) {
                levels[core] = cluster.tierLevel
            }
        }
        return levels
    }

    /// The one-letter caption of each kernel index; empty where the tier is unknown.
    public var captionByCore: [String] {
        tierLevelByCore.map { level in level.flatMap { tier(level: $0)?.letter } ?? "" }
    }

    /// Kernel indices in display order: fastest tier first, then cluster, then index.
    public var displayOrder: [Int] {
        let claimed = clusters.flatMap(\.cores)
        let seen = Set(claimed)
        return claimed + (0..<max(0, logicalCores)).filter { !seen.contains($0) }
    }

    /// `18 (6 super, 12 performance)`: §9.2's Total cores row.
    public var coreSplitText: String {
        guard !tiers.isEmpty else { return "\(logicalCores)" }
        let parts = tiers.map { "\($0.logicalCores) \($0.name.lowercased())" }
        return "\(logicalCores) (\(parts.joined(separator: ", ")))"
    }

    /// `6 super cores · 12 performance cores`: the plain-language footer.
    public var coreSummaryText: String {
        tiers.map { "\($0.logicalCores) \($0.name.lowercased()) \(Format.coreNoun($0.logicalCores))" }
            .joined(separator: " · ")
    }

    /// The same counts in §4.10's plain words (`10 fast cores · 4 efficient cores`), from
    /// the tiers alone: what Simple mode says when the index map cannot be shown.
    public var plainSummaryText: String {
        zip(tiers, plainTierWords)
            .map { tier, word in "\(tier.logicalCores) \(word.lowercased()) \(Format.coreNoun(tier.logicalCores))" }
            .joined(separator: " · ")
    }

    /// Whether the index map may be shown. An assumed map on a chip with several tiers is a
    /// guess about which kernel index belongs to which tier, and a guess is never shown as a
    /// caption (§5.1.4). With one tier there is nothing to guess.
    public var indexMapIsKnown: Bool {
        coreMapSource != Self.assumedSource || tiers.count <= 1
    }

    /// The lowest tier's level, or `nil` on a chip with one tier. Its marks are drawn
    /// dimmer (§4.3.2), which says "the lesser cores" without a second caption.
    public var slowestTierLevel: Int? {
        tiers.count > 1 ? tiers.last?.level : nil
    }

    /// §4.10's plain words, one per tier, in tier order. `Fast` and `Efficient` are kept for
    /// the classic pair, word for word as 1.2 shipped them. A chip with a tier above
    /// performance is shown under the names macOS gives its tiers: calling both of its
    /// tiers some grade of "fast" would be this app's wording, not the machine's.
    public var plainTierWords: [String] {
        let lowered = tiers.map { $0.name.lowercased() }
        let hasHigherTier = lowered.contains("super")
        return zip(tiers, lowered).map { tier, name in
            if name == "efficiency" { return "Efficient" }
            if name == "performance", !hasHigherTier { return "Fast" }
            return tier.name.prefix(1).uppercased() + tier.name.dropFirst().lowercased()
        }
    }

    /// `self` when it describes exactly `coreCount` cores, else `nil`. A topology read from
    /// one machine must never caption a sample taken on another (a fixture, a recording).
    public func describing(coreCount: Int) -> HardwareTopology? {
        logicalCores == coreCount ? self : nil
    }

    /// How every sample was read before M04, and still is when no topology accompanies it:
    /// level 0 first and named Performance, the rest named Efficiency.
    public static func legacy(logicalCores: Int, performanceCores: Int) -> HardwareTopology {
        let logical = max(1, logicalCores)
        let fast = min(max(0, performanceCores), logical)
        let classic = make(
            logicalCores: logical,
            levels: [
                Level(name: "Performance", logicalCores: fast, coresPerCluster: nil),
                Level(name: "Efficiency", logicalCores: logical - fast, coresPerCluster: nil),
            ],
            deviceTree: []
        )
        return HardwareTopology(logicalCores: classic.logicalCores, tiers: classic.tiers,
                                clusters: classic.clusters, coreMapSource: legacySource)
    }

    // MARK: - Construction (pure)

    /// Pure and static: every rule below is testable from fixture arrays with no hardware.
    /// Public so the app's native self-check (gate 12) can describe machines it is not
    /// running on.
    public static func make(logicalCores: Int, levels: [Level], deviceTree: [DeviceTreeCPU]) -> HardwareTopology {
        let logical = max(1, logicalCores)
        var usable = levels.filter { $0.logicalCores > 0 }
        if usable.isEmpty {
            // §5.1.4: with no `perflevel` keys every core is reported as one tier rather
            // than failing the reader.
            usable = [Level(name: nil, logicalCores: logical, coresPerCluster: nil)]
        }

        let names = usable.enumerated().map { index, level in
            tierName(level.name, level: index, tierCount: usable.count)
        }
        let letters = tierLetters(names)

        if let mapped = clustersFromDeviceTree(deviceTree, logicalCores: logical, levels: usable, letters: letters) {
            let tiers = usable.indices.map { index in
                Tier(level: index, name: names[index], letter: letters[index],
                     logicalCores: usable[index].logicalCores,
                     clusterCount: mapped.filter { $0.tierLevel == index }.count)
            }
            return HardwareTopology(logicalCores: logical, tiers: tiers, clusters: mapped,
                                    coreMapSource: deviceTreeSource)
        }

        let assumed = assumedClusters(logicalCores: logical, levels: usable, letters: letters)
        let tiers = usable.indices.map { index in
            Tier(level: index, name: names[index], letter: letters[index],
                 logicalCores: usable[index].logicalCores,
                 clusterCount: max(1, assumed.filter { $0.tierLevel == index }.count))
        }
        return HardwareTopology(logicalCores: logical, tiers: tiers, clusters: assumed,
                                coreMapSource: assumedSource)
    }

    /// The name macOS gives the tier, or the name this project used before the key was read.
    static func tierName(_ raw: String?, level: Int, tierCount: Int) -> String {
        if let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty {
            return raw.trimmingCharacters(in: .whitespaces)
        }
        if tierCount <= 2 { return level == 0 ? "Performance" : "Efficiency" }
        return "Level \(level)"
    }

    /// First letters, upper-cased. Two tiers sharing a letter would make the caption useless,
    /// so in that case every tier is captioned by its level instead.
    static func tierLetters(_ names: [String]) -> [String] {
        let letters = names.map { String($0.prefix(1)).uppercased() }
        guard Set(letters).count == letters.count, !letters.contains("") else {
            return names.indices.map { "T\($0)" }
        }
        return letters
    }

    static func clusterLabel(letter: String, indexInTier: Int, clustersInTier: Int) -> String {
        clustersInTier > 1 ? "\(letter)\(indexInTier)" : letter
    }

    /// The device tree's own index map, or `nil` when it does not describe exactly the cores
    /// `sysctl` counted. A node list that disagrees with `sysctl` is not trusted in part.
    static func clustersFromDeviceTree(
        _ nodes: [DeviceTreeCPU], logicalCores: Int, levels: [Level], letters: [String]
    ) -> [Cluster]? {
        guard nodes.count == logicalCores,
              Set(nodes.map(\.logicalCPU)) == Set(0..<logicalCores)
        else { return nil }

        var groups: [String: [DeviceTreeCPU]] = [:]
        for node in nodes { groups[node.clusterType, default: []].append(node) }
        guard groups.count == levels.count else { return nil }

        // Pair each tier with one cluster type; a type must hold exactly the tier's core
        // count. First the types that also carry the tier's own letter (which is what
        // separates 4 + 4), then whatever is left, by count alone and only when the count
        // is unambiguous. The letters are the device tree's and need not match `sysctl`'s
        // names on every chip, which is why the count is always required.
        var remaining = groups
        var paired = [String?](repeating: nil, count: levels.count)

        // The kernel orders its performance levels by cluster type: level 0 is the `P` type
        // and level 1 the `E` type (`cpu_type_for_perflevel`, XNU `bsd/kern/kern_mib.c`),
        // whatever the levels are called. On a two-tier chip whose device tree uses exactly
        // those two types that is the pairing, equal sizes included, and the counts only
        // have to agree. A tier called Performance does not take the `P` type by its letter.
        if levels.count == 2, Set(groups.keys.map { $0.uppercased() }) == ["E", "P"] {
            let fast = groups.keys.first { $0.uppercased() == "P" }
            let slow = groups.keys.first { $0.uppercased() == "E" }
            guard let fast, let slow,
                  groups[fast]?.count == levels[0].logicalCores,
                  groups[slow]?.count == levels[1].logicalCores
            else { return nil }
            paired = [fast, slow]
            remaining = [:]
        }

        // Any other shape: the loops below. After the block above they find nothing to do.
        for (index, level) in levels.enumerated() {
            let match = remaining.keys.sorted().first {
                $0.uppercased().hasPrefix(letters[index]) && remaining[$0]?.count == level.logicalCores
            }
            if let match {
                paired[index] = match
                remaining.removeValue(forKey: match)
            }
        }
        for (index, level) in levels.enumerated() where paired[index] == nil {
            let candidates = remaining.filter { $0.value.count == level.logicalCores }.keys.sorted()
            guard candidates.count == 1 else { return nil }
            paired[index] = candidates[0]
            remaining.removeValue(forKey: candidates[0])
        }
        let typeForLevel = paired.compactMap { $0 }
        guard typeForLevel.count == levels.count else { return nil }

        var clusters: [Cluster] = []
        for (index, type) in typeForLevel.enumerated() {
            var byID: [Int: [Int]] = [:]
            for node in groups[type] ?? [] { byID[node.clusterID, default: []].append(node.logicalCPU) }
            let ids = byID.keys.sorted()
            for (position, id) in ids.enumerated() {
                clusters.append(Cluster(
                    tierLevel: index, indexInTier: position,
                    label: clusterLabel(letter: letters[index], indexInTier: position, clustersInTier: ids.count),
                    cores: (byID[id] ?? []).sorted()
                ))
            }
        }
        return clusters
    }

    /// The pre-2026-12 rule, kept as the fallback: tiers occupy consecutive index ranges,
    /// fastest first. `cpusperl2` splits a tier into clusters when it divides evenly.
    static func assumedClusters(logicalCores: Int, levels: [Level], letters: [String]) -> [Cluster] {
        var clusters: [Cluster] = []
        var next = 0
        for (index, level) in levels.enumerated() {
            let count = min(level.logicalCores, max(0, logicalCores - next))
            guard count > 0 else { continue }
            let range = Array(next..<(next + count))
            next += count

            var perCluster = count
            if let size = level.coresPerCluster, size > 0, size < count, count % size == 0 {
                perCluster = size
            }
            let clustersInTier = count / perCluster
            for position in 0..<clustersInTier {
                let start = position * perCluster
                clusters.append(Cluster(
                    tierLevel: index, indexInTier: position,
                    label: clusterLabel(letter: letters[index], indexInTier: position, clustersInTier: clustersInTier),
                    cores: Array(range[start..<(start + perCluster)])
                ))
            }
        }
        return clusters
    }

    // MARK: - Readers

    /// `hw.nperflevels` levels, fastest first. Empty off Apple Silicon.
    public static func readLevels() -> [Level] {
        let count = Sysctl.integer("hw.nperflevels") ?? 0
        guard count > 0, count <= 8 else {
            // Older systems lack `hw.nperflevels` but still answer the two classic keys.
            return (0..<2).compactMap { readLevel($0) }
        }
        return (0..<count).compactMap { readLevel($0) }
    }

    private static func readLevel(_ index: Int) -> Level? {
        guard let logical = Sysctl.integer("hw.perflevel\(index).logicalcpu"), logical > 0 else { return nil }
        return Level(
            name: Sysctl.string("hw.perflevel\(index).name"),
            logicalCores: logical,
            coresPerCluster: Sysctl.integer("hw.perflevel\(index).cpusperl2")
        )
    }

    /// Every `IODeviceTree:/cpus` child carrying a logical CPU id and a cluster type. Each
    /// registry entry and the iterator released on every path out (`DiskProvider`'s pattern).
    public static func readDeviceTreeCPUs() -> [DeviceTreeCPU] {
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0 else { return [] }
        defer { IOObjectRelease(cpus) }

        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, "IODeviceTree", &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var nodes: [DeviceTreeCPU] = []
        while case let child = IOIteratorNext(iterator), child != 0 {
            defer { IOObjectRelease(child) }
            guard let logical = integerProperty(child, "logical-cpu-id") ?? integerProperty(child, "cpu-id"),
                  let type = stringProperty(child, "cluster-type")
            else { continue }
            let cluster = integerProperty(child, "logical-cluster-id") ?? integerProperty(child, "cluster-id") ?? 0
            nodes.append(DeviceTreeCPU(logicalCPU: logical, clusterType: type, clusterID: cluster))
        }
        return nodes.sorted { $0.logicalCPU < $1.logicalCPU }
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func integerProperty(_ entry: io_registry_entry_t, _ key: String) -> Int? {
        decodeInteger(property(entry, key))
    }

    private static func stringProperty(_ entry: io_registry_entry_t, _ key: String) -> String? {
        decodeString(property(entry, key))
    }

    /// Device-tree integers arrive as little-endian `Data`, occasionally as a number.
    static func decodeInteger(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        guard let data = value as? Data, !data.isEmpty, data.count <= 8 else { return nil }
        var result: UInt64 = 0
        for (offset, byte) in data.enumerated() {
            result |= UInt64(byte) << UInt64(8 * offset)
        }
        return Int(exactly: result)
    }

    /// Device-tree strings arrive as NUL-terminated `Data`, occasionally as a string.
    static func decodeString(_ value: Any?) -> String? {
        if let string = value as? String { return string.isEmpty ? nil : string }
        guard let data = value as? Data else { return nil }
        let bytes = data.prefix { $0 != 0 }
        guard !bytes.isEmpty, let string = String(data: Data(bytes), encoding: .utf8) else { return nil }
        return string
    }
}
