import AppKit
import GlowTopCore
import QuartzCore

/// SPEC.md §4.5: memory's first-screen explanation, quantities and process context.
/// All rectangles are reserved bands; the pressure strip never shares a text row.
@MainActor
final class MemorySummaryCard: NSObject {
    private weak var host: NSView?
    private var theme: Theme
    private let root = CALayer()
    private var labels: [String: CATextLayer] = [:]
    private let pressure = MemoryPressureStrip()
    private let allocation = ChartLayer(capacity: 600)
    private let capacityTrack = CALayer()
    private let capacityAllocated = CALayer()
    private let capacityCompressed = CALayer()
    private var processTracks: [CALayer] = []
    private var processBars: [CALayer] = []
    private struct AllocationKey: Equatable {
        let history: [MemoryAllocationPoint]
        let capacity: UInt64?
        let end: ContinuousClock.Instant?
        let state: CardState
        let size: CGSize
        let scale: CGFloat
    }
    private var allocationKey: AllocationKey?
    private(set) var allocationDrawCount = 0
    private struct CapacityKey: Equatable {
        let allocated: UInt64?
        let compressed: UInt64?
        let total: UInt64?
        let state: CardState?
        let rect: CGRect
        let scale: CGFloat
    }
    private var capacityKey: CapacityKey?
    private(set) var capacityDrawCount = 0
    private var hasAllocationReadings = false
    let details: MetricDetailsControl
    let processesButton = MetricDetailsButton(title: "View processes", target: nil, action: nil)
    var onShowProcesses: (() -> Void)?
    private var card: CardModel?
    private var insights: MemoryInsightsModel?
    private(set) var regions: [String: CGRect] = [:]
    private var frame: CGRect = .zero
    private struct LayoutKey: Equatable {
        let frame: CGRect
        let scale: CGFloat
        let allocated: String
        let physical: String
    }
    private var layoutKey: LayoutKey?
    private var tooltipOwners: [NSString] = []
    private var tooltipTags: [NSView.ToolTipTag] = []
    private struct Tooltip: Equatable {
        let text: String
        let rect: CGRect
    }
    private var registeredTooltips: [Tooltip] = []

    init(host: NSView, theme: Theme) {
        self.host = host
        self.theme = theme
        details = MetricDetailsControl(host: host, label: "Memory")
        super.init()
        host.layer?.addSublayer(root)
        root.addSublayer(pressure)
        root.addSublayer(allocation)
        allocation.applyTheme(theme, colors: ThemeColors(theme: theme))
        processesButton.target = self
        processesButton.action = #selector(showProcesses)
        processesButton.bezelStyle = .roundRect
        processesButton.controlSize = .small
        processesButton.font = .systemFont(ofSize: 12)
        details.button.font = .systemFont(ofSize: 12)
        processesButton.setAccessibilityLabel("View processes sorted by memory")
        processesButton.setAccessibilityIdentifier("memory.viewProcesses")
        host.addSubview(processesButton)
        for segment in [capacityTrack, capacityAllocated, capacityCompressed] {
            segment.cornerRadius = 3
            segment.actions = ["bounds": NSNull(), "position": NSNull(), "opacity": NSNull(),
                               "backgroundColor": NSNull(), "hidden": NSNull()]
            root.addSublayer(segment)
        }
        add("title", "MEMORY", size: 13, weight: .semibold)
        add("headline", "Waiting for memory reading", size: 24, weight: .medium)
        add("explanation", "", size: 13)
        add("allocationTitle", "Allocation · last 60 seconds", size: 13, weight: .medium)
        add("allocationState", "Waiting for allocation history", size: 13)
        for tick in 0..<3 { add("axis.\(tick)", "", size: 11, align: .right, mono: true) }
        add("allocationStart", "−60 s", size: 11)
        add("allocationEnd", "Now", size: 11, align: .right)
        add("processTitle", "LARGEST PROCESSES", size: 13, weight: .semibold)
        add("processNote", "Relative resident memory · not additive", size: 12)
        add("processState", "Waiting for process readings", size: 13)
        for index in 0..<3 {
            add("process.\(index).name", "", size: 13)
            add("process.\(index).value", "", size: 14, align: .right, mono: true)
            let track = CALayer(), bar = CALayer()
            for layer in [track, bar] {
                layer.cornerRadius = 2
                layer.actions = ["bounds": NSNull(), "position": NSNull(), "opacity": NSNull(),
                                 "backgroundColor": NSNull(), "hidden": NSNull()]
                root.addSublayer(layer)
            }
            processTracks.append(track)
            processBars.append(bar)
        }
        for (index, name) in ["Allocated", "Compressed", "Reclaimable", "Swap"].enumerated() {
            add("metric.\(index).label", name, size: 13)
            add("metric.\(index).value", "—", size: index == 0 ? 32 : 26, weight: .medium, mono: true)
        }
        add("physical", "", size: 13)
        add("pressureTitle", "Pressure · last 60 s", size: 13, weight: .medium)
        add("pressureState", "", size: 12, align: .center)
        add("start", "−60 s", size: 11)
        add("end", "Now", size: 11, align: .right)
    }

