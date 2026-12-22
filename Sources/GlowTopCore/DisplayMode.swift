import Foundation

/// SPEC.md §4.10 and §4.11. Plain labels share the same trustworthy interpretation,
/// measurements, availability, and technical details in both display modes.
public enum DisplayMode: String, Sendable, Equatable, CaseIterable {
    case simple
    case technical

    /// `UserDefaults` key, in the app's own domain beside §7.4's theme keys.
    public static let storageKey = "display.mode"

    /// A missing or unrecognised stored value is Simple: the default a new user should meet.
    public static func parse(_ stored: String?) -> DisplayMode {
        stored.flatMap(DisplayMode.init(rawValue:)) ?? .simple
    }
}

/// One card's plain-language verdict.
public struct Verdict: Sendable, Equatable {
    public enum Level: Int, Sendable, Comparable {
        case normal = 0, elevated, high, critical
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public let text: String
    public let level: Level
    private let explicitColorToken: String?

    public init(_ text: String, _ level: Level, colorToken: String? = nil) {
        self.text = text
        self.level = level
        self.explicitColorToken = colorToken
    }

    /// Never the card's accent: §4.8's unavailable tiles must stay free of accent pixels, and a
    /// verdict is commentary on the reading, not part of it.
    public var colorToken: String {
        if let explicitColorToken { return explicitColorToken }
        return switch level {
        case .normal: "textSecondary"
        case .elevated: "warning"
        case .high: "statusDegraded"
        case .critical: "critical"
        }
    }
}

/// The verdict rules. Pure functions of values the Summary projection already holds; where
/// macOS publishes its own judgement (thermal pressure, the kernel's memory-pressure level) that
/// judgement is used as-is, and a raw percentage is only thresholded where no such signal exists.
public enum VerdictRules {
    /// The window a utilization is averaged over before it is judged, so a one-second spike
    /// does not flip a word.
    public static let smoothingSeconds = 10.0

    /// A level is entered at `enter` and only left again below `enter − deadband`. Without the
    /// band a load hovering at a threshold would flip the word every second.
    public static let deadband = 0.05

    public static func mean(_ values: [Double], last count: Int) -> Double? {
        let tail = values.suffix(max(count, 1))
        guard !tail.isEmpty else { return nil }
        return tail.reduce(0, +) / Double(tail.count)
    }

    /// `thresholds` ascending, as fractions 0–1; the result is the number of thresholds cleared.
    static func steps(_ value: Double, thresholds: [Double], previous: Int?) -> Int {
        var level = 0
        for (index, threshold) in thresholds.enumerated() {
            let held = (previous ?? 0) > index
            if value >= (held ? threshold - deadband : threshold) { level = index + 1 }
        }
        return level
    }

    public static func processor(average: Double, previous: Verdict.Level?) -> Verdict {
        switch steps(average, thresholds: [0.60, 0.85], previous: previous?.rawValue) {
        case 0: Verdict("Normal", .normal)
        case 1: Verdict("Busy", .elevated, colorToken: "textSecondary")
        default: Verdict("Very busy", .high, colorToken: "textSecondary")
        }
    }

    /// For Disks and Graphics: one threshold, because "busy" is the only thing a
    /// reader needs to know and none of them has an unhealthy state of its own.
    public static func utilization(average: Double, previous: Verdict.Level?) -> Verdict {
        steps(average, thresholds: [0.70], previous: previous?.rawValue) == 0
            ? Verdict("Normal", .normal) : Verdict("Busy", .elevated, colorToken: "textSecondary")
    }

    public static func thermal(_ pressure: ThermalPressure) -> Verdict {
        switch pressure {
        case .nominal: Verdict("Normal", .normal)
        case .fair: Verdict("Warm", .elevated, colorToken: "textSecondary")
        case .serious: Verdict("Hot", .high, colorToken: "warning")
        case .critical: Verdict("Critical", .critical)
        case .unknown: Verdict("Unknown", .normal, colorToken: "textDisabled")
        }
    }

