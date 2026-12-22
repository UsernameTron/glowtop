import Foundation

/// SPEC.md §4.11. The kernel returns dispatch pressure flags, not its internal VM levels.
/// Unknown and unreadable values are never inferred from allocation, compression, or swap.
public enum MemoryPressureState: String, Sendable, Equatable {
    case comfortable, warning, critical, unknown, unavailable, warming, stale

    public var label: String {
        switch self {
        case .comfortable: "Memory is comfortable"
        case .warning: "Memory is under pressure"
        case .critical: "Memory pressure is high"
        case .unknown: "Memory pressure is unknown"
        case .unavailable: "Memory reading is unavailable"
        case .warming: "Waiting for memory reading"
        case .stale: "Memory reading is stale"
        }
    }

    public var colorToken: String {
        switch self {
        case .comfortable: "textSecondary"
        case .warning: "warning"
        case .critical: "critical"
        case .unknown, .unavailable, .warming, .stale: "textDisabled"
        }
    }

    public var isKnown: Bool {
        self == .comfortable || self == .warning || self == .critical
    }
}

/// One historical observation's interpretation; newer states cannot recolor older points.
public struct MemoryPressurePoint: Sendable, Equatable {
    public let observedAt: ContinuousClock.Instant
    public let state: MemoryPressureState
    public var colorToken: String { state.colorToken }
    public var label: String { state.label }

    public init(observedAt: ContinuousClock.Instant, state: MemoryPressureState) {
        self.observedAt = observedAt
        self.state = state
    }
}

public struct MemoryInterpretation: Sendable, Equatable {
    public let state: MemoryPressureState
    public let reason: String?
    public var headline: String { state.label }
    public var colorToken: String { state.colorToken }
    public var badge: String {
        switch state {
        case .comfortable: "Comfortable"
        case .warning: "Under pressure"
        case .critical: "High pressure"
        case .unknown: reason == "permission denied" ? "Permission denied" : "Unknown pressure"
        case .unavailable: reason == "permission denied" ? "Permission denied" : "Unavailable"
        case .warming: "Waiting"
        case .stale: "Stale"
        }
    }
    public var explanation: String {
        switch state {
        case .comfortable: "macOS has enough memory for current work. High allocation alone is normal."
        case .warning: "macOS is working harder to make room for current work."
        case .critical: "macOS reports high memory pressure; current work may slow down."
        case .unknown: "macOS did not provide a recognized memory-pressure reading. Allocation alone cannot tell whether memory needs attention."
        case .unavailable: "The memory reading could not be obtained. \(reason ?? "The source did not provide a reason.")"
        case .warming: "Waiting for a current memory reading before assessing memory."
        case .stale: "The last reading is no longer current. Its values do not establish current memory health."
        }
    }
    public var suggestion: String {
        switch state {
        case .warning: "If your Mac feels slow, close an unused app or browser tab."
        case .critical: "Closing an unused app or browser tab may help."
        case .stale: "Refresh readings with ⌘R."
        default: ""
        }
    }
    public var verdict: Verdict {
        let level: Verdict.Level = state == .critical ? .critical : state == .warning ? .elevated : .normal
        return Verdict(badge, level, colorToken: colorToken)
    }

    public init(sample: MemorySample?, frameState: MetricState) {
        switch frameState {
        case .warming:
            state = .warming; reason = nil
        case .stalled:
            state = .stale; reason = nil
        case .unavailable(let message):
            state = .unavailable; reason = message
        case .live:
            reason = sample?.pressureUnavailableReason
            guard let sample else { state = .unavailable; return }
            switch sample.pressureLevel {
            case 1: state = .comfortable
            case 2: state = .warning
            case 4: state = .critical
            default: state = .unknown
            }
        }
    }

    public static func history(_ observations: [TimestampedObservation<MemorySample>]) -> [MemoryPressurePoint] {
        observations.map {
            MemoryPressurePoint(observedAt: $0.observedAt,
                                state: MemoryInterpretation(sample: $0.value, frameState: $0.state).state)
        }
    }

    public func details(sample: MemorySample?, sampledAt: ContinuousClock.Instant?,
                        now: ContinuousClock.Instant) -> String {
        var lines = [
            headline, explanation,
            "Source: kern.memorystatus_vm_pressure_level (OS-reported kernel state).",
            "Recognized values: 1 normal, 2 warning, 4 critical. This is not a reconstruction of Activity Monitor's graph.",
            "Raw pressure: \(sample?.pressureLevel.map(String.init) ?? "unavailable").",
            ReadingDescription.age(sampledAt, now: now)
        ]
        if let reason { lines.append("Source status: \(reason).") }
        if let sample {
            lines.append("Allocation: \(Format.bytes(sample.resident)) resident of \(Format.bytes(sample.total)).")
            lines.append("Resident = active + wired + compressed pages × page size.")
            lines.append("Compressed: \(Format.bytes(sample.compressed)); reclaimable: \(Format.bytes(sample.reclaimable)); free: \(Format.bytes(sample.free)); swap used: \(sample.swapUsed.map(Format.bytes) ?? "Unavailable").")
            lines.append("Compressed memory is included in allocation. Reclaimable memory may be reused by macOS; it is not guaranteed free capacity.")
            lines.append("Allocation source: host_statistics64; total: hw.memsize; swap: vm.swapusage. Swap can remain in use after pressure recovers.")
        }
        if !suggestion.isEmpty { lines.append(suggestion) }
        return lines.joined(separator: "\n\n")
    }
}

public enum ReadingDescription {
    public static func interval(_ seconds: Double) -> String {
        String(format: "Measured interval: %.3f seconds.", seconds)
    }

    public static func age(_ sampledAt: ContinuousClock.Instant?, now: ContinuousClock.Instant) -> String {
        guard let sampledAt else { return "No successful sample yet." }
        let elapsed = sampledAt.duration(to: now).components
        let seconds = max(0, Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18)
        return String(format: "Last successful sample: %.1f seconds ago.", seconds)
    }
}

/// SPEC.md §4.11. Time-weighted activity over actual observation intervals, excluding gaps.
/// A missing observation breaks the interval; it cannot extend an older value through a gap.
public enum ActivityWindow {
    public static func mean(_ observations: [TimestampedObservation<Double>],
                            endingAt now: ContinuousClock.Instant,
                            seconds: Double = 10, interval: Duration) -> Double? {
        let start = now.advanced(by: .seconds(-seconds))
        var weighted = 0.0
        var duration = 0.0
        for (index, observation) in observations.enumerated() {
            guard observation.state == .live, let value = observation.value, value.isFinite,
                  observation.observedAt > start, observation.observedAt <= now else { continue }
            let previousAt = index > 0 ? observations[index - 1].observedAt
                : observation.observedAt.advanced(by: .zero - interval)
            let lowerBound = max(start, max(previousAt, observation.observedAt.advanced(by: .zero - interval)))
            let components = lowerBound.duration(to: observation.observedAt).components
            let weight = Double(components.seconds) + Double(components.attoseconds) * 1e-18
            guard weight > 0 else { continue }
            weighted += value * weight
            duration += weight
        }
        return duration > 0 ? weighted / duration : nil
    }
}
