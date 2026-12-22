import Foundation

/// SPEC.md §4.6.7 and §4.6.8: the GPU memory and Cooling tiles, and the Details text the
/// Disks and Network tiles gained with them (§4.6.1, §4.6.2). Everything here reads §5.12's
/// detail frames and nothing else, so a set of frames without them projects two waiting
/// tiles and two tiles with no device list, never a wrong number.
extension SummaryModel {
    /// One process's share of GPU time (§5.6.7), for the GPU memory tile's Details text.
    struct GPUTimeShare {
        let pid: Int32
        let name: String
        let percent: Double
    }

    // MARK: GPU memory

    static func projectGPUMemory(_ frames: SummaryFrames) -> CardModel {
        let frame = frames.detail.gpuMemory
        let state = CardState(frame.state)
        let sample = state == .live || state == .stalled ? frame.current : nil
        let history = frames.detail.gpuMemoryHistory

        // Plotted against the limit when the Mac reports one, so the space above the line
        // is the headroom. Against its own peak otherwise.
        var series: [SeriesDescriptor] = []
        var axis = ChartAxis.percent
        if state == .live, sample != nil, !history.isEmpty {
            if let limit = sample?.limitBytes, limit > 0 {
                series = [SeriesDescriptor(
                    values: history.map { $0 / Double(limit) * 100 }, axis: .percent,
                    colorToken: "accentGPU", lineWidth: 1.5, fill: .gradient(topOpacity: 0.22),
                    capacity: 60)]
            } else {
                let raw = [SeriesDescriptor(
                    values: history, axis: .percent, colorToken: "accentGPU", lineWidth: 1.5,
                    fill: .gradient(topOpacity: 0.22), capacity: 60)]
                axis = ChartSeries.autoScale(raw, floor: 1024 * 1024 * 1024)
                series = raw.map { rescaled($0, to: axis) }
            }
        }

        return CardModel(
            title: "GPU MEMORY",
            headline: sample.map { Format.bytes($0.inUseBytes) } ?? placeholder(state),
            footer: sample.map(gpuMemoryFooter) ?? "",
            colorToken: "accentGPU", state: state, series: series, axis: axis,
            details: gpuMemoryDetails(sample, state: frame.state, processes: frames.processes.current,
                                      sampledAt: frame.sampledAt, now: frames.capturedAt)
        )
    }

    /// `26% of 48 GB limit`, with ` · custom` when the limit was set by hand. The share is
    /// not capped: a GPU holding more than the limit reads `104.2% of 48 GB limit`.
    static func gpuMemoryFooter(_ sample: GPUMemorySample) -> String {
        guard let limit = sample.limitBytes, let fraction = sample.fractionOfLimit else {
            return "Limit not reported"
        }
        let base = "\(Format.percent(fraction: fraction)) of \(Format.bytes(limit)) limit"
        return sample.limitOverrideMegabytes == nil ? base : "\(base) · custom"
    }

