import Foundation

/// SPEC.md §5.12. One pass of the detail readers that sit beside the headline providers:
/// fans (§5.11), GPU memory (§5.6.8), per-device storage (§5.3.5) and per-interface network
/// (§5.4.5).
///
/// These are sidecars, not providers. They never feed the status bar's provider count
/// (§4.7), so a Mac with no fans does not read as a degraded machine, and they leave the
/// flat 4 Hz disk and network samples exactly as §5.3 and §5.4 defined them.
public struct HardwareDetail: Sendable {
    public let fans: Snapshot<FanSample>
    public let gpuMemory: Snapshot<GPUMemorySample>
    /// Busiest first. `nil` when the registry could not be read or there is no baseline yet.
    public let storage: [StorageDeviceRate]?
    /// Busiest first. `nil` when the interface list could not be read or there is no
    /// baseline yet.
    public let interfaces: [NetworkInterfaceRate]?

    public init(
        fans: Snapshot<FanSample>, gpuMemory: Snapshot<GPUMemorySample>,
        storage: [StorageDeviceRate]?, interfaces: [NetworkInterfaceRate]?
    ) {
        self.fans = fans
        self.gpuMemory = gpuMemory
        self.storage = storage
        self.interfaces = interfaces
    }
}

/// The state §5.12's pass needs between calls: the SMC connection, the two counter
/// baselines, and what macOS calls each interface. A task local of `MetricStore`'s 1 Hz
/// loop, like every provider (§6.3), so pausing and resuming discards its baselines with
/// everyone else's (§6.8).
public struct HardwareDetailSampler: Sendable {
    private var fanReader = FanReader()
    private var gpuLimit = GPUMemoryLimit()
    private var previousDevices: [StorageDevice]?
    private var previousInterfaces: [NetworkInterface]?
    private var previousAt: ContinuousClock.Instant?
    private var identities: [String: NetworkInterfaceIdentity] = [:]
    /// The counted interface names the identities were last resolved for. SystemConfiguration
    /// is asked again only when this set changes: an interface was attached or removed.
    private var identityNames: Set<String>?

    /// §6.2's occlusion divisor, so a ten-second interval behind a covered window is read
    /// as one interval and not as a gap.
    public var samplingDivisor = 1

    public init() {}

    public mutating func sample() -> HardwareDetail {
        let now = ContinuousClock().now
        let devices = StorageDeviceReader.readDevices()
        let interfaces = NetworkInterfaceReader.readInterfaces()

        var seconds: Double?
        if let previousAt,
           case .usable(let elapsed) = SampleInterval.classify(
               from: previousAt, to: now,
               effectiveInterval: SampleRate.hz1 * max(1, samplingDivisor)) {
            seconds = elapsed
        }

        var storageRates: [StorageDeviceRate]?
        if let devices, let before = previousDevices, let seconds {
            storageRates = StorageDeviceReader.rates(previous: before, current: devices, seconds: seconds)
        }

        var interfaceRates: [NetworkInterfaceRate]?
        if let interfaces {
            let names = Set(interfaces.filter(\.isCounted).map(\.name))
            if names != identityNames {
                identities = NetworkInterfaceReader.readIdentities()
                identityNames = names
            }
            if let before = previousInterfaces, let seconds {
                interfaceRates = NetworkInterfaceReader.rates(
                    previous: before, current: interfaces, seconds: seconds, identities: identities)
            }
        }

        previousDevices = devices
        previousInterfaces = interfaces
        previousAt = now

        let fans = fanReader.sample()
        let gpuMemory = GPUMemoryReader.sample(limit: &gpuLimit)
        return HardwareDetail(
            fans: fans, gpuMemory: gpuMemory,
            storage: storageRates, interfaces: interfaceRates
        )
    }
}

/// §5.12's readings as a view sees them: the two frames with their liveness, a minute of
/// history for each, and the latest per-device and per-interface rates.
public struct HardwareDetailFrames: Sendable {
    public let fans: MetricStore.Frame<FanSample>
    public let gpuMemory: MetricStore.Frame<GPUMemorySample>
    /// The fastest fan's speed in rpm, oldest first, 60 s at 1 s. Non-finite entries are
    /// gaps, never a stopped fan.
    public let fanHistory: [Double]
    /// Bytes the GPU holds, oldest first, 60 s at 1 s. Non-finite entries are gaps.
    public let gpuMemoryHistory: [Double]
    public let storageDevices: [StorageDeviceRate]
    public let networkInterfaces: [NetworkInterfaceRate]

    public init(
        fans: MetricStore.Frame<FanSample>, gpuMemory: MetricStore.Frame<GPUMemorySample>,
        fanHistory: [Double] = [], gpuMemoryHistory: [Double] = [],
        storageDevices: [StorageDeviceRate] = [], networkInterfaces: [NetworkInterfaceRate] = []
    ) {
        self.fans = fans
        self.gpuMemory = gpuMemory
        self.fanHistory = fanHistory
        self.gpuMemoryHistory = gpuMemoryHistory
        self.storageDevices = storageDevices
        self.networkInterfaces = networkInterfaces
    }

    /// Frames built by hand (fixtures, recordings) took no detail reading. Both tiles then
    /// read as waiting, which is what they are, and never as a fault.
    public static let none = HardwareDetailFrames(
        fans: MetricStore.Frame<FanSample>(
            previous: nil, current: nil, sampledAt: nil, interval: SampleRate.hz1, state: .warming),
        gpuMemory: MetricStore.Frame<GPUMemorySample>(
            previous: nil, current: nil, sampledAt: nil, interval: SampleRate.hz1, state: .warming)
    )
}