    /// The network has no unhealthy state a byte rate can reveal, so this is a description,
    /// never a warning.
    public static func network(bytesPerSecond: Double) -> Verdict {
        Verdict(bytesPerSecond >= 10 * 1024 ? "Active" : "Idle", .normal)
    }
}

/// The verdicts of one projection, kept by the caller and handed back as `previous` so the
/// deadband in `VerdictRules` has something to hold on to. Projection itself stays pure.
public struct SummaryVerdicts: Sendable, Equatable {
    public var processor: Verdict?
    public var memory: Verdict?
    public var disks: Verdict?
    public var network: Verdict?
    public var power: Verdict?
    public var graphics: Verdict?
    public var aiChip: Verdict?
    public var temperature: Verdict?

    public init() {}

    var all: [Verdict] {
        [processor, memory, disks, network, power, graphics, aiChip, temperature].compactMap { $0 }
    }
}

/// Simple mode's fixed wording, in one place.
public enum SimpleLabels {
    public static let meterCaptions = ["CPU", "SPEED", "TEMP", "GRAPHICS"]
    public static let processor = "PROCESSOR"
    public static let busiestApps = "BUSIEST APPS"
    public static let memory = "MEMORY"
    /// §4.6's order: Disks, Network, Energy, GPU, NPU, Thermals, GPU memory, Cooling.
    public static let tiles = ["DISKS", "NETWORK", "POWER DRAW", "GRAPHICS", "NEURAL ENGINE", "TEMPERATURE",
                               "GRAPHICS MEMORY", "FANS"]

    /// One sentence per Summary card, in `SummaryPaneView.cardFrames()`' order: meters,
    /// processor, busiest apps, memory, then the six tiles.
    /// The power tile's hover sentence. Battery life is mentioned only on a Mac that has a
    /// battery: on a desktop the clause describes nothing the reader owns.
    public static func powerExplanation(hasBattery: Bool) -> String {
        hasBattery ? explanations[6] : "How much electrical power the chip is drawing. More power means more heat."
    }

    /// §4.6.7's hover. The sentence about the limit is said only when the Mac reports one.
    public static func graphicsMemoryExplanation(hasLimit: Bool) -> String {
        hasLimit ? explanations[10]
            : "Memory the graphics processor is holding. Large AI models and games need room here."
    }