    static func gpuMemoryDetails(_ sample: GPUMemorySample?, state: MetricState,
                                 processes: ProcessSample? = nil,
                                 sampledAt: ContinuousClock.Instant?,
                                 now: ContinuousClock.Instant) -> String {
        var lines = ["GPU memory", availabilityText(state)]
        if let sample {
            var use = "In use: \(Format.bytes(sample.inUseBytes))."
            if let allocated = sample.allocatedBytes { use += " Allocated: \(Format.bytes(allocated))." }
            lines.append(use)
            if let limit = sample.limitBytes {
                // One sentence says where the figure comes from. With the sysctl set, the
                // next line says so, and this one does not also call the figure macOS's advice.
                var text = sample.limitOverrideMegabytes == nil
                    ? "Limit: \(Format.bytes(limit)), the working set macOS advises for this GPU."
                    : "Limit: \(Format.bytes(limit)), as macOS reports it for this GPU."
                if let over = sample.overLimitBytes, over > 0 {
                    text += " In use is \(Format.bytes(over)) past it."
                } else if let headroom = sample.headroomBytes {
                    text += " Headroom: \(Format.bytes(headroom))."
                }
                lines.append(text)
            } else {
                lines.append("Limit: not reported by this Mac.")
            }
            if let megabytes = sample.limitOverrideMegabytes {
                lines.append("The limit has been set by hand: iogpu.wired_limit_mb is \(megabytes).")
            }
        }
        lines.append("The GPU shares this Mac's memory with everything else. What it holds is reported as wired: macOS does not compress it or move it to swap.")
        lines.append("The limit is advice, not a wall. A workload that needs more than the headroom can still load, and macOS then makes room by compressing and swapping other memory. Memory pressure on the Memory card says whether that is happening.")
        // §5.6.7's per-process figure is GPU time, the only per-process GPU reading there is.
        var usage: [GPUTimeShare] = []
        for row in processes?.rows ?? [] {
            if let percent = row.gpuPercent, percent >= 0.05 {
                usage.append(GPUTimeShare(pid: row.pid, name: row.name, percent: percent))
            }
        }
        usage.sort { lhs, rhs in
            if lhs.percent == rhs.percent { return lhs.pid < rhs.pid }
            return lhs.percent > rhs.percent
        }
        let busiest = Array(usage.prefix(3))
        if !busiest.isEmpty {
            var names: [String] = ["Busiest on the GPU right now, by share of GPU time:"]
            for (index, row) in busiest.enumerated() {
                let share: String = Format.percent(points: row.percent)
                names.append("\(index + 1). \(row.name) \(share)")
            }
            lines.append(names.joined(separator: "\n"))
            lines.append("That list is GPU time, not memory. GlowTop has no per-process GPU memory reading: the amount in use is for the whole Mac.")
        }
        lines.append("Source: IOAccelerator performance statistics for the amount in use (private macOS interface); Metal for the limit (public).")
        lines.append(ReadingDescription.age(sampledAt, now: now))
        return lines.joined(separator: "\n\n")
    }

    // MARK: Energy detail

    /// §4.6.3's Details text: the headline's parts, by the channel each came from. Where
    /// the processor's share is §5.6.3's estimate, it is called one in every line that
    /// gives it, and the parts that have no reading are named.
    static func energyDetails(_ sample: EnergySample?, state: MetricState,
                              sampledAt: ContinuousClock.Instant?,
                              now: ContinuousClock.Instant) -> String {
        var lines = ["Package power", availabilityText(state)]
        let estimateSource = sample?.cpuEstimateSource
        if let sample {
            lines.append(estimateSource == nil
                ? "Total: \(Format.power(watts: sample.watts))."
                : "Total: about \(Format.power(watts: sample.watts)).")
            var parts: [String] = []
            if let watts = sample.cpuWatts {
                parts.append(estimateSource == nil
                    ? "Processor \(Format.power(watts: watts))"
                    : "Processor about \(Format.power(watts: watts)), estimated")
            }
            if let watts = sample.gpuWatts { parts.append("Graphics \(Format.power(watts: watts))") }
            if let watts = sample.aneWatts { parts.append("Neural Engine \(Format.neuralPower(watts: watts))") }
            if !parts.isEmpty { lines.append(parts.joined(separator: ". ") + ".") }
            if let watts = sample.dramWatts {
                lines.append("Memory: \(Format.power(watts: watts)). Reported beside the total and not counted in it.")
            }
        }
        let scope = "It covers the chip, not the whole Mac: the display, power supply, storage, fans, ports and anything attached are not in it."
        let channels = sample?.contributingChannels ?? []
        if let estimateSource {
            lines.append("Processor power is an estimate. On this version of macOS the energy counters GlowTop reads do not advance, so it is worked out from the power manager's own samples, which sort each reading into steps of 2 W. Treat it as close to the real figure, not exact. The Neural Engine and memory have no reading here.")
            lines.append("The total is the processor estimate plus graphics. \(scope)")
            let graphics = channels.isEmpty ? "" : "; IOReport Energy Model, channel \(channels.joined(separator: ", ")), for graphics"
            lines.append("Source: IOReport power-management histograms (\(estimateSource)) for the processor\(graphics) (private macOS interface).")
        } else {
            lines.append("The total is the sum of the processor, graphics and Neural Engine channels this Mac reports. \(scope)")
            lines.append("Source: IOReport Energy Model\(channels.isEmpty ? "" : ", channels \(channels.joined(separator: ", "))") (private macOS interface).")
        }
        lines.append(ReadingDescription.age(sampledAt, now: now))
        return lines.joined(separator: "\n\n")
    }