    private func add(_ key: String, _ value: String, size: CGFloat,
                     weight: NSFont.Weight = .regular,
                     align: CATextLayerAlignmentMode = .left, mono: Bool = false) {
        let label = CardChrome.makeTextLayer(value, size: size, weight: weight,
                                            token: "textSecondary", alignment: align,
                                            monospacedDigits: mono, theme: theme)
        // Only process names may be shortened; important status and quantity labels must fit.
        label.truncationMode = key.hasPrefix("process.") && key.hasSuffix(".name") ? .middle : .none
        labels[key] = label
        root.addSublayer(label)
    }

    @objc private func showProcesses() { onShowProcesses?() }

    func apply(card: CardModel, insights: MemoryInsightsModel?) {
        self.card = card
        self.insights = insights
        details.update(card.details)
        let healthToken = card.verdict?.colorToken ?? "textSecondary"
        set("headline", card.headline, token: healthToken == "textSecondary" ? "textPrimary" : healthToken)
        let guidance: String
        switch card.state {
        case .warming: guidance = "Waiting for the first memory reading."
        case .stalled: guidance = "Last reading · refresh with ⌘R."
        case .unavailable: guidance = "Open Details for the source status."
        case .live:
            switch healthToken {
            case "warning": guidance = "Close an unused app if your Mac feels slow."
            case "critical": guidance = "Closing an unused app or tab may help."
            case "textDisabled": guidance = "Pressure is unknown. Open Details for the source status."
            default: guidance = ""
            }
        }
        set("explanation", guidance)
        let values = insights.map { [$0.allocatedAmountText, $0.compressedText, $0.reclaimableText, $0.swapText] }
            ?? Array(repeating: "Unavailable", count: 4)
        let hasQuantity = card.state == .live || card.state == .stalled
        set("physical", hasQuantity ? insights?.physicalCapacity.map { "of \(Format.bytes($0)) physical" } ?? "" : "",
            opacity: card.state == .stalled ? 0.35 : 1)
        for (index, value) in values.enumerated() {
            let hasReading = (card.state == .live || card.state == .stalled)
                && value != "Unavailable" && value != "—"
            set("metric.\(index).value", value, token: hasReading ? "accentMemory" : "textDisabled",
                opacity: card.state == .stalled ? 0.35 : 1)
        }
        let state = insights?.processState ?? .warming
        let rows = insights?.largestProcesses ?? []
        let stateText: String
        switch state {
        case .live: stateText = rows.isEmpty ? "No readable processes" : ""
        case .warming: stateText = "Waiting for process readings"
        case .stalled: stateText = rows.isEmpty ? "Process reading is stale" : ""
        case .unavailable: stateText = "Process readings unavailable"
        }
        set("processState", stateText)
        // §5.5.6: the caption names the figure the rows are ranked by, and the model
        // decides which that is.
        set("processNote", (insights?.processMeasure ?? .resident).note(stale: state == .stalled))
        // §5.2.5: the swap caption carries the rate while the swap file is busy.
        set("metric.3.label", insights?.swapLabel ?? "Swap")
        for index in 0..<3 {
            let row = index < rows.count ? rows[index] : nil
            set("process.\(index).name", row?.name ?? "", token: "textPrimary", opacity: state == .stalled ? 0.35 : 1)
            set("process.\(index).value", row?.residentText ?? "", token: "accentMemory", opacity: state == .stalled ? 0.35 : 1)
        }
        let end = card.pressureHistoryEndAt ?? card.pressureHistory.last?.observedAt
        let hasKnownRecentPoint = card.pressureHistory.contains { point in
            guard let end else { return false }
            return point.state.isKnown && point.observedAt <= end
                && point.observedAt.duration(to: end) <= .seconds(60)
        }
        set("pressureState", hasKnownRecentPoint ? ""
            : (card.pressureHistory.isEmpty ? "Waiting for pressure history"
               : "No valid pressure readings in this window"))
        pressure.isHidden = !hasKnownRecentPoint
        pressure.apply(card.pressureHistory, endingAt: card.pressureHistoryEndAt, theme: theme, style: .memoryAccent)
        applyAllocation()
        applyProcessBars()
        applyCapacity()
    }

