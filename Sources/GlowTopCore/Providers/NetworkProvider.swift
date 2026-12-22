import Foundation

/// SPEC.md §5.4. The counters come from the kernel's interface list (`NetworkInterfaceReader`,
/// §5.4.5), and the footer's IPv4 address from `getifaddrs(3)`. Both are **public**. The
/// list's byte counters reach this process truncated to 32 bits, so `InterfaceByteTotals`
/// carries each interface's total across a wrap. If the list cannot be read, the counters
/// fall back to `getifaddrs`' 32-bit `if_data`, which is what every release before M04 read.
/// The primary-interface choice (§5.4.2, highest cumulative byte total) is a heuristic and is
/// tagged **uncertain**; it is right on any machine with one active network path.
/// Fallback if both walks fail: `.unavailable`, and §4.6.2's tile shows the unavailable mark (§5.10).
public struct NetworkProvider: MetricProvider {
    public let id = ProviderID.network
    public let nominalInterval = SampleRate.hz4
    public var samplingDivisor: Int = 1 {
        didSet {
            if samplingDivisor != oldValue {
                previous = nil
                previousAt = nil
                lastValue = nil
                lastValueAt = nil
            }
        }
    }

    /// The cumulative state one walk produces. On the interface-list path the byte sums are
    /// carried totals, which rise through a 32-bit wrap. On the `getifaddrs` fallback they
    /// are raw 32-bit counters (§5.4.3): at 1 Gb/s one wraps in about 34 seconds and at
    /// 10 Gb/s in about 3.4. Either way the delta step never trusts monotonicity.
    struct Counters: Sendable, Equatable {
        var bytesIn: UInt64 = 0
        var bytesOut: UInt64 = 0
        var packetsIn: UInt64 = 0
        var packetsOut: UInt64 = 0
        var errorsIn: UInt64 = 0
        var errorsOut: UInt64 = 0
        var primaryInterface = ""
        var primaryAddress: String?
        var primaryBytesIn: UInt64 = 0
        var primaryBytesOut: UInt64 = 0
        /// Set by the `getifaddrs` walk. Its packet counters are 32 bits wide and the
        /// interface list's are 64, so one walk's reading is no baseline for the other's.
        var isFallback = false
    }

    private var totals = InterfaceByteTotals()
    private var previous: Counters?
    private var previousAt: ContinuousClock.Instant?
    private var lastValue: NetworkSample?
    private var lastValueAt: ContinuousClock.Instant?

    public init() {}

    public mutating func sample() -> Snapshot<NetworkSample> {
        guard let counters = Self.readCounters(totals: &totals) else {
            previousAt = nil
            previous = nil
            return .unavailable(reason: "kernel call failed: getifaddrs")
        }
        let now = ContinuousClock().now
        if let previousAt, previousAt.duration(to: now) < SampleInterval.minimum {
            if let lastValue, let lastValueAt { return .value(lastValue, timestamp: lastValueAt) }
            return .warming
        }
        // The baseline advances on every path out, including the ones returning .warming,
        // or a provider that re-warms once never recovers.
        defer { previous = counters; previousAt = now }

        guard let previousAt, let previous else { return .warming }

        switch SampleInterval.classify(from: previousAt, to: now, effectiveInterval: nominalInterval * max(1, samplingDivisor)) {
        case .toosoon:
            // Below 50 ms the denominator is near zero. Hold the last value rather than
            // dividing by it (§5.0.3).
            if let lastValue, let lastValueAt { return .value(lastValue, timestamp: lastValueAt) }
            return .warming
        case .stale:
            // A delta across a sleep is not a measurement of anything (§5.0.3).
            return .warming
        case .usable(let seconds):
            // A change of walk is a change of counter width: one warming sample, not a rate.
            guard previous.isFallback == counters.isFallback,
                  let sample = Self.rates(previous: previous, current: counters, seconds: seconds)
            else { return .warming }
            lastValue = sample
            lastValueAt = now
            return .value(sample, timestamp: now)
        }
    }

    /// Pure, so the wrap and rate arithmetic is testable without a network interface.
    /// Returns `nil` when any counter went backwards — §5.0.4 says a decrease produces one
    /// `.warming` sample, never a huge or negative rate.
    static func rates(previous: Counters, current: Counters, seconds: Double) -> NetworkSample? {
        guard seconds > 0 else { return nil }
        guard current.bytesIn >= previous.bytesIn,
              current.bytesOut >= previous.bytesOut,
              current.packetsIn >= previous.packetsIn,
              current.packetsOut >= previous.packetsOut
        else { return nil }

        return NetworkSample(
            bytesInPerSecond: Double(current.bytesIn - previous.bytesIn) / seconds,
            bytesOutPerSecond: Double(current.bytesOut - previous.bytesOut) / seconds,
            packetsInPerSecond: Double(current.packetsIn - previous.packetsIn) / seconds,
            packetsOutPerSecond: Double(current.packetsOut - previous.packetsOut) / seconds,
            totalBytesIn: current.bytesIn,
            totalBytesOut: current.bytesOut,
            errorsIn: current.errorsIn,
            errorsOut: current.errorsOut,
            primaryInterface: current.primaryInterface,
            primaryAddress: current.primaryAddress,
            primaryBytesIn: current.primaryBytesIn,
            primaryBytesOut: current.primaryBytesOut
        )
    }