    // MARK: Cooling

    static func projectCooling(_ frames: SummaryFrames) -> CardModel {
        let frame = frames.detail.fans
        let state = CardState(frame.state)
        let sample = state == .live || state == .stalled ? frame.current : nil
        let history = frames.detail.fanHistory

        // Against the fastest fan's own maximum when the SMC gives one, so the height of
        // the line is speed against that maximum, from zero. That is not the footer's
        // percent of range, which counts from the fan's minimum. Against its own peak otherwise.
        var series: [SeriesDescriptor] = []
        var axis = ChartAxis.percent
        if state == .live, sample != nil, !history.isEmpty {
            let raw = [SeriesDescriptor(
                values: history, axis: .percent, colorToken: "accentThermal", lineWidth: 1.5,
                fill: .gradient(topOpacity: 0.20), capacity: 60)]
            if let ceiling = sample?.fans.compactMap(\.maximumRPM).max(), ceiling > 0 {
                axis = ChartAxis(min: 0, max: ceiling)
            } else {
                axis = ChartSeries.autoScale(raw, floor: 1000)
            }
            series = raw.map { rescaled($0, to: axis) }
        }

        return CardModel(
            title: "COOLING",
            headline: sample.flatMap(\.maxRPM).map { Format.fanSpeed(rpm: $0) } ?? placeholder(state),
            footer: sample.map(coolingFooter) ?? "",
            colorToken: "accentThermal", state: state, series: series, axis: axis,
            details: coolingDetails(sample, state: frame.state, pressure: frames.thermalPressure,
                                    pressureState: frames.thermalPressureState,
                                    sampledAt: frame.sampledAt, now: frames.capturedAt)
        )
    }

    /// `2 fans · 12% of range`. The share is the busiest fan's; a Mac whose SMC gives no
    /// range gets the count alone.
    static func coolingFooter(_ sample: FanSample) -> String {
        let count = sample.fans.count == 1 ? "1 fan" : "\(sample.fans.count) fans"
        if let fastest = sample.maxRPM, fastest < 1 { return "\(count) · stopped" }
        guard let fraction = sample.maxFractionOfRange else { return count }
        return "\(count) · \(Format.percent(fraction: fraction)) of range"
    }

    static func coolingDetails(_ sample: FanSample?, state: MetricState, pressure: ThermalPressure,
                               pressureState: MetricState, sampledAt: ContinuousClock.Instant?,
                               now: ContinuousClock.Instant) -> String {
        var lines = ["Cooling", availabilityText(state)]
        if let sample {
            for fan in sample.fans {
                var text = "Fan \(fan.index + 1): \(Format.fanSpeed(rpm: fan.rpm))"
                if let minimum = fan.minimumRPM, let maximum = fan.maximumRPM {
                    text += ", range \(Format.fanSpeed(rpm: minimum)) to \(Format.fanSpeed(rpm: maximum))"
                }
                if let fraction = fan.fractionOfRange {
                    text += ", \(Format.percent(fraction: fraction)) of range"
                }
                lines.append(text + ".")
            }
            if !sample.rejected.isEmpty {
                let names = sample.rejected.map { "fan \($0 + 1)" }.joined(separator: ", ")
                let why = sample.rejected.count == 1
                    ? "Its reading was outside any plausible fan speed."
                    : "Their readings were outside any plausible fan speed."
                lines.append("Not shown: \(names). \(why)")
            }
            if sample.maxFractionOfRange != nil {
                lines.append("Percent of range is where a fan sits between its own minimum and maximum speed, so a fan idling at its minimum reads 0.0%. The chart is drawn against the maximum alone, from zero, so the same fan still shows a line.")
            }
        }
        lines.append("macOS cooling state: \(pressureState == .live ? pressure.footerText : availabilityText(pressureState)).")
        lines.append("Fan speed is how hard the Mac is working to move heat out. It is not a temperature and not a fault: a fan that is stopped or near its minimum is normal for a Mac at rest.")
        lines.append("Source: System Management Controller fan keys (private macOS interface, read-only). GlowTop never sets a fan speed.")
        lines.append(ReadingDescription.age(sampledAt, now: now))
        return lines.joined(separator: "\n\n")
    }