    private func set(_ key: String, _ value: String, token: String = "textSecondary", opacity: Float = 1) {
        CardChrome.setText(labels[key], value, token: token, opacity: opacity, theme: theme)
    }

    func updateTheme(_ theme: Theme) {
        self.theme = theme
        for label in labels.values { label.foregroundColor = theme.cgColor("textSecondary") }
        allocation.applyTheme(theme, colors: ThemeColors(theme: theme))
        allocationKey = nil
        capacityKey = nil
        if let card { apply(card: card, insights: insights) }
    }

    func layout(in frame: CGRect, scale: CGFloat) {
        let key = LayoutKey(frame: frame, scale: scale,
            allocated: labels["metric.0.value"]?.string as? String ?? "",
            physical: labels["physical"]?.string as? String ?? "")
        guard key != layoutKey else { return }
        layoutKey = key
        self.frame = frame
        root.frame = frame
        let inner = root.bounds.insetBy(dx: 16, dy: 0)
        let processWidth = min(340, max(300, inner.width * 0.30))
        let right = CGRect(x: inner.maxX - processWidth, y: 0, width: processWidth, height: frame.height)
        let left = CGRect(x: inner.minX, y: 0, width: inner.width - processWidth - 24, height: frame.height)
        regions = [:]
        func place(_ key: String, in rect: CGRect, top: CGFloat, height: CGFloat) {
            let region = MemoryCardLayout.band(in: rect, top: top, height: height)
            labels[key]?.frame = region
            labels[key]?.contentsScale = scale
            regions[key] = region
        }
        place("title", in: CGRect(x: inner.minX, y: 0, width: 78, height: frame.height), top: 18, height: 20)
        place("headline", in: CGRect(x: inner.minX + 96, y: 0, width: inner.width - 184, height: frame.height), top: 12, height: 32)
        place("explanation", in: inner, top: 48, height: 18)
        place("allocationTitle", in: left, top: 70, height: 18)
        let plot = MemoryCardLayout.band(in: CGRect(x: left.minX + 52, y: 0, width: left.width - 52,
                                                   height: frame.height), top: 90, height: 124)
        allocation.frame = plot
        allocation.contentsScale = scale
        regions["allocation"] = plot
        place("allocationState", in: CGRect(x: plot.minX + 8, y: 0, width: plot.width - 16, height: frame.height),
              top: 142, height: 20)
        for tick in 0..<3 {
            place("axis.\(tick)", in: CGRect(x: left.minX, y: 0, width: 44, height: frame.height),
                  top: 90 + CGFloat(tick) * 54, height: 16)
        }
        place("allocationStart", in: CGRect(x: plot.minX + 8, y: 0, width: 70, height: frame.height), top: 218, height: 16)
        place("allocationEnd", in: CGRect(x: plot.maxX - 78, y: 0, width: 70, height: frame.height), top: 218, height: 16)
        place("processTitle", in: right, top: 70, height: 20)
        regions["processTitle"]?.size.width -= 116
        labels["processTitle"]?.frame = regions["processTitle"] ?? .zero
        place("processNote", in: right, top: 218, height: 16)
        place("processState", in: right, top: 100, height: 20)
        for index in 0..<3 {
            let top = CGFloat(100 + index * 40)
            let nameRect = CGRect(x: right.minX, y: 0, width: right.width - 96, height: frame.height)
            let valueRect = CGRect(x: right.maxX - 84, y: 0, width: 84, height: frame.height)
            place("process.\(index).name", in: nameRect, top: top, height: 18)
            place("process.\(index).value", in: valueRect, top: top, height: 18)
            let bar = MemoryCardLayout.band(in: right.insetBy(dx: 4, dy: 0), top: top + 24, height: 5)
            processTracks[index].frame = bar
            processTracks[index].contentsScale = scale
            regions["process.\(index).bar"] = bar.insetBy(dx: -4, dy: -4)
        }
        let usable = inner.width - 48
        let allocationWidth = usable * 0.35
        let otherWidth = usable * 0.65 / 3
        for index in 0..<4 {
            let x = index == 0 ? inner.minX : inner.minX + allocationWidth + 16 + CGFloat(index - 1) * (otherWidth + 16)
            let cell = CGRect(x: x, y: 0, width: index == 0 ? allocationWidth : otherWidth, height: frame.height)
            place("metric.\(index).label", in: cell, top: 246, height: 18)
            place("metric.\(index).value", in: cell, top: 270, height: 40)
        }
        let value = labels["metric.0.value"]
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 32, weight: .medium)
        let valueWidth = ceil(((value?.string as? String ?? "") as NSString).size(withAttributes: [.font: valueFont]).width)
        let physicalText = labels["physical"]?.string as? String ?? ""
        let physicalWidth = ceil((physicalText as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width)
        let inline = valueWidth + physicalWidth + 12 <= allocationWidth
        regions["metric.0.value"]?.size.width = min(allocationWidth, valueWidth + 2)
        value?.frame = regions["metric.0.value"] ?? .zero
        if inline {
            place("physical", in: CGRect(x: inner.minX + valueWidth + 12, y: 0, width: physicalWidth + 1, height: frame.height),
                  top: 285, height: 18)
        } else {
            regions["metric.0.label"]?.size.width = 72
            labels["metric.0.label"]?.frame = regions["metric.0.label"] ?? .zero
            place("physical", in: CGRect(x: inner.minX + 80, y: 0, width: allocationWidth - 80, height: frame.height),
                  top: 246, height: 18)
        }
        capacityTrack.frame = MemoryCardLayout.band(in: CGRect(x: inner.minX, y: 0, width: allocationWidth, height: frame.height),
                                                    top: 314, height: 8)
        regions["capacity"] = capacityTrack.frame
        place("pressureTitle", in: CGRect(x: inner.minX, y: 0, width: 148, height: frame.height), top: 328, height: 16)
        place("start", in: CGRect(x: inner.minX + 160, y: 0, width: 48, height: frame.height), top: 328, height: 16)
        place("end", in: CGRect(x: inner.maxX - 36, y: 0, width: 36, height: frame.height), top: 328, height: 16)
        let pressureBounds = CGRect(x: inner.minX + 216, y: 0, width: inner.width - 264, height: frame.height)
        place("pressureState", in: pressureBounds, top: 328, height: 16)
        pressure.frame = MemoryCardLayout.band(in: pressureBounds, top: 333, height: 6)
        regions["pressure"] = pressure.frame
        regions["details"] = CGRect(x: inner.maxX - 72, y: frame.height - 40, width: 72, height: 24)
        regions["processButton"] = CGRect(x: right.maxX - 110, y: frame.height - 90, width: 110, height: 24)
        details.button.frame = regions["details"]!.offsetBy(dx: frame.minX, dy: frame.minY)
        processesButton.frame = regions["processButton"]!.offsetBy(dx: frame.minX, dy: frame.minY)
        if let card { pressure.apply(card.pressureHistory, endingAt: card.pressureHistoryEndAt, theme: theme, style: .memoryAccent) }
        applyAllocation()
        applyProcessBars()
        applyCapacity()
    }

