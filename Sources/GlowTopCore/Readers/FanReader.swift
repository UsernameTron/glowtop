import Foundation

/// SPEC.md §5.11. One reading of every fan the SMC reports.
public struct FanSample: Sendable, Codable, Equatable {
    public struct Fan: Sendable, Codable, Equatable {
        public let index: Int
        /// Current speed, revolutions per minute.
        public let rpm: Double
        /// The controller's own floor and ceiling for this fan. `nil` when the key is absent.
        public let minimumRPM: Double?
        public let maximumRPM: Double?
        /// `(rpm - minimum) / (maximum - minimum)`, clamped 0...1. `nil` without both bounds,
        /// so a fan with no stated range is never drawn as a percentage of a guessed one.
        public let fractionOfRange: Double?

        public init(index: Int, rpm: Double, minimumRPM: Double?, maximumRPM: Double?, fractionOfRange: Double?) {
            self.index = index
            self.rpm = rpm
            self.minimumRPM = minimumRPM
            self.maximumRPM = maximumRPM
            self.fractionOfRange = fractionOfRange
        }
    }

    public let fans: [Fan]
    /// Fans the controller counted but whose speed read outside §5.11.2's range, by index,
    /// so a garbage reading is visible in the probe rather than silently removed.
    public let rejected: [Int]

    public init(fans: [Fan], rejected: [Int]) {
        self.fans = fans
        self.rejected = rejected
    }

    /// The busiest fan's share of its range: the Cooling tile's headline fraction.
    public var maxFractionOfRange: Double? {
        fans.compactMap(\.fractionOfRange).max()
    }

    public var maxRPM: Double? {
        fans.map(\.rpm).max()
    }
}

/// SPEC.md §5.11 -- **private**. Fan speeds from the System Management Controller, the path
/// §5.8.1 deferred until a Mac with fans worth reading joined the project. Read-only, and
/// every failure is an `.unavailable` with a reason from §5.0.5's closed list.
public struct FanReader: Sendable {
    /// §5.11.2's plausibility range. No desktop or notebook fan in this family spins faster;
    /// a reading outside it is a decoding error, not a fast fan.
    static let rpmRange = 0.0...12_000.0
    /// The most fans this reader will ask about, whatever `FNum` claims.
    static let maximumFans = 8

    private var connection: SMCConnection?
    private var connectionResolved = false

    public init() {}

    public mutating func sample() -> Snapshot<FanSample> {
        guard !PrivateAPI.disabled else { return .unavailable(reason: PrivateAPI.disabledReason) }
        if !connectionResolved {
            connectionResolved = true
            connection = SMCConnection()
        }
        guard let connection else { return .unavailable(reason: "no matching IOService") }

        switch Self.compose(read: { connection.number($0) }) {
        case .success(let sample): return .value(sample, timestamp: ContinuousClock().now)
        case .failure(let failure): return .unavailable(reason: failure.reason)
        }
    }

    struct Failure: Error, Equatable {
        let reason: String
    }

    /// Everything after the wire read, so the rules are testable from a dictionary of key
    /// values with no SMC. `read` returns a key's decoded number or `nil` when it is absent.
    static func compose(read: (String) -> Double?) -> Result<FanSample, Failure> {
        guard let reported = read("FNum") else { return .failure(Failure(reason: "key not present")) }
        // `FNum` is one byte on every Mac read so far. A number that could not be a fan
        // count is refused before it is converted: `Int(_:)` traps on one it cannot hold.
        guard reported.isFinite, reported >= 0, reported <= 255 else {
            return .failure(Failure(reason: "value out of range"))
        }
        let count = Int(reported.rounded())
        // A Mac that reports zero fans has none: that is the machine, not a fault.
        guard count > 0 else { return .failure(Failure(reason: "unsupported on this Mac")) }

        var fans: [FanSample.Fan] = []
        var rejected: [Int] = []
        for index in 0..<min(count, maximumFans) {
            guard let rpm = read("F\(index)Ac") else { continue }
            guard rpmRange.contains(rpm) else {
                rejected.append(index)
                continue
            }
            let minimum = read("F\(index)Mn").flatMap { rpmRange.contains($0) ? $0 : nil }
            let maximum = read("F\(index)Mx").flatMap { rpmRange.contains($0) ? $0 : nil }
            fans.append(FanSample.Fan(
                index: index, rpm: rpm, minimumRPM: minimum, maximumRPM: maximum,
                fractionOfRange: fraction(rpm: rpm, minimum: minimum, maximum: maximum)
            ))
        }
        guard !fans.isEmpty else { return .failure(Failure(reason: "key not present")) }
        return .success(FanSample(fans: fans, rejected: rejected))
    }

    static func fraction(rpm: Double, minimum: Double?, maximum: Double?) -> Double? {
        guard let minimum, let maximum, maximum > minimum else { return nil }
        return min(1, max(0, (rpm - minimum) / (maximum - minimum)))
    }
}
