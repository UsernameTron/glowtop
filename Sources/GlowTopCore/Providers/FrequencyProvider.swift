import Foundation
import IOKit

/// SPEC.md §5.9. IOReport `CPU Stats | CPU Complex Performance States` for the P-cluster's
/// residency-weighted mean, the IOKit device tree for the state frequency table, `sysctl`
/// for the maximum-frequency fallback.
///
/// **The headline on the second reference machine.** Its `PCPU` channel is the six-core
/// super tier and its twelve performance cores are `MCPU0` and `MCPU1`. The headline is
/// still the `PCPU*` channels against `voltage-states5`, which on both machines is the
/// fastest tier's speed against the fastest tier's ceiling (4512 MHz, then 4608 MHz). The
/// per-cluster columns below carry every cluster, each against its own table.
///
/// **Deviation from the plan's literal channel rule, recorded here rather than left implicit:**
/// this Mac's dual-P-cluster M4 Pro exposes not two but six channels whose name begins with
/// `P` -- `PCPU`/`PCPU1` (the busy/idle residency table) and `PCPM`/`PCPM1` plus
/// `PCPM_IDLE`/`PCPM1_IDLE` (a second, differently-bucketed accounting of the same two
/// clusters, confirmed by their identical `DOWN` residencies). Summing all six per the plan's
/// literal "begins with P" would double- or triple-count each physical cluster. This provider
/// selects channels whose name begins with `PCPU` specifically -- `PCPU` and `PCPU1` on this
/// Mac, generalizing to a single `PCPU` on a single-P-cluster SoC -- and sums those elementwise.
/// The E-cluster (`ECPU`) is never selected either way.
public struct FrequencyProvider: MetricProvider {
    public let id = ProviderID.frequency
    public let nominalInterval = SampleRate.hz2
    public var samplingDivisor: Int = 1 {
        didSet {
            if samplingDivisor != oldValue {
                subscription?.resetBaseline()
                lastValue = nil
                lastValueAt = nil
            }
        }
    }

    /// §5.9.1's "and siblings", in the order tried -- named here so `tableSource` records
    /// which one actually answered.
    static let deviceTreeKeys = ["voltage-states5-sram", "voltage-states5", "voltage-states1-sram", "voltage-states1"]

    private var subscription: IOReportSubscription?
    private var subscriptionInitialized = false
    private var frequencyTableMHz: [Double]?
    private var maxMegahertz: Double?
    private var tableSource = "none"
    private var deviceTreeResolved = false
    private var lastValue: FrequencySample?
    private var lastValueAt: ContinuousClock.Instant?
    /// §14.1's core counts by cluster channel name, read once beside the device tree.
    private var coreCountsByCluster: [String: Int] = [:]
    /// §14.1's per-key table cache: one decode per key per process, not one per sample.
    /// `resolveDeviceTree()` is deliberately not routed through it (D-10).
    private var tableCache: [String: [Double]?] = [:]
    /// Core counts per cluster channel, settled once from the first sampled channel list:
    /// the per-core channel names' when they cover every cluster channel, else the device
    /// tree's (§14.1, `settledCoreCounts`).
    private var clusterCoreCounts: [String: Int]?
    /// The table key the scan found for each cluster the pinned keys did not answer,
    /// settled once (§5.9.1). Empty on a Mac whose every cluster has a pinned key.
    private var scannedKeys: [String: String]?

    public init() {}