    private func applyCapacity() {
        let key = CapacityKey(allocated: insights?.allocatedBytes, compressed: insights?.compressedBytes,
            total: insights?.physicalCapacity, state: card?.state, rect: capacityTrack.frame, scale: allocation.contentsScale)
        guard key != capacityKey else { return }
        capacityKey = key
        capacityDrawCount += 1
        let segments = insights?.capacitySegments
        for layer in [capacityTrack, capacityAllocated, capacityCompressed] {
            layer.isHidden = segments == nil
            layer.opacity = card?.state == .stalled ? 0.35 : 1
            layer.contentsScale = allocation.contentsScale
        }
        capacityTrack.backgroundColor = Theme.cgColor(hex: theme.accentMemory, alpha: 0.09)
        capacityTrack.borderWidth = 0.5
        capacityTrack.borderColor = Theme.cgColor(hex: theme.accentMemory, alpha: 0.30)
        capacityAllocated.backgroundColor = Theme.cgColor(hex: theme.accentMemory, alpha: 0.48)
        capacityCompressed.backgroundColor = theme.cgColor("accentMemory")
        let bounds = capacityTrack.frame
        let filled = bounds.width * (segments?.allocated ?? 0)
        let compressed = bounds.width * (segments?.compressed ?? 0)
        capacityAllocated.frame = CGRect(x: bounds.minX, y: bounds.minY, width: filled, height: bounds.height)
        capacityCompressed.frame = CGRect(x: bounds.minX + filled - compressed, y: bounds.minY,
                                          width: compressed, height: bounds.height)
    }