    // MARK: Disks and network detail

    /// One line per device, busiest first. Empty when no per-device reading exists, so the
    /// tile then offers no Details text at all.
    static func storageDetails(_ frames: SummaryFrames) -> String {
        let devices = frames.detail.storageDevices
        guard !devices.isEmpty else { return "" }
        var lines = ["Disks", "Read and write rates for each storage device, busiest first."]
        for rate in devices {
            lines.append("\(storageLabel(rate.device)): read \(Format.byteRate(rate.readBytesPerSecond)), write \(Format.byteRate(rate.writeBytesPerSecond)).")
        }
        lines.append("The tile's headline is the sum across every device. A drive that was attached or removed in the last second is left out until its next reading.")
        lines.append("Source: IOBlockStorageDriver statistics in the I/O Registry (public interface; the statistics keys are not a documented contract).")
        return lines.joined(separator: "\n\n")
    }

    /// `APPLE SSD AP1024Z (internal, Apple Fabric)`. Location and interconnect are each
    /// left out when the registry does not say.
    static func storageLabel(_ device: StorageDevice) -> String {
        var notes: [String] = []
        if device.isDiskImage {
            notes.append("disk image")
        } else if let external = device.isExternal {
            notes.append(external ? "external" : "internal")
        }
        if let interconnect = device.interconnect, !interconnect.isEmpty { notes.append(interconnect) }
        return notes.isEmpty ? device.displayName : "\(device.displayName) (\(notes.joined(separator: ", ")))"
    }

    /// One line per counted interface, busiest first. An interface macOS has no name for
    /// (a system tunnel, the AirDrop link) gets a line of its own only while it is moving
    /// bytes; the idle ones share one closing line, so a desktop with six of them does not
    /// bury the port a person is looking for (§4.6.2).
    static func networkDetails(_ frames: SummaryFrames) -> String {
        let interfaces = frames.detail.networkInterfaces
        guard !interfaces.isEmpty else { return "" }
        var lines = ["Network", "Receive and send rates for each network interface, busiest first."]
        var idleUnnamed: [String] = []
        for rate in interfaces {
            let named = !(rate.displayName ?? "").isEmpty
            guard named || rate.totalBytesPerSecond > 0 else {
                idleUnnamed.append(rate.name)
                continue
            }
            var text = rate.label
            if rate.linkBitsPerSecond > 0 {
                text += ", \(Format.linkSpeed(bitsPerSecond: rate.linkBitsPerSecond)) link"
            }
            lines.append("\(text): receiving \(Format.byteRate(rate.bytesInPerSecond)), sending \(Format.byteRate(rate.bytesOutPerSecond)).")
        }
        if !idleUnnamed.isEmpty {
            lines.append("Idle right now, with no name from macOS: \(idleUnnamed.joined(separator: ", ")).")
        }
        lines.append("The tile's headline is the sum across these interfaces. The loopback interface is not counted.")
        lines.append("Source: the kernel's interface list (public interface). GlowTop reads these counters and opens no network connection.")
        return lines.joined(separator: "\n\n")
    }

    /// §4.6.2's footer. The interface's own name from macOS and its link speed when §5.12
    /// has them, so `Ethernet (en0) · 10 Gb/s · 192.168.1.20` on a wired desktop; the bare
    /// BSD name and address, as before, when it does not.
    static func networkFooter(_ sample: NetworkSample, interfaces: [NetworkInterfaceRate]) -> String {
        let address = sample.primaryAddress ?? Format.unknown
        guard let primary = interfaces.first(where: { $0.name == sample.primaryInterface }) else {
            return "\(sample.primaryInterface) · \(address)"
        }
        var parts = [primary.label]
        if primary.linkBitsPerSecond > 0 {
            parts.append(Format.linkSpeed(bitsPerSecond: primary.linkBitsPerSecond))
        }
        parts.append(address)
        return parts.joined(separator: " · ")
    }
}
