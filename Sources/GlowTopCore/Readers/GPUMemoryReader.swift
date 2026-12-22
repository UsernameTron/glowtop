import Foundation
import IOKit
import Metal

/// SPEC.md §5.6.8. Memory the GPU holds, against the most it is advised to hold.
///
/// On a unified-memory Mac this is the number that decides whether a large local model fits:
/// GPU allocations are wired, so they cannot be compressed or swapped, and they are taken
/// from the same pool everything else uses.
public struct GPUMemorySample: Sendable, Codable, Equatable {
    /// `PerformanceStatistics`' `In use system memory`, bytes.
    public let inUseBytes: UInt64
    /// `PerformanceStatistics`' `Alloc system memory`, bytes. `nil` when the key is absent.
    public let allocatedBytes: UInt64?
    /// Metal's `recommendedMaxWorkingSetSize`: the documented, public figure for how much
    /// the GPU can hold without affecting performance. `nil` when no Metal device answers.
    public let limitBytes: UInt64?
    /// `iogpu.wired_limit_mb` when it is set above zero: the operator raised (or lowered)
    /// the limit by hand. `nil` at the system default.
    public let limitOverrideMegabytes: Int?
    /// `inUseBytes / limitBytes`. Above 1 when the GPU holds more than advised. `nil`
    /// without a limit.
    public let fractionOfLimit: Double?

    public init(
        inUseBytes: UInt64, allocatedBytes: UInt64?, limitBytes: UInt64?,
        limitOverrideMegabytes: Int?, fractionOfLimit: Double?
    ) {
        self.inUseBytes = inUseBytes
        self.allocatedBytes = allocatedBytes
        self.limitBytes = limitBytes
        self.limitOverrideMegabytes = limitOverrideMegabytes
        self.fractionOfLimit = fractionOfLimit
    }

    /// Bytes left under the limit; zero when the GPU already holds more than advised.
    public var headroomBytes: UInt64? {
        limitBytes.map { $0 > inUseBytes ? $0 - inUseBytes : 0 }
    }

    /// Bytes held beyond the limit; zero at or under it.
    public var overLimitBytes: UInt64? {
        limitBytes.map { inUseBytes > $0 ? inUseBytes - $0 : 0 }
    }
}

/// SPEC.md §5.6.8. The advised limit and the `iogpu.wired_limit_mb` value it was read under.
///
/// The sysctl can be changed while the app runs, so a limit read once at launch goes stale
/// the moment someone raises it to fit a model. The limit is read again whenever the
/// sysctl's value differs from the one it was last read under, and not otherwise.
public struct GPUMemoryLimit: Sendable {
    private var resolved = false
    private var readUnder: Int?
    private var limit: UInt64?

    public init() {}

    /// The limit that goes with `megabytes`, calling `read` only when that value is new.
    mutating func current(wiredLimitMegabytes megabytes: Int?, read: () -> UInt64?) -> UInt64? {
        if !resolved || megabytes != readUnder {
            resolved = true
            readUnder = megabytes
            limit = read()
        }
        return limit
    }
}

/// SPEC.md §5.6.8 -- **private** (registry keys undocumented), limit **public** (Metal).
/// Stateless: each call is one registry read, no delta, so there is no warming state.
public enum GPUMemoryReader {
    static let inUseKey = "In use system memory"
    static let allocatedKey = "Alloc system memory"

    /// Metal's advised working set for the default GPU, read now. The device is created,
    /// asked, and released; nothing here keeps a GPU context alive.
    public static func readMetalLimitBytes() -> UInt64? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let limit = device.recommendedMaxWorkingSetSize
        return limit > 0 ? limit : nil
    }

    /// The same figure for a caller that keeps no state between calls.
    public static var metalLimitBytes: UInt64? { readMetalLimitBytes() }

    /// One reading. `limit` is the caller's, so the Metal device is asked again only when
    /// `iogpu.wired_limit_mb` has changed since the last call.
    public static func sample(limit: inout GPUMemoryLimit) -> Snapshot<GPUMemorySample> {
        guard !PrivateAPI.disabled else { return .unavailable(reason: PrivateAPI.disabledReason) }
        guard let statistics = readStatistics() else { return .unavailable(reason: "no matching IOService") }
        let wiredLimit = Sysctl.integer("iogpu.wired_limit_mb")
        let limitBytes = limit.current(wiredLimitMegabytes: wiredLimit, read: readMetalLimitBytes)
        guard let sample = compose(
            statistics: statistics, limitBytes: limitBytes, limitOverrideMegabytes: wiredLimit
        ) else { return .unavailable(reason: "key not present") }
        return .value(sample, timestamp: ContinuousClock().now)
    }

    /// One reading with no history, for a caller that keeps none (the probe).
    public static func sample() -> Snapshot<GPUMemorySample> {
        var limit = GPUMemoryLimit()
        return sample(limit: &limit)
    }

    /// Pure: the arithmetic and the "an override of zero is no override" rule, testable from
    /// a fixture dictionary with no GPU.
    static func compose(
        statistics: [String: UInt64], limitBytes: UInt64?, limitOverrideMegabytes: Int?
    ) -> GPUMemorySample? {
        guard let inUse = statistics[inUseKey] else { return nil }
        let limit = limitBytes.flatMap { $0 > 0 ? $0 : nil }
        // Not clamped above 1: the GPU can hold more than Metal advises, and a reading
        // pinned at 100 % would hide how far past the figure it is.
        let fraction = limit.map { max(0, Double(inUse) / Double($0)) }
        return GPUMemorySample(
            inUseBytes: inUse,
            allocatedBytes: statistics[allocatedKey],
            limitBytes: limit,
            limitOverrideMegabytes: limitOverrideMegabytes.flatMap { $0 > 0 ? $0 : nil },
            fractionOfLimit: fraction
        )
    }

    /// The numeric entries of the first `IOAccelerator`'s `PerformanceStatistics` that
    /// carries the in-use key; failing that, of the first that carries any. Every matched
    /// service and the iterator released on every path out (`DiskProvider`'s pattern).
    public static func readStatistics() -> [String: UInt64]? {
        guard let matching = IOServiceMatching("IOAccelerator") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var fallback: [String: UInt64]?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let raw = IORegistryEntryCreateCFProperty(
                service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? [String: Any] else { continue }

            var numbers: [String: UInt64] = [:]
            for (key, value) in raw {
                if let number = value as? NSNumber { numbers[key] = number.uint64Value }
            }
            if numbers[inUseKey] != nil { return numbers }
            if fallback == nil, !numbers.isEmpty { fallback = numbers }
        }
        return fallback
    }
}