    func reapplyForSelfCheck() {
        if let card { apply(card: card, insights: insights) }
    }

    var capacityRenderState: (visible: Bool, allocated: CGRect, compressed: CGRect, opacity: Float) {
        (!capacityTrack.isHidden, capacityAllocated.frame, capacityCompressed.frame, capacityTrack.opacity)
    }

    private func applyProcessBars() {
        let rows = insights?.largestProcesses ?? []
        let fractions = insights?.processBarFractions ?? []
        for index in 0..<3 {
            let track = processTracks[index], bar = processBars[index]
            let visible = index < rows.count
            track.isHidden = !visible
            bar.isHidden = !visible || fractions[index] == 0
            track.backgroundColor = Theme.cgColor(hex: theme.accentMemory, alpha: 0.10)
            bar.backgroundColor = theme.cgColor("accentMemory")
            bar.frame = CGRect(x: track.frame.minX, y: track.frame.minY,
                               width: track.frame.width * (visible ? fractions[index] : 0), height: track.frame.height)
            bar.contentsScale = track.contentsScale
            bar.shadowColor = theme.cgColor("accentMemory")
            bar.shadowOffset = .zero
            bar.shadowRadius = min(3, theme.glowRadius)
            bar.shadowOpacity = Float(theme.glowOpacity)
            let opacity: Float = insights?.processState == .stalled ? 0.35 : 1
            track.opacity = opacity
            bar.opacity = opacity
        }
    }

    private func applyAllocation() {
        guard allocation.bounds.width > 0, let card else { return }
        let key = AllocationKey(history: insights?.allocationHistory ?? [], capacity: insights?.physicalCapacity,
                                end: insights?.historyEndAt, state: card.state,
                                size: allocation.bounds.size, scale: allocation.contentsScale)
        guard key != allocationKey else { return }
        allocationKey = key
        allocationDrawCount += 1
        let capacity = key.capacity ?? 0
        let end = key.end ?? key.history.last?.observedAt
        let history = key.history.filter { point in
            guard let end else { return false }
            return point.observedAt <= end && point.observedAt.duration(to: end) <= .seconds(60)
        }
        hasAllocationReadings = capacity > 0 && history.contains { $0.allocatedBytes != nil }
        set("allocationState", hasAllocationReadings ? "" : (capacity == 0 ? "Allocation unavailable" : "Waiting for allocation history"))
        for (index, value) in [capacity, capacity / 2, UInt64(0)].enumerated() {
            set("axis.\(index)", capacity > 0 ? Format.bytes(value) : "", token: "textTertiary")
        }
        let axis = ChartAxis(min: 0, max: Double(capacity))
        let ages = history.map { point -> Double in
            guard let end else { return .nan }
            let age = point.observedAt.duration(to: end).components
            return Double(age.seconds) + Double(age.attoseconds) / 1e18
        }
        let series = SeriesDescriptor(values: history.map { $0.allocatedBytes.map { Double($0) } ?? .nan },
            axis: axis, colorToken: "accentMemory", lineWidth: 2, fill: .gradient(topOpacity: 0.20), capacity: 600)
        let fresh = card.state == .live && history.last?.allocatedBytes != nil && (ages.last ?? .infinity) <= 2
        allocation.opacity = card.state == .live ? 1 : 0.35
        allocation.apply(series: hasAllocationReadings ? [series] : [], gridlines: [0, Double(capacity) / 2, Double(capacity)],
                         axis: axis, scrollOffset: 0, timeWindow: ChartTimeWindow(sampleAges: ages),
                         glow: true, plotPadding: 8, liveEndpoint: fresh)
    }