    /// One reading with no history: the raw counters, as a caller with nothing to carry
    /// totals across sees them.
    static func readCounters() -> Counters? {
        var fresh = InterfaceByteTotals()
        return readCounters(totals: &fresh)
    }

    /// §5.4.1: the interface list for the counters, `getifaddrs` for the address. A list
    /// that cannot be read, or that names no interface at all, falls back to the 32-bit
    /// walk rather than reporting an idle network that was never measured.
    static func readCounters(totals: inout InterfaceByteTotals) -> Counters? {
        guard let interfaces = NetworkInterfaceReader.readInterfaces(), !interfaces.isEmpty else {
            totals = InterfaceByteTotals()
            return readCounters32()
        }
        var counters = compose(interfaces: totals.extend(interfaces, at: ContinuousClock().now))
        counters.primaryAddress = readAddresses()[counters.primaryInterface]
        return counters
    }

    /// Pure: §5.4.2's sum and primary-interface choice over one interface list. Loopback is
    /// skipped, and so is any interface silent since boot. Sums wrap instead of trapping: a
    /// provider must not crash on a number it did not expect.
    static func compose(interfaces: [NetworkInterface]) -> Counters {
        var counters = Counters()
        var best: UInt64 = 0
        for interface in interfaces where !interface.isLoopback && interface.name != "lo0" {
            guard interface.bytesIn != 0 || interface.bytesOut != 0 else { continue }
            counters.bytesIn &+= interface.bytesIn
            counters.bytesOut &+= interface.bytesOut
            counters.packetsIn &+= interface.packetsIn
            counters.packetsOut &+= interface.packetsOut
            counters.errorsIn &+= interface.errorsIn
            counters.errorsOut &+= interface.errorsOut

            let total = interface.bytesIn &+ interface.bytesOut
            if total > best {
                best = total
                counters.primaryInterface = interface.name
                counters.primaryBytesIn = interface.bytesIn
                counters.primaryBytesOut = interface.bytesOut
            }
        }
        return counters
    }

    /// Each interface's IPv4 address for §4.6.2's footer. One `getifaddrs` walk;
    /// `freeifaddrs` runs on every path out. Empty when the walk fails: a missing address
    /// leaves the footer without one, it does not take the rates down with it.
    static func readAddresses() -> [String: String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, head != nil else { return [:] }
        defer { freeifaddrs(head) }

        var addresses: [String: String] = [:]
        var cursor = head
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { inet in
                var raw = inet.pointee.sin_addr
                var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &raw, &text, socklen_t(INET_ADDRSTRLEN)) != nil {
                    addresses[name] = String(cString: text)
                }
            }
        }
        return addresses
    }

    /// The pre-M04 walk, kept as the fallback: one `getifaddrs` pass over 32-bit `if_data`.
    /// `freeifaddrs` runs on every path out, including error paths (§5.4.1): that is what
    /// the `defer` immediately after the guard is for.
    static func readCounters32() -> Counters? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, head != nil else { return nil }
        defer { freeifaddrs(head) }

        var counters = Counters()
        counters.isFallback = true
        var addresses: [String: String] = [:]
        var best: UInt64 = 0

        var cursor = head
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr else { continue }
            let name = String(cString: entry.pointee.ifa_name)

            if address.pointee.sa_family == UInt8(AF_INET) {
                // The interface's IPv4 address for §4.6.2's footer, from the same walk.
                address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { inet in
                    var raw = inet.pointee.sin_addr
                    var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &raw, &text, socklen_t(INET_ADDRSTRLEN)) != nil {
                        addresses[name] = String(cString: text)
                    }
                }
                continue
            }

            guard address.pointee.sa_family == UInt8(AF_LINK), let raw = entry.pointee.ifa_data else { continue }
            // §5.4.2: skip loopback, and skip interfaces silent since boot.
            guard name != "lo0" else { continue }
            let data = raw.assumingMemoryBound(to: if_data.self).pointee
            guard data.ifi_ibytes != 0 || data.ifi_obytes != 0 else { continue }

            counters.bytesIn += UInt64(data.ifi_ibytes)
            counters.bytesOut += UInt64(data.ifi_obytes)
            counters.packetsIn += UInt64(data.ifi_ipackets)
            counters.packetsOut += UInt64(data.ifi_opackets)
            counters.errorsIn += UInt64(data.ifi_ierrors)
            counters.errorsOut += UInt64(data.ifi_oerrors)

            let total = UInt64(data.ifi_ibytes) + UInt64(data.ifi_obytes)
            if total > best {
                best = total
                counters.primaryInterface = name
                counters.primaryBytesIn = UInt64(data.ifi_ibytes)
                counters.primaryBytesOut = UInt64(data.ifi_obytes)
            }
        }

        counters.primaryAddress = addresses[counters.primaryInterface]
        return counters
    }
}