    public static let explanations: [String] = [
        "Four quick gauges: how busy the processor is, how fast it is running, how warm the chip is, and how busy the graphics are.",
        "How hard the processor is working. The small bars are its individual cores; the green line shows recent processor samples, orange is temperature, red is work done by macOS itself.",
        "The apps and background programs using the most processor right now.",
        "Memory health follows macOS memory pressure. Allocation, compression and swap are supporting quantities; the process list shows resident memory for readable processes only.",
        "How fast your drives are reading and writing right now.",
        "How much data is coming in from and going out to the network.",
        "How much electrical power the chip is drawing. More power means more heat and, on battery, less time.",
        "How busy the graphics processor is. It rises with games, video and visual effects.",
        "Power used by the Neural Engine. AI can also run on the processor or graphics. Low power alone is not a problem.",
        "The hottest readable chip sensor. The cooling assessment uses macOS thermal pressure, not a temperature threshold.",
        "Memory the graphics processor is holding. Large AI models and games need room here. The line shows how close it is to the limit macOS advises.",
        "How fast the fans are spinning. They speed up to carry heat away when the Mac works hard, and slow down again afterwards.",
    ]
}

extension CardModel {
    func relabelled(title: String, headline: String? = nil, footer: String? = nil,
                    verdict: Verdict?, explanation: String) -> CardModel {
        CardModel(
            title: title, headline: headline ?? self.headline, footer: footer ?? self.footer,
            colorToken: colorToken, state: state, series: series, axis: axis, rightAxis: rightAxis,
            verdict: verdict, explanation: explanation, details: details,
            pressureHistory: pressureHistory, pressureHistoryEndAt: pressureHistoryEndAt
        )
    }
}

extension SummaryModel {
    /// The Simple-mode copy of a Technical projection. Returns the model and the verdicts it
    /// reached, which the caller hands back next time as `previous`.
    public func simplified(frames: SummaryFrames, previous: SummaryVerdicts?) -> (SummaryModel, SummaryVerdicts) {
        var verdicts = SummaryVerdicts()
        // Processor
        var cpuAverage: Double?
        if cpuOverview.state == .live {
            cpuAverage = ActivityWindow.mean(frames.cpuObservations, endingAt: frames.capturedAt,
                                             interval: frames.cpu.interval)
            if let cpuAverage {
                verdicts.processor = VerdictRules.processor(average: cpuAverage, previous: previous?.processor?.level)
            }
        }
        // §5.1.4 and §4.10: the tier words come from the machine, never from two counts.
        let simpleTopology = SummaryModel.topology(for: frames)
        let simpleLayout = CoreLayout(topology: simpleTopology, coreCount: perCore.count, mode: .simple)
        // The counts are `sysctl`'s and are said even where the index map cannot be shown.
        let coreWords = simpleTopology.indexMapIsKnown ? simpleLayout.summaryText : simpleTopology.plainSummaryText
        let coreFooter = frames.cpu.current.map { _ in coreWords }
        let simpleCPU = cpuOverview.relabelled(title: SimpleLabels.processor, footer: coreFooter, verdict: verdicts.processor, explanation: SimpleLabels.explanations[1])

        // §4.11: Simple, Technical and Performance share the exact same memory assessment.
        let memoryReading = MemoryInterpretation(sample: frames.memory.current, frameState: frames.memory.state)
        verdicts.memory = memoryReading.verdict
        let simpleMemory = memory.relabelled(title: SimpleLabels.memory, verdict: memoryReading.verdict,
                                             explanation: memoryReading.explanation)

        // Tiles, §4.6's order
        var simpleTiles = tiles
        if tiles.count >= 8 {
            // §4.6.7 and §4.6.8 carry no verdict. How much graphics memory is a lot depends
            // on what the reader is running, and a fast fan is the Mac doing its job; the
            // health signals stay memory pressure and macOS's own cooling state (§4.11).
            let hasGraphicsLimit = frames.detail.gpuMemory.current?.limitBytes != nil
            simpleTiles[6] = tiles[6].relabelled(
                title: SimpleLabels.tiles[6], verdict: nil,
                explanation: SimpleLabels.graphicsMemoryExplanation(hasLimit: hasGraphicsLimit))
            simpleTiles[7] = tiles[7].relabelled(title: SimpleLabels.tiles[7], verdict: nil,
                                                 explanation: SimpleLabels.explanations[11])
        }
        if tiles.count >= 6 {
            let disk = frames.disk.current
            if tiles[0].state == .live, disk != nil {
                if let busy = ActivityWindow.mean(frames.diskObservations, endingAt: frames.capturedAt,
                                                  interval: frames.disk.interval) {
                    verdicts.disks = VerdictRules.utilization(average: busy, previous: previous?.disks?.level)
                }
            }
            simpleTiles[0] = tiles[0].relabelled(
                title: SimpleLabels.tiles[0],
                headline: tiles[0].state == .live && disk != nil
                    ? SummaryModel.pairedRate("R", disk!.readBytesPerSecond, "W", disk!.writeBytesPerSecond) : nil,
                footer: tiles[0].state == .live && disk != nil
                    ? "R reading · W writing · \(disk!.deviceCount) \(disk!.deviceCount == 1 ? "drive" : "drives")" : nil,
                verdict: verdicts.disks, explanation: SimpleLabels.explanations[4]
            )

            let network = frames.network.current
            if tiles[1].state == .live, let network {
                verdicts.network = VerdictRules.network(bytesPerSecond: network.bytesInPerSecond + network.bytesOutPerSecond)
            }
            simpleTiles[1] = tiles[1].relabelled(
                title: SimpleLabels.tiles[1],
                headline: tiles[1].state == .live && network != nil
                    ? SummaryModel.pairedRate("↓", network!.bytesInPerSecond, "↑", network!.bytesOutPerSecond) : nil,
                // The footer keeps the interface and address: ↓ and ↑ are their own legend, and
                // dropping the address would be Simple mode losing information, not jargon.
                verdict: verdicts.network, explanation: SimpleLabels.explanations[5]
            )

            let thermalVerdict = VerdictRules.thermal(frames.thermalPressure)
            let onBattery = frames.powerSource.map { !$0.type.localizedCaseInsensitiveContains("AC") }
            // §4.6.3's and §4.6.6's footers are unconditional in Technical, precisely so a real
            // thermal state survives a private-API blackout; Simple keeps that property.
            simpleTiles[2] = tiles[2].relabelled(
                title: SimpleLabels.tiles[2],
                footer: onBattery.map { $0 ? "Running on battery" : "Plugged in" } ?? "Power source unknown",
                verdict: verdicts.power,
                // An unknown power source gets the sentence that is true on every Mac.
                explanation: SimpleLabels.powerExplanation(hasBattery: frames.powerSource?.hasBattery ?? false)
            )

            if tiles[3].state == .live {
                if let average = ActivityWindow.mean(frames.gpuObservations, endingAt: frames.capturedAt,
                                                     interval: frames.gpu.interval) {
                    verdicts.graphics = VerdictRules.utilization(average: average, previous: previous?.graphics?.level)
                }
            }
            simpleTiles[3] = tiles[3].relabelled(title: SimpleLabels.tiles[3], verdict: verdicts.graphics, explanation: SimpleLabels.explanations[7])

            // Watts do not establish capacity, activity bands, workload, or health.
            simpleTiles[4] = tiles[4].relabelled(title: SimpleLabels.tiles[4], verdict: nil, explanation: SimpleLabels.explanations[8])

            if frames.thermalPressureState == .live { verdicts.temperature = thermalVerdict }
            simpleTiles[5] = tiles[5].relabelled(
                title: SimpleLabels.tiles[5],
                footer: frames.thermalPressureState == .live ? SimpleLabels.thermalFooter(frames.thermalPressure)
                    : "Cooling status: \(SummaryModel.availabilityText(frames.thermalPressureState))",
                verdict: verdicts.temperature, explanation: SimpleLabels.explanations[9]
            )
        }

        let simpleMeters = meters.enumerated().map { index, meter in
            MeterModel(
                fraction: meter.fraction, label: meter.label,
                caption: index < SimpleLabels.meterCaptions.count ? SimpleLabels.meterCaptions[index] : meter.caption,
                colorToken: meter.colorToken, state: meter.state
            )
        }
        let simpleCores = perCore.enumerated().map { index, core in
            MeterModel(fraction: core.fraction, label: core.label, caption: simpleLayout.captions[index],
                       colorToken: core.colorToken, state: core.state)
        }

        let simpleStatus = SummaryModel.simpleStatus(status, frames: frames, verdicts: verdicts,
                                                      cpuAverage: cpuAverage)

        return (
            SummaryModel(
                meters: simpleMeters, cpuOverview: simpleCPU, perCore: simpleCores,
                processes: processes.relabelled(title: SimpleLabels.busiestApps, verdict: nil, explanation: SimpleLabels.explanations[2]),
                processRows: processRows, memory: simpleMemory, memoryMeter: memoryMeter,
                tiles: simpleTiles, status: simpleStatus, memoryInsights: memoryInsights,
                coreLayout: simpleLayout
            ),
            verdicts
        )
    }