    public mutating func sample() -> Snapshot<FrequencySample> {
        guard !PrivateAPI.disabled else { return .unavailable(reason: PrivateAPI.disabledReason) }

        if !subscriptionInitialized {
            subscriptionInitialized = true
            subscription = IOReportSubscription(group: "CPU Stats", subGroup: "CPU Complex Performance States")
        }
        guard let subscription else { return .unavailable(reason: "IOReport subscription failed") }

        if !deviceTreeResolved {
            deviceTreeResolved = true
            resolveDeviceTree()
            coreCountsByCluster = Self.readCoreCounts()
        }
        guard let maxMegahertz else { return .unavailable(reason: "key not present") }

        let channels: [IOReportChannel]
        let now: ContinuousClock.Instant
        switch subscription.sampleDelta(effectiveInterval: nominalInterval * max(1, samplingDivisor)) {
        case .warming: return .warming
        case .failure(let reason): return .unavailable(reason: reason)
        case .value(let values, _, let sampledAt): channels = values; now = sampledAt
        }

        guard let summed = Self.sumPClusterStates(channels: channels) else {
            return .unavailable(reason: "key not present")
        }
        let active = Self.activeStates(summed)

        // Without a per-state frequency table there is no way to pair a residency array
        // against anything, regardless of whether `maxMegahertz` came from the table or the
        // `sysctl` fallback -- §5.9.1's current-frequency reading needs the table itself.
        guard let table = frequencyTableMHz, active.count == table.count else {
            return .unavailable(reason: "key not present")
        }

        let residencies = active.map { Int64(clamping: $0.residency) }
        guard let mean = Self.weightedMean(residencies: residencies, frequenciesMHz: table) else {
            if let lastValue, let lastValueAt { return .value(lastValue, timestamp: lastValueAt) }
            return .warming
        }

        let fraction = min(1, max(0, mean / maxMegahertz))
        if clusterCoreCounts == nil {
            let names = channels.map(\.name).filter { Self.isClusterChannel(name: $0) }
            let complete = names.allSatisfy { (coreCountsByCluster[$0] ?? 0) > 0 }
            // The device tree is read only when the per-core channel names fell short.
            clusterCoreCounts = Self.settledCoreCounts(
                clusterNames: names, fromCoreChannels: coreCountsByCluster,
                deviceTree: complete ? [] : HardwareTopology.readDeviceTreeCPUs()
            )
        }
        if scannedKeys == nil {
            let found = Self.scanAssignment(channels: channels, candidateKeys: Self.scanKeys,
                                            tableFor: { self.table(forKey: $0) })
            scannedKeys = found
        }
        let sample = FrequencySample(
            performanceMegahertz: mean, maxMegahertz: maxMegahertz, fraction: fraction,
            stateCount: active.count, tableSource: tableSource,
            clusters: Self.relabelled(
                Self.buildClusters(channels: channels, coreCounts: clusterCoreCounts ?? coreCountsByCluster,
                                   scanned: scannedKeys ?? [:],
                                   tableFor: { self.table(forKey: $0) }),
                topology: HardwareTopology.current
            )
        )
        lastValue = sample
        lastValueAt = now
        return .value(sample, timestamp: now)
    }

    /// §5.9.1's table and §5.9.2's maximum, resolved once. Device-tree keys tried in
    /// `deviceTreeKeys`' order; `sysctl`'s `hw.cpufrequency_max` only ever supplies the
    /// maximum on its own, which this provider cannot pair with a residency table, so a
    /// `sysctl`-only answer is recorded but does not by itself make a live reading possible.
    private mutating func resolveDeviceTree() {
        for key in Self.deviceTreeKeys {
            guard let data = Self.readDeviceTreeProperty(key), let table = Self.decodeVoltageStates(data)
            else { continue }
            frequencyTableMHz = table
            maxMegahertz = table.max()
            tableSource = "device-tree:\(key)"
            return
        }
        guard let sysctlHz = Sysctl.uint64("hw.cpufrequency_max"), sysctlHz > 0 else {
            tableSource = "none"
            return
        }
        maxMegahertz = Double(sysctlHz) / 1_000_000
        tableSource = "sysctl"
    }

