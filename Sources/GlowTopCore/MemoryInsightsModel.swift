import Foundation

public struct MemoryAllocationPoint: Sendable, Equatable {
    public let observedAt: ContinuousClock.Instant
    public let allocatedBytes: UInt64?

    public init(observedAt: ContinuousClock.Instant, allocatedBytes: UInt64?) {
        self.observedAt = observedAt
        self.allocatedBytes = allocatedBytes
    }
}

/// A readable process, not an application's complete memory footprint. RSS is not additive
/// with system allocation or with other processes because memory may be shared.
public struct MemoryProcessModel: Sendable, Equatable {
    public let pid: Int32
    public let name: String
    public let residentText: String
    public let residentBytes: UInt64

    public init(pid: Int32, name: String, residentText: String, residentBytes: UInt64 = 0) {
        self.pid = pid
        self.name = name
        self.residentText = residentText
        self.residentBytes = residentBytes
    }
}

/// SPEC.md §5.5.6. The one rule for a process's memory figure, wherever one is shown: the
/// Memory card's list, the Processes pane's Memory column, Summary's process table and the
/// Services pane.
public enum ProcessMemory {
    /// Footprint when any row of the snapshot has one, resident size when none does. Taken
    /// from the whole snapshot, never from a filtered part of it.
    public static func measure(_ rows: [ProcessRow]) -> MemoryMeasure {
        rows.contains { $0.footprintBytes != nil } ? .footprint : .resident
    }

    /// The row's figure by that measure. `nil` for a row with no footprint in a snapshot
    /// read by footprint: a resident size beside its neighbours' footprints would rank the
    /// process against a different measure.
    public static func bytes(_ row: ProcessRow, measure: MemoryMeasure) -> UInt64? {
        switch measure {
        case .footprint: return row.footprintBytes
        case .resident: return row.residentBytes
        }
    }

    /// `bytes` in §4.9's byte format, or the placeholder.
    public static func text(_ row: ProcessRow, measure: MemoryMeasure) -> String {
        bytes(row, measure: measure).map { Format.bytes($0) } ?? Format.unknown
    }
}

/// Which per-process figure the list is ranked and labelled by (§5.5.6).
public enum MemoryMeasure: Sendable, Equatable {
    /// `pti_resident_size`: pages in RAM right now. What every release before 1.3 showed,
    /// and still the fallback when no footprint is readable.
    case resident
    /// `ri_phys_footprint`: what Activity Monitor's Memory column is built on. Counts a
    /// process's compressed and swapped memory too.
    case footprint

    /// The list's caption. Never "used by": neither figure is additive across processes.
    public func note(stale: Bool) -> String {
        switch self {
        case .resident: stale ? "Last RSS reading · not additive" : "Relative resident memory · not additive"
        case .footprint: stale ? "Last footprint reading · not additive" : "Relative memory footprint · not additive"
        }
    }

    /// What VoiceOver says after a row's amount.
    public var spokenName: String {
        switch self {
        case .resident: "resident memory"
        case .footprint: "memory footprint"
        }
    }
}

/// SPEC.md §4.5. Formatted supporting quantities for the memory-first Summary card.
/// Pressure remains the health signal; neither these quantities nor process RSS imply a cause.
public struct MemoryInsightsModel: Sendable, Equatable {
    public let allocatedText: String
    public let compressedText: String
    public let reclaimableText: String
    public let swapText: String
    /// The swap quantity's caption: `Swap`, or `Swap · 12.4 MB/s` while the swap file is
    /// being read or written (§5.2.5).
    public let swapLabel: String
    /// Which figure `largestProcesses` is ranked by.
    public let processMeasure: MemoryMeasure
    public let suggestion: String
    public let largestProcesses: [MemoryProcessModel]
    public let processState: CardState
    public let physicalCapacity: UInt64?
    public let allocatedBytes: UInt64?
    public let compressedBytes: UInt64?
    public let allocationHistory: [MemoryAllocationPoint]
    public let historyEndAt: ContinuousClock.Instant?