    /// Re-register after a parent's broad tooltip changes, so full names take precedence.
    /// Steady 10 Hz updates preserve tracking areas and the user's hover delay.
    func registerTooltips(force: Bool = false) {
        guard let host else { return }
        var next = (insights?.largestProcesses ?? []).enumerated().compactMap { index, row -> Tooltip? in
            guard let rect = regions["process.\(index).name"] else { return nil }
            // The adjacent value is live; the hover exists to reveal the full name and PID.
            return Tooltip(text: "\(row.name) · PID \(row.pid)",
                           rect: rect.offsetBy(dx: frame.minX, dy: frame.minY))
        }
        if let rect = regions["capacity"], !capacityTrack.isHidden {
            next.append(Tooltip(text: "Compressed memory is the bright portion inside allocation. The unfilled track is remaining physical capacity, not guaranteed free memory.",
                rect: rect.offsetBy(dx: frame.minX, dy: frame.minY)))
        }
        guard force || next != registeredTooltips else { return }
        for tag in tooltipTags { host.removeToolTip(tag) }
        tooltipTags = []
        tooltipOwners = []
        registeredTooltips = next
        for tooltip in next {
            let text = tooltip.text as NSString
            tooltipOwners.append(text)
            tooltipTags.append(host.addToolTip(tooltip.rect, owner: text, userData: nil))
        }
    }

    private func accessibilityRect(_ keys: String...) -> CGRect {
        let local = keys.compactMap { regions[$0] }.reduce(CGRect.null) { $0.union($1) }
        return local.isNull ? frame : local.offsetBy(dx: frame.minX, dy: frame.minY)
    }

    func accessibilityCard() -> MetricAccessibility.Card {
        let current = card
        var values: [MetricAccessibility.Value] = [
            .init(id: "reading", label: "Memory health", value: current?.headline ?? "Waiting for memory reading",
                  help: current?.explanation ?? "Waiting for memory reading", rect: accessibilityRect("headline"))
        ]
        if let guidance = labels["explanation"]?.string as? String, !guidance.isEmpty {
            values.append(.init(id: "explanation", label: "Guidance", value: guidance, rect: accessibilityRect("explanation")))
        }
        for (index, name) in ["Allocated / physical capacity", "Compressed, included in allocation", "Reclaimable, not guaranteed free capacity", "Swap"].enumerated() {
            let value = index == 0 ? insights?.allocatedText ?? "Unavailable"
                : labels["metric.\(index).value"]?.string as? String ?? "Unavailable"
            // §5.2.5: the swap caption carries the rate while the swap file is busy, and
            // what is on screen is what is spoken.
            let spokenName = index == 3 ? MetricAccessibility.spoken(insights?.swapLabel ?? name) : name
            values.append(.init(id: "quantity.\(index)", label: spokenName,
                                value: MetricAccessibility.value(value, state: current?.state ?? .warming),
                                rect: accessibilityRect("metric.\(index).label", "metric.\(index).value")))
        }
        values.append(.init(id: "allocation", label: "Allocation history",
            value: hasAllocationReadings
                ? "Allocated memory over the last 60 seconds, from zero to \(insights?.physicalCapacity.map(Format.bytes) ?? "unavailable") physical capacity. Gaps indicate missing readings."
                : "Allocation history unavailable or waiting for readings.",
            help: "Compressed memory is included in allocation. Reclaimable memory is not guaranteed free capacity. Allocation does not determine memory health.",
            rect: accessibilityRect("allocation")))
        if let allocated = insights?.allocatedBytes, let compressed = insights?.compressedBytes,
           let total = insights?.physicalCapacity, insights?.capacitySegments != nil {
            values.append(.init(id: "capacity", label: "Physical memory capacity",
                value: MetricAccessibility.value("\(Format.bytes(allocated)) allocated of \(Format.bytes(total)) physical. \(Format.bytes(compressed)) compressed, included in allocation.",
                    state: current?.state ?? .warming),
                help: "The unfilled track represents remaining physical capacity, not guaranteed free memory. Reclaimable memory and swap are reported separately.",
                rect: accessibilityRect("capacity")))
        }
        values.append(.init(id: "pressure", label: "Pressure history",
                            value: MemoryPressureStrip.summary(current?.pressureHistory ?? [], endingAt: current?.pressureHistoryEndAt),
                            rect: accessibilityRect("pressureTitle", "pressureState", "pressure", "start", "end")))
        let rows = insights?.largestProcesses ?? []
        if rows.isEmpty {
            values.append(.init(id: "processState", label: "Largest visible processes", value: labels["processState"]?.string as? String ?? "Waiting for process readings",
                                rect: accessibilityRect("processState")))
        } else {
            for (index, row) in rows.enumerated() {
                values.append(.init(id: "process.\(row.pid)", label: row.name,
                                    value: MetricAccessibility.value("\(row.residentText) \((insights?.processMeasure ?? .resident).spokenName). \(Int(((insights?.processBarFractions[index] ?? 0) * 100).rounded())) percent of the largest displayed process", state: insights?.processState ?? .warming),
                                    help: "Visible processes only. These values are not additive and do not establish the cause of memory pressure.",
                                    rect: accessibilityRect("process.\(index).name", "process.\(index).value", "process.\(index).bar")))
            }
        }
        return .init(id: "memory", label: "Memory", rect: frame, values: values,
                     button: details.button, additionalButtons: [processesButton])
    }