    /// §4.11. A known pressure problem remains visible even when another source is missing.
    /// Hardware activity is descriptive; it cannot make the health severity alarming.
    static func simpleStatus(_ technical: StatusModel, frames: SummaryFrames, verdicts: SummaryVerdicts,
                             cpuAverage: Double?) -> StatusModel {
        if technical.phrase == "Paused" {
            return StatusModel(leading: "Readings are paused.", phrase: "Readings are paused.",
                               phraseToken: "textSecondary", tooltip: "", nextStep: "Press Space to resume.")
        }
        let memory = MemoryInterpretation(sample: frames.memory.current, frameState: frames.memory.state)
        let coolingKnown = frames.thermalPressureState == .live
        // A reading this Mac's macOS does not supply is not "missing": counted, it would hold
        // the status at "Some readings are unavailable" for good. It is named in the details.
        let notSupplied = frames.health.filter { $0.state.isNotSuppliedHere }
        var unavailable = frames.health.filter { $0.state != .live && !$0.state.isNotSuppliedHere }
            .map { $0.id.rawValue }
        if !memory.state.isKnown, !unavailable.contains("memory") { unavailable.append("memory pressure") }
        if !coolingKnown { unavailable.append("cooling status") }
        let coverage = unavailable.isEmpty ? "" : "Some readings are unavailable or not current."
        let notSuppliedNote = notSupplied.isEmpty ? ""
            : "Not supplied by this version of macOS: \(notSupplied.map(\.plainName).joined(separator: ", ")). This is a limit of macOS, not a fault."
        let details = [technical.tooltip, unavailable.isEmpty ? "" : "Limited readings: \(unavailable.joined(separator: ", ")).",
                       notSuppliedNote]
            .filter { !$0.isEmpty }.joined(separator: "\n")
        let phrase: String
        let token: String
        let action: String
        if coolingKnown && frames.thermalPressure == .critical {
            phrase = "Your Mac needs to cool down."
            token = "critical"
            action = "Pause demanding work and keep air vents clear."
        } else if memory.state == .critical {
            phrase = memory.headline + "."
            token = memory.colorToken
            action = memory.suggestion
        } else if coolingKnown && frames.thermalPressure == .serious {
            phrase = "Your Mac is running hot."
            token = "warning"
            action = "Pause demanding work and keep air vents clear."
        } else if memory.state == .warning {
            phrase = memory.headline + "."
            token = memory.colorToken
            action = memory.suggestion
        } else if !unavailable.isEmpty {
            phrase = "Some readings are unavailable or not current."
            token = "textSecondary"
            action = frames.health.contains { $0.state == .stalled } || frames.thermalPressureState == .stalled
                ? "Refresh readings with ⌘R. Details show which readings are missing." : "Details show which readings are missing."
        } else if frames.thermalPressure == .fair {
            phrase = "Your Mac is warm; macOS reports slightly elevated heat."
            token = "textSecondary"
            action = ""
        } else if (verdicts.processor?.level ?? .normal) > .normal || (verdicts.graphics?.level ?? .normal) > .normal {
            phrase = "Your Mac is busy, with no reported memory or cooling pressure."
            token = "textSecondary"
            action = ""
        } else {
            phrase = "No signs of memory or cooling pressure in current readings."
            token = "textSecondary"
            action = ""
        }
        let nextStep = [action, phrase == coverage ? "" : coverage].filter { !$0.isEmpty }.joined(separator: " ")
        return StatusModel(leading: phrase, phrase: phrase, phraseToken: token,
                           tooltip: details, nextStep: nextStep)
    }
}

extension SimpleLabels {
    static func thermalFooter(_ pressure: ThermalPressure) -> String {
        switch pressure {
        case .nominal: "macOS reports normal cooling pressure"
        case .fair: "macOS reports slightly elevated heat"
        case .serious: "macOS reports high heat"
        case .critical: "macOS reports heat affecting performance"
        case .unknown: "Cooling status is unknown"
        }
    }
}