    public var allocatedAmountText: String { allocatedBytes.map(Format.bytes) ?? allocatedText }

    /// Fractions share the physical-capacity denominator. Compression occupies the end
    /// of allocation, never an additional pool. Invalid composition has no graphic.
    public var capacitySegments: (allocated: Double, compressed: Double)? {
        guard let capacity = physicalCapacity, capacity > 0,
              let allocated = allocatedBytes, let compressed = compressedBytes,
              allocated <= capacity, compressed <= allocated else { return nil }
        return (Double(allocated) / Double(capacity), Double(compressed) / Double(capacity))
    }

    public var processBarFractions: [Double] {
        let largest = largestProcesses.map(\.residentBytes).max() ?? 0
        return largestProcesses.map { largest == 0 ? 0 : Double($0.residentBytes) / Double(largest) }
    }

    /// Visible state text for the process list, independent of memory-provider freshness.
    public var processStatusText: String {
        switch processState {
        case .live: largestProcesses.isEmpty ? "No readable processes" : ""
        case .warming: "Waiting for processes"
        case .unavailable: "Processes unavailable"
        case .stalled: "Last reading · stale"
        }
    }

    public init(allocatedText: String, compressedText: String, reclaimableText: String,
                swapText: String, suggestion: String, largestProcesses: [MemoryProcessModel],
                processState: CardState, physicalCapacity: UInt64? = nil,
                allocationHistory: [MemoryAllocationPoint] = [], historyEndAt: ContinuousClock.Instant? = nil,
                allocatedBytes: UInt64? = nil, compressedBytes: UInt64? = nil,
                swapLabel: String = "Swap", processMeasure: MemoryMeasure = .resident) {
        self.swapLabel = swapLabel
        self.processMeasure = processMeasure
        self.allocatedText = allocatedText
        self.compressedText = compressedText
        self.reclaimableText = reclaimableText
        self.swapText = swapText
        self.suggestion = suggestion
        self.largestProcesses = largestProcesses
        self.processState = processState
        self.physicalCapacity = physicalCapacity
        self.allocatedBytes = allocatedBytes
        self.compressedBytes = compressedBytes
        self.allocationHistory = allocationHistory
        self.historyEndAt = historyEndAt
    }

    public static func project(_ frames: SummaryFrames) -> MemoryInsightsModel {
        project(memory: frames.memory, processes: frames.processes,
                allocationHistory: frames.memoryObservations.map {
                    MemoryAllocationPoint(observedAt: $0.observedAt,
                                          allocatedBytes: $0.state == .live ? $0.value?.resident : nil)
                }, historyEndAt: frames.capturedAt)
    }

    /// The frame states are already age-checked by MetricStore. Do not override them just
    /// because a last successful payload is retained through warming or read failures.
    static func project(memory: MetricStore.Frame<MemorySample>,
                        processes: MetricStore.Frame<ProcessSample>,
                        allocationHistory: [MemoryAllocationPoint] = [],
                        historyEndAt: ContinuousClock.Instant? = nil) -> MemoryInsightsModel {
        let memoryState = CardState(memory.state)
        let reading = memoryState == .live || memoryState == .stalled ? memory.current : nil
        let missingValue = memoryState == .warming ? "Waiting" : "Unavailable"
        let interpretation = MemoryInterpretation(sample: memory.current, frameState: memory.state)

        let processState: CardState = processes.state == .live && processes.current == nil
            ? .unavailable(reason: "No successful process reading") : CardState(processes.state)
        let processReading = processState == .live || processState == .stalled ? processes.current : nil
        let ranking = rankedByMemory(processReading?.rows ?? [])
        let largest = ranking.rows.prefix(3).map {
            MemoryProcessModel(pid: $0.pid, name: $0.name, residentText: Format.bytes($0.bytes),
                               residentBytes: $0.bytes)
        }
        let swapActivity: Double? = reading?.activity.flatMap { activity -> Double? in
            activity.isSwapping ? activity.swapBytesPerSecond : nil
        }

        return MemoryInsightsModel(
            allocatedText: reading.map { "\(Format.bytes($0.resident)) / \(Format.bytes($0.total))" } ?? missingValue,
            compressedText: reading.map { Format.bytes($0.compressed) } ?? missingValue,
            reclaimableText: reading.map { Format.bytes($0.reclaimable) } ?? missingValue,
            swapText: reading.flatMap(\.swapUsed).map(Format.bytes) ?? missingValue,
            suggestion: interpretation.suggestion,
            largestProcesses: largest, processState: processState,
            physicalCapacity: memory.current.flatMap { $0.total > 0 ? $0.total : nil },
            allocationHistory: allocationHistory, historyEndAt: historyEndAt,
            allocatedBytes: reading?.resident, compressedBytes: reading?.compressed,
            swapLabel: swapActivity.map { "Swap · \(Format.byteRate($0))" } ?? "Swap",
            processMeasure: ranking.measure
        )
    }