    /// `IODeviceTree:/arm-io/pmgr`'s `key` property as raw bytes. The registry entry is
    /// released on every path out.
    private static func readDeviceTreeProperty(_ key: String) -> Data? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/arm-io/pmgr")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        return IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Data
    }

    /// Consecutive 8-byte records: a little-endian `UInt32` frequency, then a little-endian
    /// `UInt32` voltage in mV (not read). Returns MHz, dropping zero-frequency entries.
    /// Odd-length data, no data, or every entry zero-frequency -> `nil`.
    ///
    /// **Deviation from the plan's stated unit, confirmed against this Mac:** the plan
    /// describes the frequency field as Hz. Read live from `voltage-states5-sram`, the raw
    /// values are `1260000...4512000` -- Hz would put the P-cluster's ceiling at 4.512 MHz,
    /// three orders of magnitude below any Apple Silicon core; **kHz** puts it at 4512 MHz
    /// (4.512 GHz), matching the M4 Pro's published boost clock. The field is kHz, not Hz.
    ///
    /// **The unit is checked, not assumed (M04):** a table whose largest raw value is at or
    /// above `hertzThreshold` cannot be kHz, because that would be 100 GHz or more, so it
    /// is read as Hz. Every table this project has measured sits far below the threshold
    /// and decodes exactly as before.
    static func decodeVoltageStates(_ data: Data) -> [Double]? {
        guard !data.isEmpty, data.count % 8 == 0 else { return nil }
        var raw: [UInt32] = []
        var index = data.startIndex
        while index < data.endIndex {
            let hostOrder = data[index..<(index + 4)].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            let frequency = UInt32(littleEndian: hostOrder)
            index += 8 // the paired voltage field is not read
            if frequency > 0 { raw.append(frequency) }
        }
        guard let largest = raw.max() else { return nil }
        let unitsPerMegahertz: Double = largest >= hertzThreshold ? 1_000_000 : 1_000
        return raw.map { Double($0) / unitsPerMegahertz }
    }

    /// 100 MHz written in Hz. Read as kHz the same number is 100 GHz, which no core runs at,
    /// and every real table's top state is far above 100 MHz, so the two units cannot be
    /// confused across this line.
    static let hertzThreshold: UInt32 = 100_000_000

    /// The channel naming rule this provider actually uses -- see the deviation note above.
    static func isPClusterChannel(name: String) -> Bool {
        name.uppercased().hasPrefix("PCPU")
    }

    /// Every `PCPU*` channel's state residencies, summed elementwise. `nil` if none matched,
    /// or if the matched channels' state tables disagree in length (alignment cannot be
    /// trusted across mismatched tables).
    static func sumPClusterStates(channels: [IOReportChannel]) -> [(name: String, residency: UInt64)]? {
        let matched = channels.filter { isPClusterChannel(name: $0.name) }
        guard let first = matched.first else { return nil }
        guard matched.allSatisfy({ $0.states.count == first.states.count }) else { return nil }

        var summed = first.states
        for channel in matched.dropFirst() {
            for index in summed.indices {
                summed[index].residency += channel.states[index].residency
            }
        }
        return summed
    }

    /// Drops `DOWN` and `IDLE` -- power-gated states with no entry in the frequency table,
    /// not DVFS states themselves -- leaving exactly the states the device tree's table
    /// pairs against, in the same order.
    static func activeStates(
        _ states: [(name: String, residency: UInt64)]
    ) -> [(name: String, residency: UInt64)] {
        states.filter { $0.name.uppercased() != "DOWN" && $0.name.uppercased() != "IDLE" }
    }

    /// §5.9.1: `Σ(residency_s x frequency_s) / Σ residency_s`. Zero total residency -> `nil`
    /// (caller returns the previous value or `.warming`); any negative residency -> `nil`
    /// (§5.0.4). Pure and static: testable from fixture arrays with no hardware.
    static func weightedMean(residencies: [Int64], frequenciesMHz: [Double]) -> Double? {
        guard residencies.count == frequenciesMHz.count, !residencies.isEmpty else { return nil }
        guard residencies.allSatisfy({ $0 >= 0 }) else { return nil }
        let total = residencies.reduce(Int64(0), +)
        guard total > 0 else { return nil }
        let weighted = zip(residencies, frequenciesMHz).reduce(0.0) { $0 + Double($1.0) * $1.1 }
        return weighted / Double(total)
    }

    // MARK: - §14.1's per-cluster output (phase-11), beside the summed path above

    /// §14.1's cluster rule. A cluster channel is one letter, `CPU`, then nothing or
    /// **exactly one** digit: `ECPU`, `PCPU`, `PCPU1` on the first reference machine and
    /// `MCPU0`, `MCPU1`, `PCPU` on the second, whose device tree calls its twelve
    /// performance cores type `M` (recon of 2026-12-22). This excludes every `*CPM*`
    /// accounting channel (they carry `CPM`, not `CPU` -- the deviation recorded above), and
    /// it excludes the per-core names in `CPU Core Performance States` that carry two or
    /// three digits (`MCPU05`, `PCPU140`, `ECPU000`). That subgroup's one-digit names
    /// (`PCPU0` on the second machine) are cores and are never handed to this function.
    static func isClusterChannel(name: String) -> Bool {
        let upper = Array(name.uppercased())
        guard upper.count == 4 || upper.count == 5,
              upper[0].isASCII, upper[0].isLetter,
              String(upper[1...3]) == "CPU"
        else { return false }
        return upper.count == 4 || (upper[4].isASCII && upper[4].isNumber)
    }

    /// `PCPU` -> `P0`, `PCPU1` -> `P1`, `ECPU` -> `E`, `ECPU1` -> `E1` (§14.1's table).
    /// The asymmetry is §14.1's: there are two P clusters to tell apart and one E cluster.
    /// A channel with any other letter keeps its own name until `relabelled` has paired it
    /// with a tier: `MCPU0` says nothing about tiers, and `M0` would.
    static func clusterLabel(for name: String) -> String {
        let upper = name.uppercased()
        let suffix = upper.dropFirst(4)
        if upper.hasPrefix("ECPU") { return suffix.isEmpty ? "E" : "E\(suffix)" }
        if upper.hasPrefix("PCPU") { return suffix.isEmpty ? "P0" : "P\(suffix)" }
        return upper
    }

    /// The keys pinned for the two cluster letters the first reference machine has, in the
    /// order tried: `E` -> `voltage-states1`, `P` -> `voltage-states5`. §5.9's
    /// `deviceTreeKeys` split by kind; the union of these two lists is `deviceTreeKeys`
    /// unchanged. Any other letter has no pinned key and is answered by `scanAssignment`.
    static func tableKeys(forCluster name: String) -> [String] {
        let upper = name.uppercased()
        if upper.hasPrefix("E") { return ["voltage-states1-sram", "voltage-states1"] }
        if upper.hasPrefix("P") { return ["voltage-states5-sram", "voltage-states5"] }
        return []
    }

    /// The keys a scan may try, in numeric order. Both reference machines keep their kHz
    /// tables under the `-sram` names. On the second one the plain names hold the same
    /// states in another encoding (65,536,000 divided by the frequency in MHz), which reads
    /// as a falling table of a few tens of MHz, so only the `-sram` names are scanned.
    static let scanKeys: [String] = (0..<64).map { "voltage-states\($0)-sram" }

    /// A table a CPU cluster could run by: strictly rising, starting at 300 MHz or above and
    /// ending between 2 and 10 GHz. The graphics tables on the second reference machine top
    /// out at 1620 MHz and the reciprocal tables fall, so neither passes.
    static func isPlausibleClusterTable(_ table: [Double]) -> Bool {
        guard let first = table.first, let last = table.last,
              first >= 300, (2_000...10_000).contains(last)
        else { return false }
        return zip(table, table.dropFirst()).allSatisfy { $0 < $1 }
    }

    /// §5.9.1's scan: the table key for each cluster channel that the pinned keys did not
    /// answer. Keyed by channel name; empty when every cluster has a pinned table, which is
    /// the first reference machine, where no key is scanned at all.
    ///
    /// A candidate must be plausible and hold exactly the cluster's count of active states,
    /// and may not be a key a pinned cluster already took. The clusters of one letter are
    /// answered together: as many candidates as clusters pair in order (`MCPU0` with
    /// `voltage-states22-sram`, `MCPU1` with `voltage-states23-sram` on the second reference
    /// machine), and several candidates that are the same table answer every cluster with
    /// the first. Anything else is ambiguous and answers nothing, as do two letters asking
    /// for the same count: a cluster is left without a table rather than given a guess.
    static func scanAssignment(
        channels: [IOReportChannel], candidateKeys: [String], tableFor: (String) -> [Double]?
    ) -> [String: String] {
        var claimed: Set<String> = []
        var unanswered: [(name: String, active: Int)] = []
        for channel in channels where isClusterChannel(name: channel.name) {
            let active = activeStates(channel.states).count
            if let key = tableKeys(forCluster: channel.name).first(where: { tableFor($0)?.count == active }) {
                claimed.insert(key)
            } else {
                unanswered.append((name: channel.name, active: active))
            }
        }
        guard !unanswered.isEmpty else { return [:] }

        var candidates: [(key: String, table: [Double])] = []
        for key in candidateKeys where !claimed.contains(key) {
            guard let table = tableFor(key), isPlausibleClusterTable(table) else { continue }
            candidates.append((key: key, table: table))
        }

        var letters: [String] = []
        var groups: [String: [(name: String, active: Int)]] = [:]
        for cluster in unanswered {
            let letter = String(cluster.name.uppercased().prefix(1))
            if groups[letter] == nil { letters.append(letter) }
            groups[letter, default: []].append(cluster)
        }

        var wanted: [Int: Int] = [:]
        var countByLetter: [String: Int] = [:]
        for letter in letters {
            let members = groups[letter] ?? []
            guard let count = members.first?.active, members.allSatisfy({ $0.active == count }) else { continue }
            countByLetter[letter] = count
            wanted[count, default: 0] += 1
        }

        var assignment: [String: String] = [:]
        for letter in letters {
            guard let count = countByLetter[letter], wanted[count] == 1 else { continue }
            let members = (groups[letter] ?? []).sorted { channelIndex($0.name) < channelIndex($1.name) }
            let matches = candidates.filter { $0.table.count == count }
            if matches.count == members.count {
                for (member, match) in zip(members, matches) { assignment[member.name] = match.key }
            } else if let first = matches.first, matches.allSatisfy({ $0.table == first.table }) {
                for member in members { assignment[member.name] = first.key }
            }
        }
        return assignment
    }

    /// §14.1's core counts for the cluster channels actually sampled. The per-core channel
    /// names answer first, exactly as before, and are used whenever they give every
    /// cluster channel a count: that is the first reference machine. The second one names
    /// its per-core channels another way (`MCPU05`, `PCPU3`), the names give no count, and
    /// the device tree answers instead. With neither, the counts stay unknown and
    /// `relabelled` shows each column under its channel's own name.
    static func settledCoreCounts(
        clusterNames: [String], fromCoreChannels: [String: Int],
        deviceTree nodes: [HardwareTopology.DeviceTreeCPU]
    ) -> [String: Int] {
        if !clusterNames.isEmpty, clusterNames.allSatisfy({ (fromCoreChannels[$0] ?? 0) > 0 }) {
            return fromCoreChannels
        }
        return coreCounts(clusterNames: clusterNames, deviceTree: nodes) ?? fromCoreChannels
    }

    /// Core counts per cluster channel from the device tree (§5.1.4), which is where the
    /// second reference machine's are read: channel letter is the device tree's cluster
    /// type, and the channel's digit is the cluster's position among that type's cluster
    /// ids, lowest first (`MCPU1` is the second `M` cluster, `PCPU` the first `P`).
    /// `nil` unless every channel finds its cluster and together they account for every
    /// core, so a partial answer is never used; the caller then falls back to the per-core
    /// channel names.
    static func coreCounts(
        clusterNames: [String], deviceTree nodes: [HardwareTopology.DeviceTreeCPU]
    ) -> [String: Int]? {
        guard !nodes.isEmpty, !clusterNames.isEmpty else { return nil }
        var coresByType: [String: [Int: Int]] = [:]
        for node in nodes {
            coresByType[node.clusterType.uppercased(), default: [:]][node.clusterID, default: 0] += 1
        }
        var counts: [String: Int] = [:]
        var claimed = 0
        for name in clusterNames {
            let upper = name.uppercased()
            guard counts[name] == nil, let clusters = coresByType[String(upper.prefix(1))] else { return nil }
            let ids = clusters.keys.sorted()
            let index = channelIndex(upper)
            guard ids.indices.contains(index), let count = clusters[ids[index]] else { return nil }
            counts[name] = count
            claimed += count
        }
        return claimed == nodes.count ? counts : nil
    }

    /// Core counts per cluster from `CPU Core Performance States`' names. The format is
    /// `{E|P}CPU{clusterDigit}{coreDigit}{0}` -- three digits, the first being the cluster
    /// index -- so `PCPU140` belongs to `PCPU1` and `PCPU040` to `PCPU`. Confirmed against
    /// the 2026-09-03 dump: `ECPU0xx` 4, `PCPU0xx` 5, `PCPU1xx` 5.
    static func coreCounts(from coreChannelNames: [String]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for raw in coreChannelNames {
            let upper = raw.uppercased()
            guard let prefix = ["ECPU", "PCPU"].first(where: { upper.hasPrefix($0) }) else { continue }
            let digits = upper.dropFirst(prefix.count)
            guard digits.count == 3, digits.allSatisfy(\.isNumber), let clusterDigit = digits.first else { continue }
            let cluster = clusterDigit == "0" ? prefix : prefix + String(clusterDigit)
            counts[cluster, default: 0] += 1
        }
        return counts
    }

    /// One `ClusterFrequency` per cluster channel, ordered `P0`, `P1`, `E` so the pane's
    /// column order does not depend on IOReport's enumeration order (§14.1). `tableFor` is
    /// the device-tree lookup, injected so this is testable: it is handed a key and returns
    /// that key's decoded MHz table, or `nil`. A key pairs only when its length equals this
    /// cluster's own active-state count -- `sample()`'s guard, applied per cluster (D-11).
    static func buildClusters(
        channels: [IOReportChannel],
        coreCounts: [String: Int],
        scanned: [String: String] = [:],
        tableFor: (String) -> [Double]?
    ) -> [ClusterFrequency] {
        var clusters: [ClusterFrequency] = []
        for channel in channels where isClusterChannel(name: channel.name) {
            let active = activeStates(channel.states)
            let activeNames = Set(active.map(\.name))
            let idle = channel.states.filter { !activeNames.contains($0.name) }

            // The pinned keys first, then the one the scan found for this channel, if any.
            var keys = tableKeys(forCluster: channel.name)
            if let found = scanned[channel.name] { keys.append(found) }
            var table: [Double]?
            var tableSource: String?
            for key in keys {
                guard let candidate = tableFor(key), candidate.count == active.count else { continue }
                table = candidate
                tableSource = "device-tree:\(key)"
                break
            }

            let total = (idle + active).reduce(UInt64(0)) { $0 + $1.residency }
            func fraction(_ residency: UInt64) -> Double { total == 0 ? 0 : Double(residency) / Double(total) }
            var states = idle.map {
                ClusterFrequency.State(name: $0.name, megahertz: nil, residencyFraction: fraction($0.residency), isIdle: true)
            }
            for (index, state) in active.enumerated() {
                states.append(ClusterFrequency.State(
                    name: state.name, megahertz: table?[index], residencyFraction: fraction(state.residency), isIdle: false
                ))
            }

            let residencies = active.map { Int64(clamping: $0.residency) }
            clusters.append(ClusterFrequency(
                name: channel.name, label: clusterLabel(for: channel.name),
                coreCount: coreCounts[channel.name] ?? 0, states: states,
                averageMegahertz: table.flatMap { weightedMean(residencies: residencies, frequenciesMHz: $0) },
                maxMegahertz: table?.max(),
                tableSource: tableSource, missingTableKey: tableSource == nil ? keys.first : nil
            ))
        }
        // The name settles a tie, so channels that are not yet paired with a tier (they
        // all rank 0) still come out in one order whatever IOReport's was.
        return clusters.sorted {
            rank($0.label) != rank($1.label) ? rank($0.label) < rank($1.label) : $0.name < $1.name
        }
    }

    /// `P{n}` -> `n`, `E{n}` -> `1000 + n`: the fixed column order.
    private static func rank(_ label: String) -> Int {
        (label.hasPrefix("E") ? 1000 : 0) + (Int(label.dropFirst()) ?? 0)
    }

    /// §5.1.4 applied to §14.1's columns: which tier a cluster channel belongs to is worked
    /// out from core counts, and the columns are then ordered fastest tier first.
    ///
    /// IOReport's channel letters (`ECPU`, `PCPU`) are the kernel's cluster types, not tier
    /// names. On the first reference machine the two agree. A chip whose lower tier is not
    /// an efficiency tier may keep the letters while `sysctl` names the tiers differently,
    /// and then a column captioned from the channel letter would contradict every other
    /// caption in the app.
    ///
    /// The channels are grouped by letter and each group is paired with one tier. A chip
    /// with two tiers and exactly the `P` and `E` channels is paired by the kernel's own
    /// order, level 0 with `P`, and the counts only have to agree: that is what pairs two
    /// tiers of one size. Otherwise a group that carries the tier's own letter and exactly
    /// its core count is taken first, then whatever is left, by core count alone and only
    /// when that count is unambiguous. A group whose letter is its tier's keeps §14.1's
    /// labels untouched. A group paired another way is relabelled with the tier's letter.
    /// If any tier cannot be paired, or any core count is unknown, no column is given a
    /// tier's letter it did not already carry (`unpairedLabels`): a guess is never shown as
    /// a label.
    static func relabelled(_ clusters: [ClusterFrequency], topology: HardwareTopology) -> [ClusterFrequency] {
        var letters: [String] = []
        var groups: [String: [ClusterFrequency]] = [:]
        for cluster in clusters {
            let letter = String(cluster.name.uppercased().prefix(1))
            if groups[letter] == nil { letters.append(letter) }
            groups[letter, default: []].append(cluster)
        }
        var totals: [String: Int] = [:]
        for letter in letters {
            totals[letter] = (groups[letter] ?? []).reduce(0) { $0 + $1.coreCount }
        }

        let tiers = topology.tiers
        guard !clusters.isEmpty, letters.count == tiers.count,
              letters.allSatisfy({ (totals[$0] ?? 0) > 0 })
        else { return unpairedLabels(clusters, topology: topology) }

        var letterByTier = [String?](repeating: nil, count: tiers.count)
        var unpaired = letters

        // The kernel orders its performance levels by cluster type: level 0 is the `P` type
        // and level 1 the `E` type (`cpu_type_for_perflevel`, XNU `bsd/kern/kern_mib.c`),
        // whatever the levels are called. With two tiers and both letters present that is
        // the pairing, equal sizes included, and the counts only have to agree. The loops
        // below then find nothing left to pair.
        if tiers.count == 2, Set(letters) == ["E", "P"] {
            guard totals["P"] == tiers[0].logicalCores, totals["E"] == tiers[1].logicalCores else {
                return unpairedLabels(clusters, topology: topology)
            }
            letterByTier = ["P", "E"]
            unpaired = []
        }

        for (position, tier) in tiers.enumerated() {
            guard unpaired.contains(tier.letter), totals[tier.letter] == tier.logicalCores else { continue }
            letterByTier[position] = tier.letter
            unpaired.removeAll { $0 == tier.letter }
        }
        for (position, tier) in tiers.enumerated() where letterByTier[position] == nil {
            let candidates = unpaired.filter { totals[$0] == tier.logicalCores }
            var rivals = 0
            for (other, otherTier) in tiers.enumerated()
            where letterByTier[other] == nil && otherTier.logicalCores == tier.logicalCores {
                rivals += 1
            }
            guard candidates.count == 1, rivals == 1 else {
                return unpairedLabels(clusters, topology: topology)
            }
            letterByTier[position] = candidates[0]
            unpaired.removeAll { $0 == candidates[0] }
        }

        var result: [ClusterFrequency] = []
        for (position, tier) in tiers.enumerated() {
            guard let letter = letterByTier[position] else {
                return unpairedLabels(clusters, topology: topology)
            }
            let members = (groups[letter] ?? []).sorted { channelIndex($0.name) < channelIndex($1.name) }
            for (index, cluster) in members.enumerated() {
                let label = letter == tier.letter
                    ? cluster.label
                    : HardwareTopology.clusterLabel(letter: tier.letter, indexInTier: index,
                                                    clustersInTier: members.count)
                result.append(ClusterFrequency(
                    name: cluster.name, label: label, coreCount: cluster.coreCount, states: cluster.states,
                    averageMegahertz: cluster.averageMegahertz, maxMegahertz: cluster.maxMegahertz,
                    tableSource: cluster.tableSource, missingTableKey: cluster.missingTableKey
                ))
            }
        }
        return result
    }

    /// The labels shown when the channels could not be paired with tiers. Where the channel
    /// letters are exactly the tier letters (the classic `P` and `E`), §14.1's labels
    /// already say the right thing and nothing changes. Anywhere else a channel letter shown
    /// as a tier would be a guess, so each column carries the channel's own name (`PCPU`,
    /// `ECPU1`), which claims nothing about tiers.
    static func unpairedLabels(_ clusters: [ClusterFrequency], topology: HardwareTopology) -> [ClusterFrequency] {
        let channelLetters = Set(clusters.map { String($0.name.uppercased().prefix(1)) })
        let tierLetters = Set(topology.tiers.map(\.letter))
        guard topology.tiers.count > 1, channelLetters != tierLetters else { return clusters }
        return clusters.map { cluster in
            ClusterFrequency(
                name: cluster.name, label: cluster.name, coreCount: cluster.coreCount, states: cluster.states,
                averageMegahertz: cluster.averageMegahertz, maxMegahertz: cluster.maxMegahertz,
                tableSource: cluster.tableSource, missingTableKey: cluster.missingTableKey
            )
        }
    }

    /// `PCPU` -> 0, `PCPU1` -> 1: the cluster's index within its channel letter.
    private static func channelIndex(_ name: String) -> Int {
        Int(name.dropFirst(4)) ?? 0
    }

    /// §14.1's core counts, read **once**, from one `IOReportCopyChannelsInGroup` rather
    /// than a second live subscription -- a subscription holds two CF objects for the
    /// process's life for a number that cannot change while the machine is running.
    /// The caller owns the result and releases it on every path out.
    private static func readCoreCounts() -> [String: Int] {
        guard let raw = IOReport.copyChannelsInGroup("CPU Stats", "CPU Core Performance States")
        else { return [:] }
        defer { IOReport.releaseRaw(raw) }
        return coreCounts(from: IOReport.decodeChannels(raw).map(\.name))
    }

    /// Memoised device-tree lookup for `buildClusters`' `tableFor`.
    private mutating func table(forKey key: String) -> [Double]? {
        if let cached = tableCache[key] { return cached }
        let decoded = Self.readDeviceTreeProperty(key).flatMap(Self.decodeVoltageStates)
        tableCache.updateValue(decoded, forKey: key)
        return decoded
    }
}