    func geometryIsValid() -> Bool {
        var graphicKeys: Set<String> = ["details", "processButton"]
        if !pressure.isHidden { graphicKeys.insert("pressure") }
        if !capacityTrack.isHidden { graphicKeys.insert("capacity") }
        if hasAllocationReadings { graphicKeys.insert("allocation") }
        for index in 0..<min(3, insights?.largestProcesses.count ?? 0) { graphicKeys.insert("process.\(index).bar") }
        let visibleRegions = regions.filter { key, _ in
            graphicKeys.contains(key)
                || !((labels[key]?.string as? String) ?? "").isEmpty
        }
        let visible = visibleRegions.map(\.value)
        if ProcessInfo.processInfo.environment["GLOWTOP_LAYOUT_DIAGNOSTICS"] != nil {
            for (key, rect) in visibleRegions {
                if !root.bounds.contains(rect) { print("memory geometry outside \(key): \(rect)") }
                for (otherKey, other) in visibleRegions where key < otherKey {
                    let overlap = rect.intersection(other)
                    if !overlap.isNull, overlap.width > 0, overlap.height > 0 { print("memory overlap \(key)/\(otherKey)") }
                }
            }
        }
        return visible.allSatisfy { root.bounds.contains($0) && CardMetrics.finite($0) }
            && MemoryCardLayout.disjoint(visible)
    }

    /// Rectangle disjointness does not prove that the text fits. Measure the actual fonts,
    /// including wrapped explanations; only process names intentionally allow truncation.
    func textFits() -> Bool {
        labels.allSatisfy { key, layer in
            guard let text = layer.string as? String, !text.isEmpty else { return true }
            if key.hasPrefix("process."), key.hasSuffix(".name") { return true }
            let font = (layer.font as? NSFont) ?? NSFont.systemFont(ofSize: layer.fontSize)
            let attributes: [NSAttributedString.Key: Any] = [.font: font]
            if layer.isWrapped {
                let measured = (text as NSString).boundingRect(
                    with: CGSize(width: layer.bounds.width, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
                return ceil(measured.height) <= layer.bounds.height
            }
            let measured = (text as NSString).size(withAttributes: attributes)
            let fits = ceil(measured.width) <= layer.bounds.width && ceil(measured.height) <= layer.bounds.height
            if !fits, ProcessInfo.processInfo.environment["GLOWTOP_LAYOUT_DIAGNOSTICS"] != nil {
                print("memory text \(key) needs \(measured), has \(layer.bounds.size)")
            }
            return fits
        }
    }
}