    /// One row of a ranking: the process and the figure it was ranked by.
    struct RankedProcess: Sendable, Equatable {
        let pid: Int32
        let name: String
        let bytes: UInt64
    }

    /// §5.5.6. Largest first, ties broken by PID so the order cannot flicker. By footprint
    /// over the rows that have one; by resident size over every row when none does. The two
    /// figures are never mixed in one list: a footprint next to a resident size would rank
    /// a process against a different measure of its neighbour.
    static func rankedByMemory(_ rows: [ProcessRow]) -> (rows: [RankedProcess], measure: MemoryMeasure) {
        let withFootprint = rows.compactMap { row in
            row.footprintBytes.map { RankedProcess(pid: row.pid, name: row.name, bytes: $0) }
        }
        let measure: MemoryMeasure = withFootprint.isEmpty ? .resident : .footprint
        let candidates = withFootprint.isEmpty
            ? rows.map { RankedProcess(pid: $0.pid, name: $0.name, bytes: $0.residentBytes) }
            : withFootprint
        let sorted = candidates.sorted { $0.bytes == $1.bytes ? $0.pid < $1.pid : $0.bytes > $1.bytes }
        return (sorted, measure)
    }

    /// §5.2.5 and §5.5.6, as paragraphs for the Memory card's Details text: wired memory,
    /// paging and swap activity, how well the compressor is doing, and the five largest
    /// processes. Supporting quantities, like everything else there: pressure is the verdict.
    public static func depthLines(memory: MemorySample?, processes: ProcessSample?) -> [String] {
        var lines: [String] = []
        if let memory {
            lines.append("Wired: \(Format.bytes(memory.wired)). Wired memory cannot be compressed or moved to swap; what the GPU holds is counted here.")
            if let ratio = memory.compressorRatio {
                lines.append(String(format: "Compressor: holding about %.1f times the memory it occupies.", ratio))
            }
            if let activity = memory.activity {
                lines.append("Swap activity: \(Format.byteRate(activity.swapOutBytesPerSecond)) out, \(Format.byteRate(activity.swapInBytesPerSecond)) in. Paging: \(Format.byteRate(activity.pageOutBytesPerSecond)) out, \(Format.byteRate(activity.pageInBytesPerSecond)) in.")
                lines.append("Sustained swap activity means memory in use is being moved to and from the disk. Rates are averaged over about one second. Source: host_statistics64 page counters.")
            } else {
                lines.append("Swap and paging activity: waiting for a second reading.")
            }
        }
        let ranking = rankedByMemory(processes?.rows ?? [])
        if !ranking.rows.isEmpty {
            let names = ranking.rows.prefix(5).enumerated().map { index, row in
                "\(index + 1). \(row.name) \(Format.bytes(row.bytes))"
            }
            let heading = ranking.measure == .footprint
                ? "Largest by memory footprint (the figure behind Activity Monitor's Memory column; it includes compressed and swapped memory):"
                : "Largest by resident memory:"
            lines.append(([heading] + names).joined(separator: "\n"))
            lines.append("Readable processes only. The figures are not additive: processes share memory.")
        }
        return lines
    }
}
