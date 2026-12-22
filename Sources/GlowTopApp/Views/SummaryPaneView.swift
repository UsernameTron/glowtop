import AppKit
import GlowTopCore
import QuartzCore

/// The Summary pane. SPEC.md §4.
///
/// One `NSView` owns the whole content area: §4.1's grid in points, every `CALayer`, every
/// `CGPath`, the display link and §6.7's counter. Eleven child views would be eleven backing
/// stores, eleven `draw(_:)` calls, and eleven places for the identical-frame skip to be
/// decided; card chrome is `backgroundColor` + `borderWidth` + `cornerRadius`, which the
/// compositor does for free.
///
/// The `chartLayers` (Views/ChartLayer.swift) are the chart plot areas, one per plot
/// rect, and sit above the card chrome. Everything else is layers too. The view itself draws
/// nothing: drawn into the root layer, the charts sit beneath ten opaque chrome sublayers and
/// are composited away — `draws` read 10/s on a pane with no visible chart.
@MainActor
final class SummaryPaneView: NSView {
    // MARK: - §4.1 geometry

    /// §4.1's constants live in `CardMetrics` (Views/CardChrome.swift) as of phase-10.
    typealias Metrics = SummaryMetrics
    var documentHeightConstraint: NSLayoutConstraint?
    private var tileRowCache: (width: CGFloat, text: [String], heights: [CGFloat])?

    // MARK: - State

    /// Defaults to `.shared` (production) but is swappable via the `themeStore:` initializer
    /// so gate 12's theme-switch self-check can render against an isolated store instead of
    /// mutating the real `UserDefaults` domain (`ThemeStore.shared`'s own doc comment).
    private var themeStore: ThemeStore = .shared
    private var theme: Theme { themeStore.theme }
    private var model: SummaryModel?
    private var lastPlottedSignature: Int = 0
    private var lastScrollStep: Int = -1
    private var sampledAt: ContinuousClock.Instant?
    private var sampleInterval: Duration = SampleRate.hz10

    /// §6.8 and §6.2. Both stop the display link; neither stops the store from this view.
    var isPaused = false { didSet { updateLinkState() } }
    var isOccluded = false { didSet { updateLinkState() } }

    var onShowMemoryProcesses: (() -> Void)?
    var onKey: ((KeyAction) -> Void)?
    enum KeyAction { case pause, forceSample, toggleFPS }

    var showFPSOverlay = false { didSet { fpsLayer.isHidden = !showFPSOverlay } }

    // MARK: - Layers

    private var cardLayers: [CALayer] = []
    /// One `ChartLayer` per plot rect: CPU, then every tile. Constructed here with
    /// their series and colours as parameters (RENDER-05); Phase 10's pane constructs its own.
    private var chartLayers: [ChartLayer] = []
    /// Printed at launch. Phase-09's spike proved its two arms were a pair by this marker; it
    /// stays because it costs one line and names the renderer a log came from.
    static let chartPathName = "ca"
    private var meters: [MeterLayer] = []
    private var perCoreMeters: [MeterLayer] = []
    private var perCoreCaptions: [CATextLayer] = []
    private var textLayers: [String: CATextLayer] = [:]
    private let fpsLayer = CATextLayer()
    private var processRows: ProcessRowsLayer?
    /// §5.5.3: the card refreshes at 1 Hz, so it is gated on the sample's own timestamp
    /// changing rather than on the 10 Hz tick.
    private var lastProcessSampledAt: ContinuousClock.Instant?
    private var builtCoreCount = 0
    /// The mark width the strip's meters were built with (§4.3.2). A meter's geometry is
    /// fixed when it is made, so a new width means new meters.
    private var builtCellWidth: Double = -1
    /// The display order the strip was last laid out in (§5.1.4).
    private var laidOutCoreOrder: [Int] = []
    /// The clusters the strip was last laid out for (§4.3.2).
    private var laidOutCoreGroups: [[Int]] = []
    private lazy var metricAccessibility = MetricAccessibility(host: self, namespace: "Summary")
    private lazy var memorySummary: MemorySummaryCard = {
        let card = MemorySummaryCard(host: self, theme: theme)
        card.onShowProcesses = { [weak self] in self?.onShowMemoryProcesses?() }
        return card
    }()
    private lazy var neuralDetails = MetricDetailsControl(host: self, label: "Neural Engine")
    /// §4.11: the Details control of every tile that has one, by tile index
    /// (`Metrics.tilesWithDetails`). The Neural Engine's keeps its own name for gate 12.
    private lazy var tileDetails: [Int: MetricDetailsControl] = [
        0: MetricDetailsControl(host: self, label: "Disks"),
        1: MetricDetailsControl(host: self, label: "Network"),
        2: MetricDetailsControl(host: self, label: "Energy"),
        4: neuralDetails,
        6: MetricDetailsControl(host: self, label: "GPU memory"),
        7: MetricDetailsControl(host: self, label: "Cooling"),
    ]

    private static func tileKey(_ index: Int) -> String { "tile.\(index)" }
    private static func tileHasDetails(_ key: String) -> Bool {
        guard key.hasPrefix("tile."), let index = Int(key.dropFirst(5)) else { return false }
        return Metrics.tilesWithDetails.contains(index)
    }

    // MARK: - §6.7 counter

    private var link: CADisplayLink?
    /// §6.7's two numbers, counted in `FrameRateCounter` (Views/FrameRateCounter.swift).
    private let counter = FrameRateCounter()
    /// §9.2's Frame rate row: the counter's last whole-second reading and its instant.
    var frameRate: (fps: Double, at: Date)? { counter.frameRate }
    private let logFPS = ProcessInfo.processInfo.environment["GLOWTOP_LOG_FPS"] != nil
    private let logGeometry = ProcessInfo.processInfo.environment["GLOWTOP_LOG_GEOM"] != nil
    private var loggedGeometry = false

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    /// §4.10: one plain sentence per card, shown on hover in Simple mode. Keyed like
    /// `textLayers`; empty in Technical. Registered over `cardFrames()` in `layout()` and again
    /// whenever the set changes (`PowerFreqPaneView`'s `addToolTip(_:owner:userData:)` pattern).
    private var explanations: [String: String] = [:] {
        didSet { if explanations != oldValue { needsLayout = true } }
    }
    private var tooltipOwners: [NSString] = []
    private struct ExplanationTooltip: Equatable {
        let text: String
        let rect: CGRect
    }
    private var explanationTooltips: [ExplanationTooltip] = []
    private var explanationTooltipTags: [NSView.ToolTipTag] = []
    private static let cardKeys = ["meters", "cpu", "processes", "memory"]
        + (0..<Metrics.tileCount).map { "tile.\($0)" }

    /// The horizontal band the verdict takes out of the footer's line: the word's own measured
    /// width plus §4.10's gap, or nothing at all when there is no verdict (Technical mode, and
    /// any card that is not live).
    private func verdictLayerWidth(_ key: String) -> CGFloat {
        guard let text = textLayers["\(key).verdict"]?.string as? String, !text.isEmpty else { return 0 }
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width) + Metrics.verdictGap
    }

    @discardableResult
    private func registerExplanations() -> Bool {
        guard canLayoutCards else { return false }
        let next = zip(Self.cardKeys, cardFrames()).compactMap { key, frame -> ExplanationTooltip? in
            guard let text = explanations[key], !text.isEmpty else { return nil }
            return ExplanationTooltip(text: text, rect: frame)
        }
        guard next != explanationTooltips else { return false }
        for tag in explanationTooltipTags { removeToolTip(tag) }
        explanationTooltipTags = []
        explanationTooltips = next
        tooltipOwners = []
        for tooltip in next {
            let owner = tooltip.text as NSString
            tooltipOwners.append(owner)
            explanationTooltipTags.append(addToolTip(tooltip.rect, owner: owner, userData: nil))
        }
        return true
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = Theme.cgColor(hex: theme.background)
        buildStaticLayers()
        _ = memorySummary
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleThemeDidChange(_:)),
            name: ThemeStore.didChange, object: nil
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    /// Gate 12's self-check entry point: renders against `themeStore` instead of `.shared`, so
    /// a theme switch can be exercised without writing to the real `UserDefaults` domain.
    convenience init(frame frameRect: NSRect, themeStore: ThemeStore) {
        self.init(frame: frameRect)
        self.themeStore = themeStore
        applyThemeChange()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Data

    func apply(_ model: SummaryModel, sampledAt: ContinuousClock.Instant?, interval: Duration,
               processSampledAt: ContinuousClock.Instant?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        self.model = model
        self.sampledAt = sampledAt
        self.sampleInterval = interval

        // §4.3.3: 1 Hz, deliberately slower than the meters. A list that reshuffles ten
        // times a second is unreadable, and rewriting twelve rows at 10 Hz would also undo
        // §6.9's set-on-change rule nine times out of ten.
        if processSampledAt != lastProcessSampledAt {
            lastProcessSampledAt = processSampledAt
            processRows?.apply(model.processRows)
        }

        if model.perCore.count != builtCoreCount {
            buildPerCoreStrip(count: model.perCore.count)
            needsLayout = true
        } else if stripOrder != laidOutCoreOrder || model.coreLayout.groups != laidOutCoreGroups {
            // A new order moves the marks; new clusters under the same count change their
            // width, which `layout()` sees and rebuilds for.
            needsLayout = true
        }

        applyMeters(model)
        applyText(model)
        applyRightAxis(model)
        memorySummary.apply(card: model.memory, insights: model.memoryInsights)
        memorySummary.registerTooltips()
        for (index, control) in tileDetails where index < model.tiles.count {
            control.update(model.tiles[index].details)
            // The control is named after the tile as it reads now, in either mode.
            control.setSpokenName(model.tiles[index].title)
        }
        // Publish new text and its measured bounds in the same compositor transaction.
        // Waiting for a later AppKit layout could briefly clip a longer rate to old bounds.
        if needsLayout, canLayoutCards { layoutSubtreeIfNeeded() }
        updateAccessibility()

        // A chart redraws when a plotted value changed, not on every tick.
        let signature = plotSignature(model)
        if signature != lastPlottedSignature {
            lastPlottedSignature = signature
            applyChartLayers()
        }
    }

    private func plotSignature(_ model: SummaryModel) -> Int {
        var hasher = Hasher()
        hasher.combine(model.cpuOverview.series.first?.values.last)
        hasher.combine(model.cpuOverview.series.last?.values.last)
        for tile in model.tiles { hasher.combine(tile.series.first?.values.last) }
        return hasher.finalize()
    }

    /// §4.4: the right-hand axis labels and `drawCharts(_:in:)`'s `rightGridlines` argument
    /// are both driven from this one condition -- two independent switches is how a chart
    /// ends up with an axis and no line, or a line with no axis.
    private func applyRightAxis(_ model: SummaryModel) {
        let present = model.cpuOverview.rightAxis != nil
        for value in SummaryModel.cpuRightGridlines {
            setText("cpu.rightAxis.\(Int(value))", present ? "\(Int(value))" : "")
        }
    }

    private func applyMeters(_ model: SummaryModel) {
        for (index, meterModel) in model.meters.enumerated() where index < meters.count {
            meters[index].set(fraction: meterModel.fraction, state: meterModel.state,
                              over: sampleInterval)
        }
        applyPerCoreMeters(model, over: sampleInterval)
    }

    private func applyPerCoreMeters(_ model: SummaryModel, over interval: Duration) {
        for (index, coreModel) in model.perCore.enumerated() where index < perCoreMeters.count {
            perCoreMeters[index].set(fraction: coreModel.fraction, state: coreModel.state,
                                     over: interval)
        }
    }

    // MARK: - Text

    /// §6.9: a `CATextLayer` per label whose string is set **only when it changes**, so text
    /// left the per-frame path for the same reason the meters did.
    private func setText(_ key: String, _ value: String, token: String? = nil,
                         opacity: Float = 1) {
        if (key.hasSuffix(".headline") || key.hasSuffix(".title")),
           (textLayers[key]?.string as? String) != value { needsLayout = true }
        CardChrome.setText(textLayers[key], value, token: token, opacity: opacity, theme: theme)
    }

    private func applyText(_ model: SummaryModel) {
        for (index, meter) in model.meters.enumerated() {
            setText("meter.\(index).label", meter.label,
                    token: meter.state == .live ? meter.colorToken : "textDisabled")
            // §4.10: captions and titles are the model's, so Simple and Technical are one code
            // path with two sets of words. `setText` writes only on change.
            setText("meter.\(index).caption", meter.caption, token: "textSecondary")
        }

        explanations["meters"] = model.cpuOverview.explanation.isEmpty ? "" : SimpleLabels.explanations[0]
        applyCard("cpu", model.cpuOverview)
        explanations["memory"] = model.memory.explanation
        applyCard("processes", model.processes)
        for (index, tile) in model.tiles.enumerated() {
            applyCard("tile.\(index)", tile)
        }
    }

    private func applyCard(_ key: String, _ card: CardModel) {
        // §4.3.3: the process count is a header-right caption in `#6E6E7E`, not an accent.
        if (textLayers["\(key).headline"]?.string as? String) != card.headline { needsLayout = true }
        CardChrome.applyCardText(
            card, headline: textLayers["\(key).headline"], footer: textLayers["\(key).footer"],
            unavailable: textLayers["\(key).unavailable"], theme: theme,
            headlineToken: key == "processes" ? "textTertiary"
                : (key == "memory" ? card.verdict?.colorToken : nil)
        )
        setText("\(key).footer", card.footer, token: "textSecondary", opacity: card.state == .stalled ? 0.35 : 1)
        setText("\(key).title", card.title, token: "textSecondary")
        // §4.10's verdict: bottom-trailing, on the footer's line. Never the card's accent, and
        // empty in Technical mode and on any card that is not live.
        // The word is written on the render path; its width changes the footer's frame, which is
        // a layout concern. Deadbanded verdicts change rarely, so this asks for a layout pass
        // only when the string actually moves.
        let verdictLayer = textLayers["\(key).verdict"]
        let newVerdict = card.verdict?.text ?? ""
        if (verdictLayer?.string as? String) != newVerdict { needsLayout = true }
        setText("\(key).verdict", newVerdict, token: card.verdict?.colorToken ?? "textSecondary")
        explanations[key] = card.explanation
    }

    // MARK: - Theme

    /// The four §4.3.1 meters' tokens, in `meters`' build order (CPU, Clock, Temp, GPU).
    private static let meterAccentTokens = ["accentCPU", "accentClock", "accentThermal", "accentGPU"]
    /// The nine cards that carry a title label — `meters` has none (§4.3.1's comment in
    /// `buildStaticLayers()`).
    private static let titledCardKeys = ["cpu", "processes", "memory"]
        + (0..<Metrics.tileCount).map { "tile.\($0)" }

    @objc private func handleThemeDidChange(_ notification: Notification) {
        guard notification.object as AnyObject? === themeStore else { return }
        applyThemeChange()
    }

    /// §7.3's live-apply, this view's half: every already-built layer's colour is re-derived
    /// from the new theme. Order matters — the shared cache (`MeterLayer`'s texture cache) is
    /// cleared **before** anything downstream reads it again, or a meter reads back its own
    /// stale image under the new key (this sub-step's own recorded failure shape: the charts
    /// repaint and the meters silently stay in the old palette).
    private func applyThemeChange() {
        layer?.backgroundColor = Theme.cgColor(hex: theme.background)

        for chrome in cardLayers {
            chrome.backgroundColor = Theme.cgColor(hex: theme.cardBackground)
            chrome.borderColor = Theme.cgColor(hex: theme.cardBorder)
        }

        let titleColor = Theme.cgColor(hex: theme.textSecondary)
        for key in Self.titledCardKeys {
            textLayers["\(key).title"]?.foregroundColor = titleColor
        }
        let captionColor = Theme.cgColor(hex: theme.textSecondary)
        for index in 0..<meters.count {
            textLayers["meter.\(index).caption"]?.foregroundColor = captionColor
        }
        let disabledColor = Theme.cgColor(hex: theme.textDisabled)
        for value in CardMetrics.percentGridlines {
            textLayers["cpu.axis.\(Int(value))"]?.foregroundColor = disabledColor
        }
        for value in SummaryModel.cpuRightGridlines {
            textLayers["cpu.rightAxis.\(Int(value))"]?.foregroundColor = disabledColor
        }
        fpsLayer.foregroundColor = disabledColor

        // Data-dependent text (card headlines/footers, meter labels) re-derives its token from
        // the current model through the same call that set it the first time — no second,
        // separately-maintained mapping of key to token.
        if let model {
            applyText(model)
        }

        // The shared cache, cleared before anything reads it again.
        MeterLayer.invalidateTextureCache()

        for (index, meter) in meters.enumerated() where index < Self.meterAccentTokens.count {
            let hex = theme[Self.meterAccentTokens[index]] ?? theme.accentCPU
            meter.updateTheme(accentHex: hex, theme: theme)
        }
        for meter in perCoreMeters {
            meter.updateTheme(accentHex: theme.accentCPU, theme: theme)
        }
        memorySummary.updateTheme(theme)

        processRows?.updateTheme(theme)

        for chart in chartLayers { chart.applyTheme(theme, colors: themeStore.colors) }
        needsLayout = true
    }

    // MARK: - Static layer construction

    private func buildStaticLayers() {
        guard let root = layer else { return }

        // Stable card identities: CPU row, memory, then the tiles; frames place memory first. `accent` is a §7.2 token name:
        // `addText` resolves tokens, and a hex string handed to it resolves to the
        // fallback colour with an error logged per card.
        let cards: [(key: String, accent: String, title: String)] = [
            ("meters", "accentCPU", ""),
            ("cpu", "accentCPU", "CPU OVERVIEW"),
            ("processes", "accentCPU", "TOP CPU PROCESSES"),
            ("memory", "accentMemory", "MEMORY ALLOCATION"),
            ("tile.0", "accentDisk", "DISKS"), ("tile.1", "accentNetwork", "NETWORK"),
            ("tile.2", "accentEnergy", "ENERGY"), ("tile.3", "accentGPU", "GPU 0"),
            ("tile.4", "accentNPU", "NPU 0"), ("tile.5", "accentThermal", "THERMALS"),
            ("tile.6", "accentGPU", "GPU MEMORY"), ("tile.7", "accentThermal", "COOLING"),
        ]

        // Sublayer order is z-order, and `CALayer.render(in:)` — gate 12's instrument —
        // honours only that order, not `zPosition`. So: every chrome, then the charts, then
        // every mark and label, in three passes rather than one interleaved one.
        for _ in cards {
            let chrome = CardChrome.makeCardLayer(theme: theme)
            root.addSublayer(chrome)
            cardLayers.append(chrome)
        }

        // §6.5: the charts, one container per plot rect, above the chrome and below the
        // marks. Capacities in `applyChartLayers`' order: §4.4 and §4.5 plot 600, §4.6's
        // tiles 240.
        for capacity in [600] + Array(repeating: 240, count: Metrics.tileCount) {
            let chart = ChartLayer(capacity: capacity)
            chart.applyTheme(theme, colors: themeStore.colors)
            root.addSublayer(chart)
            chartLayers.append(chart)
        }

        // §4.3.1 gives the meters card no title, headline or footer, so it gets no text
        // layers: a headline nothing ever writes keeps its `···` forever.
        for card in cards where card.key != "meters" && card.key != "memory" {
            addText("\(card.key).title", card.title, size: 13, weight: .semibold,
                    token: "textSecondary", alignment: .left, tracking: 0.66)
            // §4.3.3: the process count remains a supporting header caption.
            let count = card.key == "processes"
            addText("\(card.key).headline", "···", size: count ? 12 : 26,
                    weight: count ? .regular : .medium,
                    token: count ? "textTertiary" : card.accent, alignment: .right,
                    monospacedDigits: true)
            addText("\(card.key).footer", "", size: 12, weight: .regular,
                    token: "textSecondary", alignment: .left)
            textLayers["\(card.key).footer"]?.isWrapped = true
            textLayers["\(card.key).footer"]?.truncationMode = .none
            addText("\(card.key).unavailable", "", size: 13, weight: .regular,
                    token: "textDisabled", alignment: .center)
            addText("\(card.key).verdict", "", size: 12, weight: .semibold,
                    token: "textSecondary", alignment: .right)
        }

        // §4.3.1's four meters and their labels/captions.
        let meterSpecs: [(String, String)] = [
            (theme.accentCPU, "CPU"), (theme.accentClock, "CLOCK"),
            (theme.accentThermal, "TEMP"), (theme.accentGPU, "GPU"),
        ]
        for (index, spec) in meterSpecs.enumerated() {
            let meter = MeterLayer(geometry: .verticalMeter, accentHex: spec.0, theme: theme)
            meter.addTo(root)
            meters.append(meter)
            addText("meter.\(index).label", "—", size: 14, weight: .medium,
                    token: "textDisabled", alignment: .center, monospacedDigits: true)
            addText("meter.\(index).caption", spec.1, size: 11, weight: .regular,
                    token: "textSecondary", alignment: .center)
            textLayers["meter.\(index).caption"]?.truncationMode = .none
        }

        processRows = ProcessRowsLayer(root: root, theme: theme)

        // §4.4's left axis labels (`CardMetrics.percentGridlines` carries the rule).
        for value in CardMetrics.percentGridlines {
            addText("cpu.axis.\(Int(value))", "\(Int(value))", size: 11, weight: .regular,
                    token: "textDisabled", alignment: .right)
        }

        // §4.4's right-hand axis labels, created once and blank until the temperature series
        // is present. Driven by `string`, not `isHidden`: a `CATextLayer` created hidden and
        // later unhidden never gets its content rasterized by the offscreen render path gate
        // 12 uses, since nothing ever drives its display cycle -- `setText`'s change-driven
        // `string` update is what every other label in this view already relies on for that.
        for value in SummaryModel.cpuRightGridlines {
            addText("cpu.rightAxis.\(Int(value))", "", size: 11, weight: .regular,
                    token: "textDisabled", alignment: .right)
        }

        fpsLayer.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        fpsLayer.fontSize = 10
        fpsLayer.foregroundColor = Theme.cgColor(hex: theme.textDisabled)
        fpsLayer.alignmentMode = .right
        fpsLayer.isHidden = true
        fpsLayer.actions = ["contents": NSNull()]
        root.addSublayer(fpsLayer)
    }

    private func addText(_ key: String, _ string: String, size: CGFloat,
                         weight: NSFont.Weight, token: String,
                         alignment: CATextLayerAlignmentMode, tracking: CGFloat = 0,
                         monospacedDigits: Bool = false) {
        let layer = CardChrome.makeTextLayer(
            string, size: size, weight: weight, token: token, alignment: alignment,
            tracking: tracking, monospacedDigits: monospacedDigits, theme: theme
        )
        textLayers[key] = layer
        self.layer?.addSublayer(layer)
    }

    private func buildPerCoreStrip(count: Int) {
        guard canLayoutCards else { return }
        for meter in perCoreMeters {
            meter.unlit.removeFromSuperlayer()
            meter.lit.removeFromSuperlayer()
        }
        for caption in perCoreCaptions { caption.removeFromSuperlayer() }
        perCoreMeters = []
        perCoreCaptions = []
        builtCoreCount = count
        let strip = stripLayout(count: count)
        builtCellWidth = strip.cellWidth
        guard let root = layer, count > 0 else { return }

        let width = max(1, CGFloat(strip.cellWidth))
        for _ in 0..<count {
            let meter = MeterLayer(geometry: .perCoreStrip(width: width),
                                   accentHex: theme.accentCPU, theme: theme)
            meter.addTo(root)
            meter.updateScale(window?.backingScaleFactor ?? 2)
            perCoreMeters.append(meter)

            // §4.3.2's cluster captions. P `#7A7A88`, E `#57575F` — §4.3.2 literals with no
            // §7.2 token, so they stay call-site constants naming their section.
            let caption = CATextLayer()
            caption.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            caption.fontSize = 11
            caption.alignmentMode = .center
            caption.contentsScale = window?.backingScaleFactor ?? 2
            caption.actions = ["contents": NSNull()]
            root.addSublayer(caption)
            perCoreCaptions.append(caption)
        }
    }

    /// §4.3.2: where the strip's marks sit for the CPU card's current width, clustered as
    /// §5.1.4's layout groups them.
    private func stripLayout(count: Int) -> CoreStripLayout {
        let (_, cpuWidth, _) = Metrics.row1Widths(contentWidth: contentWidth)
        let inner = cpuWidth - Metrics.cardPadding * 2
        let runs = CoreStripLayout.runs(order: coreOrder(count: count),
                                        groups: model?.coreLayout.groups ?? [])
        return CoreStripLayout.make(width: Double(inner), groupSizes: runs)
    }

    private var contentWidth: CGFloat { bounds.width - Metrics.outerPadding * 2 }
    private var canLayoutCards: Bool {
        CardMetrics.canLayout(bounds, cards: cardFrames(), minimumInnerWidth: 88)
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        let height = minimumDocumentHeight(forWidth: bounds.width)
        if documentHeightConstraint?.constant != height { documentHeightConstraint?.constant = height }
        guard canLayoutCards else { return }
        if let model {
            // §4.3.2: a new core count or a new card width is a new strip. Without the
            // second test the marks keep the width of the window they were first drawn in.
            let count = model.perCore.count
            let stale = count != builtCoreCount || stripLayout(count: count).cellWidth != builtCellWidth
            if stale {
                buildPerCoreStrip(count: count)
                // New marks show their value at once. Animated up from empty over a sample
                // interval, the whole strip flashed on every step of a window resize.
                applyPerCoreMeters(model, over: .zero)
                applyPerCoreCaptions(model.perCore)
            }
        }
        layoutCards()
        let explanationsChanged = registerExplanations()
        memorySummary.registerTooltips(force: explanationsChanged)
        updateAccessibility()
        if logGeometry, !loggedGeometry, bounds.width > 1 {
            loggedGeometry = true
            let (a, b, c) = Metrics.row1Widths(contentWidth: contentWidth)
            let inWindow = convert(bounds, to: nil)
            let firstRow = Metrics.tileRows(contentWidth: contentWidth).first?.count ?? 1
            print(String(
                format: "pane bounds=%.1fx%.1f inWindow=%.1f,%.1f content=%.1f row1=%.1f/%.1f/%.1f tiles=%.1f memory=360",
                bounds.width, bounds.height, inWindow.minX, inWindow.maxY, contentWidth, a, b, c,
                Metrics.tileWidth(contentWidth: contentWidth, inRowOf: firstRow)
            ))
            fflush(stdout)
        }
    }

    private func footerHeight(_ key: String, width: CGFloat) -> CGFloat {
        guard let text = textLayers["\(key).footer"]?.string as? String, !text.isEmpty else { return 16 }
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: max(1, width - verdictLayerWidth(key)), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: 12)])
        return max(16, ceil(measured.height))
    }

    /// One height per tile row (§4.6): the tallest tile in the row decides, and a row is
    /// never shorter than `tileRowHeight`. Rows come from `Metrics.tileRows`, so this holds
    /// for any number of rows and any number of tiles in a row.
    private func tileHeights(content: CGFloat) -> [CGFloat] {
        let text = (0..<Metrics.tileCount).flatMap { index in
            ["title", "headline", "footer", "verdict"].map { textLayers["tile.\(index).\($0)"]?.string as? String ?? "" }
        }
        if let cache = tileRowCache, cache.width == content, cache.text == text { return cache.heights }
        let heights: [CGFloat] = Metrics.tileRows(contentWidth: content).map { row -> CGFloat in
            let width = Metrics.tileWidth(contentWidth: content, inRowOf: row.count) - 2 * Metrics.cardPadding
            return row.reduce(Metrics.tileRowHeight) { height, index in
                let key = Self.tileKey(index)
                let header = CardChrome.headerLayout(in: CGRect(x: 0, y: 0, width: max(1, width), height: 300),
                    title: textLayers["\(key).title"], headline: textLayers["\(key).headline"],
                    hasDetails: Self.tileHasDetails(key), typography: .summary)
                return max(height, 2 * Metrics.cardPadding + header.height + 24 + 60 + footerHeight(key, width: width))
            }
        }
        tileRowCache = (content, text, heights)
        return heights
    }

    func minimumDocumentHeight(forWidth width: CGFloat) -> CGFloat {
        guard width >= 400 else { return Metrics.paneHeight }
        let content = max(1, width - Metrics.outerPadding * 2)
        let tiles = tileHeights(content: content)
        return Metrics.outerPadding * 2 + Metrics.memoryRowHeight + Metrics.row1Height
            + tiles.reduce(0, +) + Metrics.gap * CGFloat(tiles.count + 1)
            + (content < Metrics.processBreakpoint ? Metrics.row1Height + Metrics.gap : 0)
    }

    private func textFits() -> Bool {
        textLayers.allSatisfy { key, layer in
            guard let text = layer.string as? String, !text.isEmpty else { return true }
            let font = (layer.font as? NSFont) ?? NSFont.systemFont(ofSize: layer.fontSize)
            let size = layer.isWrapped
                ? (text as NSString).boundingRect(with: CGSize(width: layer.bounds.width, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).size
                : (text as NSString).size(withAttributes: [.font: font])
            let fits = ceil(size.width) <= layer.bounds.width + 1 && ceil(size.height) <= layer.bounds.height
            if !fits, ProcessInfo.processInfo.environment["GLOWTOP_LAYOUT_DIAGNOSTICS"] != nil {
                print("summary text \(key) needs \(size), has \(layer.bounds.size)")
            }
            return fits
        }
    }

    /// Every card's frame in the pane's bottom-left origin space, in §4.1's order.
    func cardFrames() -> [CGRect] {
        let content = contentWidth
        let (metersW, cpuW, procW) = Metrics.row1Widths(contentWidth: content)
        let tileRows = Metrics.tileRows(contentWidth: content)
        let narrow = content < Metrics.processBreakpoint
        let x0 = Metrics.outerPadding
        // Keep the first instrument pinned to the top, including in tall viewports.
        let extra = max(0, bounds.height - minimumDocumentHeight(forWidth: bounds.width))
        // §4.1's wide profile spends spare viewport on the tile rows, whose plots take it,
        // up to a cap for each row. What is left stays below the last row.
        let growth = Metrics.tileRowGrowth(contentWidth: content, extra: extra, rows: tileRows.count)
        let rowHeights: [CGFloat] = tileHeights(content: content).map { (height: CGFloat) -> CGFloat in
            height + growth
        }
        // Tile rows stack upwards from the bottom edge: the last row is the lowest.
        var rowY = Array(repeating: CGFloat(0), count: tileRows.count)
        var cursor = Metrics.outerPadding + extra - growth * CGFloat(tileRows.count)
        for row in tileRows.indices.reversed() {
            rowY[row] = cursor
            cursor += rowHeights[row] + Metrics.gap
        }
        let processY = cursor
        let row1Y = processY + (narrow ? Metrics.row1Height + Metrics.gap : 0)
        let row2Y = row1Y + Metrics.row1Height + Metrics.gap

        var frames: [CGRect] = [
            CGRect(x: x0, y: row1Y, width: metersW, height: Metrics.row1Height),
            CGRect(x: x0 + metersW + Metrics.gap, y: row1Y, width: cpuW, height: Metrics.row1Height),
            CGRect(x: narrow ? x0 : x0 + metersW + cpuW + Metrics.gap * 2, y: processY, width: procW,
                   height: Metrics.row1Height),
            CGRect(x: x0, y: row2Y, width: content, height: Metrics.memoryRowHeight),
        ]
        // Indexed by tile, not by position: `frames[4 + n]` is tile n wherever its row
        // puts it, which is what every caller and gate 12 already assume.
        var tileFrames = Array(repeating: CGRect.zero, count: Metrics.tileCount)
        for (row, tiles) in tileRows.enumerated() {
            let tileW = Metrics.tileWidth(contentWidth: content, inRowOf: tiles.count)
            for (column, index) in tiles.enumerated() where index < tileFrames.count {
                tileFrames[index] = CGRect(x: x0 + CGFloat(column) * (tileW + Metrics.gap), y: rowY[row],
                                           width: tileW, height: rowHeights[row])
            }
        }
        frames.append(contentsOf: tileFrames)
        return frames
    }

    private func layoutCards() {
        guard canLayoutCards else { return }
        let frames = cardFrames()
        let scale = window?.backingScaleFactor ?? 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Each container is framed to its plot rect, in the pane's own bottom-left space.
        // No conversion: the view is unflipped and a layer's `geometryFlipped` is false.
        let plots = [cpuPlotRect(frames[1])]
            + (0..<Metrics.tileCount).map {
                tilePlotRect(frames[4 + $0], hasDetails: Metrics.tilesWithDetails.contains($0))
            }
        for (chart, plot) in zip(chartLayers, plots) {
            chart.contentsScale = scale
            chart.frame = plot
        }
        for (index, frame) in frames.enumerated() where index < cardLayers.count {
            cardLayers[index].frame = frame
        }

        for (index, key) in Self.cardKeys.enumerated() where index < frames.count {
            if key != "memory" { layoutCardText(key, in: frames[index], scale: scale) }
        }

        processRows?.layout(in: frames[2], scale: scale)
        layoutAxisLabels(in: frames[1], scale: scale)
        layoutMeters(in: frames[0], scale: scale)
        layoutPerCore(in: frames[1], scale: scale)
        memorySummary.layout(in: frames[3], scale: scale)
        memorySummary.registerTooltips()
        for (index, control) in tileDetails where 4 + index < frames.count {
            let tileInner = frames[4 + index].insetBy(dx: Metrics.cardPadding, dy: Metrics.cardPadding)
            control.button.frame = CGRect(x: tileInner.maxX - 72, y: tileInner.maxY - 24,
                                          width: 72, height: 24)
        }

        // 4.2: bottom-right of the CPU Overview card's plot area, not the pane's top-right --
        // the top-right placement began overlapping the process card's title line once
        // phase-03's G6 removed the dead band above it.
        let cpuPlot = cpuPlotRect(frames[1])
        fpsLayer.contentsScale = scale
        fpsLayer.frame = CGRect(x: cpuPlot.maxX - 160 - 4, y: cpuPlot.minY + 4,
                                width: 160, height: 14)
        CATransaction.commit()

        // The paths are built in each container's own space, so a new frame is a new path.
        applyChartLayers()
    }

    /// §4.3.2: the chart fills the height remaining between the per-core strip's captions
    /// and the footer.
    func cpuPlotRect(_ cardFrame: CGRect) -> CGRect {
        let inner = cardFrame.insetBy(dx: Metrics.cardPadding, dy: Metrics.cardPadding)
        let stripY = inner.maxY - headerLayout("cpu", in: cardFrame).height - theme.glowRadius - 8 - 6
        let captionBottom = stripY - theme.glowRadius - 10 - 15
        let top = captionBottom - 24
        let bottom = inner.minY + footerHeight("cpu", width: inner.width) + 12
        return CGRect(x: inner.minX, y: bottom, width: inner.width,
                      height: max(top - bottom, 0))
    }

    /// §4.6's tiles: between the headline and the footer.
    func tilePlotRect(_ cardFrame: CGRect, hasDetails: Bool = false) -> CGRect {
        let inner = cardFrame.insetBy(dx: Metrics.cardPadding, dy: Metrics.cardPadding)
        let key = cardFrames().firstIndex(of: cardFrame).map { "tile.\($0 - 4)" } ?? "tile.0"
        let top = inner.maxY - headerLayout(key, in: cardFrame, hasDetails: hasDetails || Self.tileHasDetails(key)).height - 12
        let bottom = inner.minY + footerHeight(key, width: inner.width) + 12
        return CGRect(x: inner.minX, y: bottom, width: inner.width,
                      height: max(top - bottom, 0))
    }

    private func headerLayout(_ key: String, in frame: CGRect, hasDetails: Bool = false) -> CardChrome.HeaderLayout {
        CardChrome.headerLayout(in: frame.insetBy(dx: Metrics.cardPadding, dy: Metrics.cardPadding),
                                title: textLayers["\(key).title"], headline: textLayers["\(key).headline"],
                                caption: key == "processes", hasDetails: hasDetails, typography: .summary)
    }

    private func layoutCardText(_ key: String, in frame: CGRect, scale: CGFloat) {
        let inner = frame.insetBy(dx: Metrics.cardPadding, dy: Metrics.cardPadding)
        let header = headerLayout(key, in: frame, hasDetails: Self.tileHasDetails(key))
        textLayers["\(key).title"]?.contentsScale = scale
        textLayers["\(key).title"]?.frame = header.title
        textLayers["\(key).headline"]?.contentsScale = scale
        textLayers["\(key).headline"]?.frame = header.headline
        // §4.10's verdict shares the footer's line, so the footer gives up exactly the width
        // the verdict word needs and no more: a fixed reservation would truncate footers that
        // fit today (at §3.1's minimum window the Simple disks footer already fills its layer).
        let verdictWidth = verdictLayerWidth(key)
        if let footer = textLayers["\(key).footer"] {
            footer.contentsScale = scale
            footer.frame = CGRect(x: inner.minX, y: inner.minY,
                                  width: max(inner.width - verdictWidth, 0), height: footerHeight(key, width: inner.width))
        }
        if let verdict = textLayers["\(key).verdict"] {
            verdict.contentsScale = scale
            verdict.frame = CGRect(x: inner.maxX - max(verdictWidth - Metrics.verdictGap, 0),
                                   y: inner.minY,
                                   width: max(verdictWidth - Metrics.verdictGap, 0), height: 16)
        }
        if let unavailable = textLayers["\(key).unavailable"] {
            unavailable.contentsScale = scale
            unavailable.isWrapped = true
            unavailable.frame = CGRect(x: inner.minX, y: inner.midY - 20,
                                       width: inner.width, height: 40)
        }
    }

    private func layoutAxisLabels(in cardFrame: CGRect, scale: CGFloat) {
        let plot = cpuPlotRect(cardFrame)
        guard plot.height > 1 else { return }
        for value in CardMetrics.percentGridlines {
            guard let label = textLayers["cpu.axis.\(Int(value))"] else { continue }
            label.contentsScale = scale
            let y = plot.minY + plot.height * ChartAxis.percent.normalise(value)
            label.frame = CGRect(x: plot.minX, y: y + 1, width: 28, height: 15)
        }
        // §4.4's right-hand axis. Positioned whether or not it is currently hidden --
        // `isHidden` is the only thing `applyRightAxis(_:)` toggles.
        for value in SummaryModel.cpuRightGridlines {
            guard let label = textLayers["cpu.rightAxis.\(Int(value))"] else { continue }
            label.contentsScale = scale
            let y = plot.minY + plot.height * ChartAxis.celsius.normalise(value)
            label.frame = CGRect(x: plot.maxX - 28, y: y + 1, width: 28, height: 15)
        }
    }

    /// §4.3.1: four meters side by side, each with a label 8 pt below and a caption 2 pt
    /// below that.
    private func layoutMeters(in frame: CGRect, scale: CGFloat) {
        let inner = frame.insetBy(dx: Metrics.cardPadding, dy: Metrics.cardPadding)
        let meterWidth: CGFloat = 22
        let spacing = (inner.width - meterWidth * 4) / 3

        let baseY = inner.minY + 48

        for (index, meter) in meters.enumerated() {
            let x = inner.minX + CGFloat(index) * (meterWidth + spacing)
            meter.updateScale(scale)
            meter.layout(origin: CGPoint(x: x, y: baseY))

            if let label = textLayers["meter.\(index).label"] {
                label.contentsScale = scale
                label.frame = CGRect(x: x - spacing / 2, y: baseY - 12 - 18,
                                     width: meterWidth + spacing, height: 18)
            }
            if let caption = textLayers["meter.\(index).caption"] {
                caption.contentsScale = scale
                caption.frame = CGRect(x: x - spacing / 2, y: baseY - 12 - 18 - 6 - 15,
                                       width: meterWidth + spacing, height: 15)
            }
        }

    }

    /// Display position to kernel index (§5.1.4): the fastest tier's cores first, wherever
    /// the kernel numbers them. Index order when the model's order does not name exactly
    /// the built cells, so a mark is never left without a place.
    private var stripOrder: [Int] { coreOrder(count: perCoreMeters.count) }

    /// The same rule for a strip of `count` marks, which is what a strip being built needs
    /// before it has any.
    private func coreOrder(count: Int) -> [Int] {
        guard let order = model?.coreLayout.order, order.count == count,
              Set(order) == Set(0..<count) else { return Array(0..<count) }
        return order
    }

    /// §4.3.2's strip, directly under the headline.
    private func layoutPerCore(in frame: CGRect, scale: CGFloat) {
        laidOutCoreGroups = model?.coreLayout.groups ?? []
        guard !perCoreMeters.isEmpty else { return }
        let inner = frame.insetBy(dx: Metrics.cardPadding, dy: Metrics.cardPadding)
        let strip = stripLayout(count: perCoreMeters.count)
        let width = max(1, CGFloat(strip.cellWidth))
        let stripY = inner.maxY - headerLayout("cpu", in: frame).height - theme.glowRadius - 8 - 6

        let order = stripOrder
        laidOutCoreOrder = order
        for (position, index) in order.enumerated()
        where index < perCoreCaptions.count && position < strip.offsets.count {
            let x = inner.minX + CGFloat(strip.offsets[position])
            let meter = perCoreMeters[index]
            meter.updateScale(scale)
            meter.layout(origin: CGPoint(x: x, y: stripY))

            let caption = perCoreCaptions[index]
            caption.contentsScale = scale
            caption.frame = CGRect(x: x, y: stripY - theme.glowRadius - 10 - 15, width: width, height: 15)
        }
    }

    /// §4.3.2's per-core captions carry the tier split, so they are applied with the model.
    /// The dimmer of §4.3.2's two colours marks the slowest tier of a multi-tier chip; which
    /// cores those are comes from the model's layout (§5.1.4), never from the letter.
    func applyPerCoreCaptions(_ models: [MeterModel]) {
        let dimmed = model?.coreLayout.dimmed ?? []
        for (index, model) in models.enumerated() where index < perCoreCaptions.count {
            let caption = perCoreCaptions[index]
            if (caption.string as? String) != model.caption { caption.string = model.caption }
            let isDimmed = index < dimmed.count && dimmed[index]
            let hex = isDimmed ? SpecLiteralColor.clusterCaptionE : SpecLiteralColor.clusterCaptionP
            caption.foregroundColor = Theme.cgColor(hex: hex)
        }
    }

    /// The same current model drives pixels and VoiceOver; no independent health rules here.
    private func updateAccessibility(force: Bool = false) {
        guard let model, canLayoutCards else { return }
        let frames = cardFrames()
        var cards: [MetricAccessibility.Card] = []
        let gaugeNames = ["Processor activity", "Processor speed", "Temperature", "Graphics activity"]
        let gauges = model.meters.enumerated().map { index, meter in
            MetricAccessibility.Value(id: "gauge.\(index)",
                                      label: index < gaugeNames.count ? gaugeNames[index] : meter.caption,
                                      value: MetricAccessibility.value(meter.label, state: meter.state),
                                      rect: CGRect(x: frames[0].minX + CGFloat(index) * frames[0].width / 4,
                                                   y: frames[0].minY, width: frames[0].width / 4,
                                                   height: frames[0].height))
        }
        cards.append(.init(id: "gauges", label: "Quick gauges", rect: frames[0], values: gauges))
        let coreValues = model.perCore.enumerated().map { index, core in
            MetricAccessibility.Value(id: "core.\(index)", label: model.coreLayout.spokenLabel(core: index),
                                      value: MetricAccessibility.value(core.label, state: core.state),
                                      rect: index < perCoreCaptions.count ? perCoreCaptions[index].frame : frames[1])
        }
        cards.append(.init(id: "processor", label: "Processor", rect: frames[1],
                           values: MetricAccessibility.cardValues(model.cpuOverview,
                             chart: "Recent processor activity samples. Higher activity means more work, not necessarily a problem.") + coreValues))
        let rows = model.processRows.map { row in
            MetricAccessibility.Value(id: "process.\(row.pid)", label: row.name,
                                      value: "Processor \(MetricAccessibility.spoken(row.cpu)). "
                                        + "Graphics \(MetricAccessibility.spoken(row.gpu)). "
                                        + "Memory \(MetricAccessibility.spoken(row.memory)).",
                                      help: "Measured process readings; this list does not establish the cause of memory pressure.",
                                      rect: processRows?.accessibilityRect(for: row.pid) ?? frames[2])
        }
        cards.append(.init(id: "processes", label: model.processes.title, rect: frames[2],
                           values: [.init(id: "status", label: "Status",
                                          value: MetricAccessibility.state(model.processes.state))] + rows))
        cards.insert(memorySummary.accessibilityCard(), at: 0)
        // In reading order, row by row, so VoiceOver meets the tiles as the eye does.
        for index in Metrics.tileRows(contentWidth: contentWidth).joined()
        where index < model.tiles.count && 4 + index < frames.count {
            let tile = model.tiles[index]
            cards.append(.init(id: "tile.\(index)", label: tile.title, rect: frames[4 + index],
                               values: MetricAccessibility.cardValues(tile,
                                 chart: tile.series.isEmpty ? "" : "Recent samples of the measured quantity."),
                               button: tileDetails[index]?.button))
        }
        metricAccessibility.update(cards, force: force)
    }

    /// A window dragged from a 2× panel to a 1× external otherwise keeps 2× text (soft) and
    /// 2× textures (half size).
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        MeterLayer.invalidateTextureCache()
        // A scale change invalidates everything: `layoutCards()` re-frames, re-scales and
        // re-applies every chart; there is no partial answer to it.
        needsLayout = true
    }

    // MARK: - Display link and §6.7's two numbers

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateLinkState()
        window?.makeFirstResponder(self)
    }

    private func updateLinkState() {
        link?.invalidate()
        link = nil
        // §6.2 and §6.8: no window, occluded, or paused means no per-frame callback at all.
        guard window != nil, !isPaused, !isOccluded else { return }
        // The counter window has to start over with the link (`FrameRateCounter.reset()`
        // carries phase-07's reason).
        counter.reset()
        let newLink = displayLink(target: self, selector: #selector(tick))
        newLink.add(to: .main, forMode: .common)
        link = newLink
    }

    @objc private func tick() {
        // §6.6 rule 4: the plot's x-offset advances continuously between samples. Redraw
        // only when that offset crosses a whole backing pixel — a tick whose output would be
        // pixel-identical to the frame already on screen is skipped (§6.7).
        //
        // At ~478 pt of plot for 600 samples the scroll is 0.80 pt per sample. On a 2× panel
        // that is 1.6 px and this fires twice an interval; on a 1× panel it is 0.8 px and it
        // never fires at all, which is correct — between samples there is genuinely nothing
        // new to draw, and the redraw comes from `apply(_:)` when a plotted value changes.
        if let sampledAt {
            let fraction = Interpolation.fraction(now: ContinuousClock().now,
                                                  sampledAt: sampledAt, interval: sampleInterval)
            let scale = Double(window?.backingScaleFactor ?? 2)
            let step = Int((fraction * plotWidth / Double(599) * scale).rounded(.down))
            if step != lastScrollStep {
                lastScrollStep = step
                applyChartLayers()
            }
        }

        // §6.7's counter closes a whole second and prints the harness's `fps` line itself.
        guard counter.tick(window: window, logFPS: logFPS) else { return }
        if showFPSOverlay {
            fpsLayer.string = String(format: "fps %.1f · draws %.1f", counter.fps, counter.draws)
        }
    }

    private var plotWidth: Double {
        let (_, cpuW, _) = Metrics.row1Widths(contentWidth: contentWidth)
        return Double(cpuW - Metrics.cardPadding * 2)
    }

    // MARK: - §3.5's view-local keys

    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case " " where !event.modifierFlags.contains(.command):
            onKey?(.pause)
        case "r" where event.modifierFlags.contains(.command):
            onKey?(.forceSample)
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: - Charts

    /// §6.5: the charts, as parameters to one `ChartLayer` each, at the current scroll
    /// offset. One transaction, actions disabled. Called when a plotted value changed
    /// (`apply(_:)`), when the scroll crossed a backing pixel (`tick()`), and on layout.
    ///
    /// §6.7's second number is counted here, where new pixels are actually produced. Counting
    /// it in `tick()` instead reported only the scroll-driven redraws and missed every
    /// data-driven one, which read as `draws 0.0` on a pane that was updating fine. §6.7's
    /// warning is about calling this number *fps* — reported as `draws` beside a
    /// separately-counted `fps`, it is the quantity §6.7 asks for.
    private func applyChartLayers() {
        // One chart for the CPU card and one for each tile. Compared against the tile
        // count, never a literal: a literal left behind when 1.3 added two tiles fed no
        // chart at all, and only the pixel assertions of gate 12 said so.
        guard let model, chartLayers.count == 1 + Metrics.tileCount, canLayoutCards else { return }
        counter.countDraw()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let cpu = chartLayers[0]
        cpu.apply(series: model.cpuOverview.series, gridlines: CardMetrics.percentGridlines, axis: .percent,
                  rightGridlines: SummaryModel.cpuRightGridlines,
                  rightAxis: model.cpuOverview.rightAxis,
                  scrollOffset: scrollOffset(for: cpu.bounds, capacity: 600))

        // §4.6's tiles through one routine. An unavailable tile has an empty `series`
        // and draws **nothing** — no gridlines, no empty plot. §4.8 says the plot area is
        // omitted entirely, and a tile with axes and no line is indistinguishable from a live
        // tile reading zero on a quiet machine, which is the confusion §4.8 exists to prevent.
        for (index, tile) in model.tiles.enumerated() where 1 + index < chartLayers.count {
            let chart = chartLayers[1 + index]
            chart.apply(series: tile.series, gridlines: [], axis: tile.axis ?? .percent,
                        scrollOffset: scrollOffset(for: chart.bounds, capacity: 240))
        }
        CATransaction.commit()
    }

    /// Gate 12 renders into a 1× context. Windowless, `layoutCards()` gives every chart layer
    /// its 2× default; a `CAShapeLayer` rasterizes straight into the context at whatever
    /// scale it carries, and phase-09's spike found that a layer rasterized at one scale and
    /// captured at another reads as a quarter-pixel phase difference along every stroke. The
    /// charts are pinned to the context's own scale here, for the offscreen check only;
    /// nothing on screen goes through this.
    func pinChartsToOffscreenScale() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for chart in chartLayers { chart.contentsScale = 1 }
        CATransaction.commit()
        applyChartLayers()
    }

    /// §6.6 rule 4: the plot's x-offset advances continuously between samples and each
    /// plotted point keeps its measured value. Interpolating the *values* would flatten the
    /// single-sample spikes the chart exists to show.
    private func scrollOffset(for plot: CGRect, capacity: Int) -> Double {
        guard let sampledAt else { return 0 }
        let fraction = Interpolation.fraction(now: ContinuousClock().now,
                                              sampledAt: sampledAt, interval: sampleInterval)
        let rect = PlotRect(x: plot.minX, y: plot.minY, width: plot.width, height: plot.height)
        return ChartSeries.sampleWidth(in: rect, capacity: capacity) * fraction
    }
}

// MARK: - Gate 12's pane arm (§5.10; plan sub-step 4.2)

extension SummaryPaneView {
    private static let selfCheckWidth = 1172
    private static let selfCheckHeight = Int(SummaryMetrics.paneHeight)

    /// Renders one fixture offscreen and returns the view (laid out), the backing context,
    /// and a pixel scanner over the result, shared by both of gate 12's fixtures. The bitmap
    /// half is `renderPaneOffscreen` (Views/PaneSelfCheck.swift), whose doc comment says why
    /// the context is part of the return value.
    private static func renderSelfCheck(
        _ frames: SummaryFrames, themeStore: ThemeStore = .shared, mode: DisplayMode = .technical
    ) -> (view: SummaryPaneView, context: CGContext, scan: PixelScan)? {
        let width = selfCheckWidth
        let view = SummaryPaneView(
            frame: NSRect(x: 0, y: 0, width: width, height: selfCheckHeight), themeStore: themeStore
        )
        var model = SummaryModel.project(frames)
        if mode == .simple { model = model.simplified(frames: frames, previous: nil).0 }
        let now = ContinuousClock().now
        // `sampledAt: nil` pins §6.6's scroll offset at 0. With a real instant the paths are
        // built `now - sampledAt` into the sample interval, which is whenever this fixture
        // happened to reach the renderer -- and phase-09's two chart paths reach it at
        // different moments, so the "fixed" fixture drifted a quarter pixel between them.
        view.apply(model, sampledAt: nil, interval: SampleRate.hz10, processSampledAt: now)
        view.setFrameSize(CGSize(width: CGFloat(width), height: view.minimumDocumentHeight(forWidth: CGFloat(width))))
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        view.pinChartsToOffscreenScale()

        guard let (context, scan) = renderPaneOffscreen(view, width: width, height: Int(view.bounds.height))
        else { return nil }
        return (view, context, scan)
    }

    /// Regression for the overlapping captions/headline: check the rendered regions,
    /// both label modes, all health states, and the minimum supported detail width.
    private static func memoryLayoutSelfCheck() -> [PaneAssertion] {
        var results: [PaneAssertion] = []
        let fixture = selfCheckFramesPrivateLive()
        let states: [(MemoryPressureState, CardState, String, String)] = [
            (.comfortable, .live, "macOS has enough memory for current work. High allocation alone is normal.", ""),
            (.warning, .live, "macOS is working harder to make room for current work.", "If your Mac feels slow, close an unused app or browser tab."),
            (.critical, .live, "macOS reports high memory pressure; current work may slow down.", "Closing an unused app or browser tab may help."),
            (.unknown, .live, "macOS did not provide a recognized memory-pressure reading. Allocation alone cannot tell whether memory needs attention.", ""),
            (.warming, .warming, "Waiting for a current memory reading before assessing memory.", ""),
            (.stale, .stalled, "The last reading is no longer current. Its values do not establish current memory health.", "Refresh readings with ⌘R."),
            (.unavailable, .unavailable(reason: "source failure"), String(repeating: "Long source failure reason. ", count: 40), "")
        ]
        for (presetName, _) in Theme.allPresets {
            guard let defaults = MemoryDefaults(suiteName: "com.glowtop.selfcheck.memory") else { continue }
            let store = ThemeStore(defaults: defaults)
            store.select(preset: presetName)
            // 2400 and 2850 are the pane on a 5K and a 6K display (§4.1's wide profile).
            for width in [840, 1172, 1660, 2400, 2850] {
                for mode in [DisplayMode.simple, .technical] {
                    let view = SummaryPaneView(frame: CGRect(x: 0, y: 0, width: width, height: selfCheckHeight), themeStore: store)
                    var base = SummaryModel.project(fixture)
                    if mode == .simple { base = base.simplified(frames: fixture, previous: nil).0 }
                    var valid = true
                    for (pressureState, state, explanation, suggestion) in states {
                        let rows = state == .warming || state.isUnavailable ? [] : (0..<3).map {
                            MemoryProcessModel(pid: Int32($0 + 1),
                                               name: "A very long application helper process name with distinguishing suffix \($0)",
                                               residentText: "12.4 GB", residentBytes: UInt64(3 - $0) * 1024 * 1024 * 1024)
                        }
                        let hasReading = state == .live || state == .stalled
                        let missing = state == .warming ? "Waiting" : "Unavailable"
                        let insight = MemoryInsightsModel(allocatedText: hasReading ? "34.5 GB / 48 GB" : missing,
                            compressedText: hasReading ? "16.1 GB" : missing,
                            reclaimableText: hasReading ? "11.2 GB" : missing, swapText: "Unavailable", suggestion: suggestion,
                            largestProcesses: rows, processState: state, physicalCapacity: base.memoryInsights?.physicalCapacity,
                            allocationHistory: base.memoryInsights?.allocationHistory ?? [], historyEndAt: fixture.capturedAt,
                            allocatedBytes: hasReading ? 345 * 1024 * 1024 * 1024 / 10 : nil,
                            compressedBytes: hasReading ? 161 * 1024 * 1024 * 1024 / 10 : nil)
                        let memory = CardModel(title: "MEMORY", headline: pressureState.label, footer: "",
                            colorToken: "accentMemory", state: state, verdict: Verdict(pressureState.label, .normal,
                            colorToken: pressureState.colorToken), explanation: explanation, details: explanation,
                            pressureHistory: pressureState.isKnown ? [.init(observedAt: fixture.capturedAt, state: pressureState)] : [],
                            pressureHistoryEndAt: fixture.capturedAt)
                        let model = SummaryModel(meters: base.meters, cpuOverview: base.cpuOverview,
                            perCore: base.perCore, processes: base.processes, processRows: base.processRows,
                            memory: memory, memoryMeter: base.memoryMeter, tiles: base.tiles, status: base.status,
                            memoryInsights: insight, coreLayout: base.coreLayout)
                        view.apply(model, sampledAt: nil, interval: SampleRate.hz10, processSampledAt: fixture.capturedAt)
                        view.setFrameSize(CGSize(width: CGFloat(width), height: view.minimumDocumentHeight(forWidth: CGFloat(width))))
                        view.needsLayout = true
                        view.layoutSubtreeIfNeeded()
                        view.updateAccessibility(force: true)
                        let draws = view.memorySummary.allocationDrawCount
                        let capacityDraws = view.memorySummary.capacityDrawCount
                        view.memorySummary.apply(card: memory, insights: insight)
                        valid = valid && view.memorySummary.geometryIsValid() && view.memorySummary.textFits()
                            && view.textFits() && view.processRows?.geometryIsValid() == true
                            && view.memorySummary.allocationDrawCount == draws
                            && view.memorySummary.capacityDrawCount == capacityDraws
                            && view.cardFrames()[3].maxY == view.bounds.height - Metrics.outerPadding
                            && view.metricAccessibility.groups.first?.accessibilityIdentifier() == "Summary.memory"
                        for (index, meter) in view.perCoreMeters.enumerated() {
                            valid = valid && !meter.lit.frame.intersects(view.perCoreCaptions[index].frame)
                                && !meter.lit.frame.intersects(view.textLayers["cpu.headline"]?.frame ?? .zero)
                                && !view.perCoreCaptions[index].frame.intersects(view.cpuPlotRect(view.cardFrames()[1]))
                        }
                        for key in ["cpu", "processes"] + (0..<Metrics.tileCount).map({ "tile.\($0)" }) {
                            let title = view.textLayers["\(key).title"]?.frame ?? .zero
                            let headline = view.textLayers["\(key).headline"]?.frame ?? .zero
                            valid = valid && MemoryCardLayout.disjoint([title, headline])
                            if let index = Self.cardKeys.firstIndex(of: key), index >= 4 {
                                valid = valid && MemoryCardLayout.disjoint([headline, view.tilePlotRect(view.cardFrames()[index])])
                            }
                        }
                        if let directory = ProcessInfo.processInfo.environment["GLOWTOP_SELFCHECK_PNG_SUMMARY_DIRECTORY"],
                           let (context, _) = renderPaneOffscreen(view, width: width, height: Int(view.bounds.height)) {
                            let preset = presetName.replacingOccurrences(of: " ", with: "-")
                            writeSelfCheckPNG(context, to: "\(directory)/state-\(width)-\(mode.rawValue)-\(preset)-\(pressureState.rawValue).png")
                        }
                    }
                    // A growing live rate must reserve its new header height in the same
                    // update, without relying on a later resize or layout pass.
                    var rateTiles = base.tiles
                    let disk = rateTiles[0]
                    rateTiles[0] = CardModel(title: disk.title, headline: "R 999.9 MB/s · W 999.9 MB/s",
                        footer: disk.footer, colorToken: disk.colorToken, state: disk.state,
                        series: disk.series, axis: disk.axis)
                    let growingRate = SummaryModel(meters: base.meters, cpuOverview: base.cpuOverview,
                        perCore: base.perCore, processes: base.processes, processRows: base.processRows,
                        memory: base.memory, memoryMeter: base.memoryMeter, tiles: rateTiles,
                        status: base.status, memoryInsights: base.memoryInsights, coreLayout: base.coreLayout)
                    view.apply(growingRate, sampledAt: nil, interval: SampleRate.hz10,
                               processSampledAt: fixture.capturedAt)
                    view.setFrameSize(CGSize(width: CGFloat(width), height: view.minimumDocumentHeight(forWidth: CGFloat(width))))
                    view.layoutSubtreeIfNeeded()
                    // The same header the view lays out: the Disks tile carries a Details
                    // control since 1.3, which reserves a row of its own at every width.
                    let rateHeader = view.headerLayout("tile.0", in: view.cardFrames()[4],
                                                       hasDetails: Self.tileHasDetails("tile.0"))
                    valid = valid && view.textLayers["tile.0.headline"]?.frame == rateHeader.headline
                        && view.textFits()
                        && MemoryCardLayout.disjoint([rateHeader.title, rateHeader.headline,
                                                       view.tilePlotRect(view.cardFrames()[4])])
                    var routed = false
                    view.onShowMemoryProcesses = { routed = true }
                    view.memorySummary.processesButton.performClick(nil)
                    results.append(PaneAssertion(name: "summary-memory-layout-\(width)-\(mode.rawValue)-\(presetName)",
                        pass: valid && routed && view.memorySummary.processesButton.acceptsFirstResponder,
                        detail: "7 states; long names; chart/glow and bars disjoint; repeated apply skips chart draw; native process action"))
                    view.apply(base, sampledAt: nil, interval: SampleRate.hz10, processSampledAt: fixture.capturedAt)
                    view.setFrameSize(CGSize(width: CGFloat(width), height: view.minimumDocumentHeight(forWidth: CGFloat(width))))
                    view.needsLayout = true
                    view.layoutSubtreeIfNeeded()
                    view.pinChartsToOffscreenScale()
                    if let (context, scan) = renderPaneOffscreen(view, width: width, height: Int(view.bounds.height)) {
                        let plot = view.memorySummary.regions["allocation"] ?? .zero
                        let cardFrame = view.cardFrames()[3]
                        let fraction = Double(fixture.memory.current?.resident ?? 0) / Double(fixture.memory.current?.total ?? 1)
                        let expectedY = plot.minY + 8 + (plot.height - 16) * fraction
                        let region = CGRect(x: plot.minX + plot.width * 0.80, y: expectedY - 2,
                                            width: plot.width * 0.12, height: 4)
                            .offsetBy(dx: cardFrame.minX, dy: cardFrame.minY)
                        let hits = scan.hits(in: region, ofHex: store.theme.accentMemory, tolerance: 24)
                        results.append(PaneAssertion(name: "summary-allocation-physical-scale-\(width)-\(mode.rawValue)-\(presetName)",
                            pass: hits > 0, detail: "20 GB line on fixed 48 GB axis; accent_hits=\(hits)"))
                        if let directory = ProcessInfo.processInfo.environment["GLOWTOP_SELFCHECK_PNG_SUMMARY_DIRECTORY"] {
                            let suffix = presetName == "Neon" ? "" : "-\(presetName.replacingOccurrences(of: " ", with: "-"))"
                            writeSelfCheckPNG(context, to: "\(directory)/summary-\(width)-\(mode.rawValue)\(suffix).png")
                        }
                    }
                }
            }
        }
        return results
    }

    /// Exercise capacity geometry and actual sample gaps in the native renderer, including
    /// an over-capacity payload which must retain numbers without inventing a valid bar.
    private static func memoryCapacitySelfCheck() -> [PaneAssertion] {
        let fixture = selfCheckFramesPrivateLive()
        let base = SummaryModel.project(fixture)
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 808, height: 360))
        host.wantsLayer = true
        let card = MemorySummaryCard(host: host, theme: .neon)
        let gb: UInt64 = 1024 * 1024 * 1024
        let scenarios: [(UInt64?, UInt64?, UInt64?, CardState, Bool)] = [
            (20 * gb, 2 * gb, 48 * gb, .live, true),
            (0, 0, 48 * gb, .live, true),
            (20 * gb, 2 * gb, nil, .live, false),
            (20 * gb, 2 * gb, 0, .live, false),
            (49 * gb, 2 * gb, 48 * gb, .live, false),
            (20 * gb, 21 * gb, 48 * gb, .live, false),
            (20 * gb, 2 * gb, 48 * gb, .stalled, true),
            (nil, nil, 48 * gb, .warming, false),
            (nil, nil, 48 * gb, .unavailable(reason: "read failed"), false)
        ]
        var valid = true
        for (allocated, compressed, total, state, visible) in scenarios {
            let history: [MemoryAllocationPoint] = (0..<60).map { index in
                .init(observedAt: fixture.capturedAt.advanced(by: .seconds(index - 59)),
                      allocatedBytes: (index >= 20 && index <= 24) ? nil : allocated)
            }
            let insight = MemoryInsightsModel(allocatedText: allocated.map(Format.bytes) ?? "Unavailable",
                compressedText: compressed.map(Format.bytes) ?? "Unavailable", reclaimableText: "12.4 GB",
                swapText: "Unavailable", suggestion: "", largestProcesses: base.memoryInsights?.largestProcesses ?? [],
                processState: .live, physicalCapacity: total, allocationHistory: history, historyEndAt: fixture.capturedAt,
                allocatedBytes: allocated, compressedBytes: compressed)
            let model = CardModel(title: "MEMORY", headline: "Memory is comfortable", footer: "",
                colorToken: "accentMemory", state: state, explanation: "", details: "")
            card.apply(card: model, insights: insight)
            card.layout(in: host.bounds, scale: 1)
            let rendered = card.capacityRenderState
            valid = valid && card.geometryIsValid() && card.textFits()
                && rendered.visible == visible
                && rendered.opacity == (state == .stalled ? 0.35 : 1)
            if visible {
                valid = valid && abs(rendered.compressed.maxX - rendered.allocated.maxX) < 0.001
                    && rendered.compressed.width <= rendered.allocated.width
                    && rendered.allocated.width <= (card.regions["capacity"]?.width ?? 0)
                if allocated == 0 { valid = valid && rendered.allocated.width == 0 && rendered.compressed.width == 0 }
            }
        }
        card.apply(card: base.memory, insights: base.memoryInsights)
        card.layout(in: host.bounds, scale: 1)
        let draws = card.allocationDrawCount
        let capacityDraws = card.capacityDrawCount
        let clock = ContinuousClock()
        let start = clock.now
        for _ in 0..<1000 { card.reapplyForSelfCheck() }
        let duration = start.duration(to: clock.now)
        return [PaneAssertion(name: "summary-capacity-zero-invalid-stale-and-gaps", pass: valid,
                              detail: "9 capacity/availability scenarios; unmodified 1Hz observations with missing interval"),
                PaneAssertion(name: "summary-memory-steady-render-cache",
                    pass: draws == card.allocationDrawCount && capacityDraws == card.capacityDrawCount,
                    detail: "1000 identical updates \(duration); zero extra allocation/capacity draws")]
    }

    /// Gate 12, M04: §4.3.2's strip on machines whose tiers are not the classic pair
    /// (§5.1.4). One mark and one caption per core; the marks run left to right in the
    /// layout's own order, fastest tier first, wherever the kernel numbers those cores; each
    /// caption carries the model's letter and the colour its tier calls for.
    private static func coreStripSelfCheck() -> [PaneAssertion] {
        var results: [PaneAssertion] = []
        for machine in SelfCheckMachine.allCases {
            let fixture = selfCheckFrames(machine: machine)
            for mode in [DisplayMode.simple, .technical] {
                var model = SummaryModel.project(fixture)
                if mode == .simple { model = model.simplified(frames: fixture, previous: nil).0 }
                let layout = model.coreLayout
                var valid = layout.order.sorted() == Array(0..<model.perCore.count)
                    && layout.dimmed.count == model.perCore.count
                var notes: [String] = []
                for width in [840, 1172, 1660] {
                    let view = SummaryPaneView(frame: CGRect(x: 0, y: 0, width: width, height: selfCheckHeight))
                    view.apply(model, sampledAt: nil, interval: SampleRate.hz10,
                               processSampledAt: fixture.capturedAt)
                    view.setFrameSize(CGSize(width: CGFloat(width),
                                             height: view.minimumDocumentHeight(forWidth: CGFloat(width))))
                    view.needsLayout = true
                    view.layoutSubtreeIfNeeded()
                    view.applyPerCoreCaptions(model.perCore)

                    let card = view.cardFrames()[1].insetBy(dx: -0.5, dy: -0.5)
                    let captions = view.perCoreCaptions
                    var ok = valid && captions.count == model.perCore.count
                        && view.perCoreMeters.count == model.perCore.count
                    if ok {
                        let rects = captions.map(\.frame)
                        ok = MemoryCardLayout.disjoint(rects)
                            && rects.allSatisfy { $0.width > 0 && $0.height > 0 && card.contains($0) }
                        for (earlier, later) in zip(layout.order, layout.order.dropFirst()) where ok {
                            ok = rects[later].minX >= rects[earlier].maxX
                        }
                        for (index, caption) in captions.enumerated() where ok {
                            let hex = layout.dimmed[index]
                                ? SpecLiteralColor.clusterCaptionE : SpecLiteralColor.clusterCaptionP
                            ok = (caption.string as? String) == model.perCore[index].caption
                                && caption.foregroundColor == Theme.cgColor(hex: hex)
                        }
                    }
                    valid = valid && ok
                    notes.append("\(width)pt:\(ok ? "ok" : "bad")")
                }
                results.append(PaneAssertion(
                    name: "core-strip-\(machine.rawValue)-\(mode.rawValue)", pass: valid,
                    detail: "\(model.perCore.count) cores; order \(layout.order.prefix(3).map { String($0) }.joined(separator: ","))...; "
                        + "captions \(Set(model.perCore.map(\.caption)).sorted().joined()); "
                        + notes.joined(separator: " ")
                ))
            }
        }
        return results
    }

    /// §4.6.7, §4.6.8 and §5.12: the two tiles 1.3 added, and the Details controls the
    /// Disks and Network tiles gained, laid out for three kinds of Mac at three widths in
    /// both display modes. Asserted on the layers, as the strip arm is: every card frame
    /// disjoint from every other, each tile's title, headline and plot disjoint, every
    /// string inside its layer, every Details button inside its own tile, and the words a
    /// fanless Mac or a first second must show.
    private static func detailTilesSelfCheck() -> [PaneAssertion] {
        var results: [PaneAssertion] = []
        let base = selfCheckFramesPrivateLive()

        // The two new charts are drawn, not only laid out: pixels of each tile's accent
        // inside its own plot. A chart layer that exists and is never fed passes every
        // geometry assertion below and fails here.
        if let (view, context, scan) = renderSelfCheck(base.replacing(detail: selfCheckDetailFrames(.desktop))) {
            let cards = view.cardFrames()
            let theme = view.theme
            let memoryPlot = view.tilePlotRect(cards[4 + 6])
            let coolingPlot = view.tilePlotRect(cards[4 + 7])
            // The bitmap `scan` reads belongs to `context`, which must outlive the reads.
            let memoryHits: Int = withExtendedLifetime(context) {
                scan.hits(in: memoryPlot, ofHex: theme.accentGPU, tolerance: 60)
            }
            let coolingHits: Int = withExtendedLifetime(context) {
                scan.hits(in: coolingPlot, ofHex: theme.accentThermal, tolerance: 60)
            }
            results.append(PaneAssertion(
                name: "detail-tiles-chart-pixels", pass: memoryHits > 0 && coolingHits > 0,
                detail: "gpu_memory_hits=\(memoryHits) cooling_hits=\(coolingHits)"
            ))
        } else {
            results.append(PaneAssertion(name: "detail-tiles-chart-pixels", pass: false, detail: "no bitmap"))
        }
        for detail in SelfCheckDetail.allCases {
            let fixture = base.replacing(detail: selfCheckDetailFrames(detail))
            for mode in [DisplayMode.simple, .technical] {
                var model = SummaryModel.project(fixture)
                if mode == .simple { model = model.simplified(frames: fixture, previous: nil).0 }
                guard model.tiles.count == Metrics.tileCount else {
                    results.append(PaneAssertion(name: "detail-tiles-\(detail.rawValue)-\(mode.rawValue)",
                                                 pass: false, detail: "tiles=\(model.tiles.count)"))
                    continue
                }
                let memory = model.tiles[6]
                let cooling = model.tiles[7]
                // One statement per expectation: a single chain of this length is more
                // than the type checker will solve in its time limit.
                var words: [Bool] = []
                switch detail {
                case .desktop:
                    words.append(memory.state == CardState.live)
                    words.append(memory.headline == "38 GB")
                    words.append(memory.footer == "79.2% of 48 GB limit")
                    words.append(!memory.series.isEmpty)
                    words.append(cooling.state == CardState.live)
                    words.append(cooling.headline == "2264 rpm")
                    words.append(cooling.footer == "2 fans · 46.8% of range")
                    words.append(!cooling.series.isEmpty)
                    words.append(model.tiles[0].details.contains("Thunderbolt NVMe Enclosure (external, Thunderbolt)"))
                    words.append(model.tiles[1].details.contains("Ethernet (en0), 10 Gb/s link"))
                    words.append(model.tiles[1].footer.hasPrefix("Ethernet (en0) · 10 Gb/s"))
                case .fanless:
                    words.append(memory.state == CardState.live)
                    words.append(memory.footer == "Limit not reported")
                    words.append(cooling.state.isUnavailable)
                    words.append(cooling.headline == Format.unknown)
                    words.append(cooling.series.isEmpty)
                    words.append(cooling.footer.isEmpty)
                case .waiting:
                    words.append(memory.state == CardState.warming)
                    words.append(memory.headline == "···")
                    words.append(memory.series.isEmpty)
                    words.append(cooling.state == CardState.warming)
                    words.append(cooling.headline == "···")
                    words.append(cooling.series.isEmpty)
                }
                var valid = !words.contains(false)
                var notes: [String] = []
                for width in [840, 1172, 1660] {
                    let view = SummaryPaneView(frame: CGRect(x: 0, y: 0, width: width, height: selfCheckHeight))
                    view.apply(model, sampledAt: nil, interval: SampleRate.hz10,
                               processSampledAt: fixture.capturedAt)
                    view.setFrameSize(CGSize(width: CGFloat(width),
                                             height: view.minimumDocumentHeight(forWidth: CGFloat(width))))
                    view.needsLayout = true
                    view.layoutSubtreeIfNeeded()

                    let frames = view.cardFrames()
                    let pane = view.bounds.insetBy(dx: -0.5, dy: -0.5)
                    let framesInPane = frames.allSatisfy { frame in
                        frame.width > 0 && frame.height > 0 && pane.contains(frame)
                    }
                    var ok = frames.count == 4 + Metrics.tileCount
                    ok = ok && MemoryCardLayout.disjoint(frames)
                    ok = ok && framesInPane
                    ok = ok && view.textFits()
                    ok = ok && tilesLaidOut(view, model: model, frames: frames)
                    valid = valid && ok
                    notes.append("\(width)pt:\(ok ? "ok" : "bad")")
                }
                results.append(PaneAssertion(
                    name: "detail-tiles-\(detail.rawValue)-\(mode.rawValue)", pass: valid,
                    detail: "\(memory.title) \(memory.headline), \(memory.footer); "
                        + "\(cooling.title) \(cooling.headline), \(cooling.footer); "
                        + notes.joined(separator: " ")
                ))
            }
        }
        return results
    }

    /// §4.1's wide profile on the widths a 5K or 6K display gives the pane, with and
    /// without spare height. Asserted on the layers: four tiles a row in two rows, the
    /// gauges card at its cap, every card disjoint and inside the pane, every string inside
    /// its layer, the memory card pinned to the top, and spare height spent on the tile
    /// rows up to the cap with the rest left below them.
    private static func wideLayoutSelfCheck() -> [PaneAssertion] {
        var results: [PaneAssertion] = []
        let fixture = selfCheckFramesPrivateLive().replacing(detail: selfCheckDetailFrames(.desktop))
        let wideRows: [[Int]] = [[0, 1, 3, 6], [2, 5, 7, 4]]
        let rowCount = CGFloat(wideRows.count)
        for mode in [DisplayMode.simple, .technical] {
            var model = SummaryModel.project(fixture)
            if mode == .simple { model = model.simplified(frames: fixture, previous: nil).0 }
            var valid = model.tiles.count == Metrics.tileCount
            var notes: [String] = []
            // 1732 is the narrowest pane in the wide profile; 2400 and 2850 are a 5K and a
            // 6K display's.
            for width in [1732, 2400, 2850] where valid {
                let paneWidth = CGFloat(width)
                let content = paneWidth - Metrics.outerPadding * 2
                var baseHeights: [CGFloat] = []
                for spare in [CGFloat(0), CGFloat(400)] {
                    let view = SummaryPaneView(frame: CGRect(x: 0, y: 0, width: width, height: selfCheckHeight))
                    view.apply(model, sampledAt: nil, interval: SampleRate.hz10,
                               processSampledAt: fixture.capturedAt)
                    let minimum = view.minimumDocumentHeight(forWidth: paneWidth)
                    view.setFrameSize(CGSize(width: paneWidth, height: minimum + spare))
                    view.needsLayout = true
                    view.layoutSubtreeIfNeeded()
                    view.applyPerCoreCaptions(model.perCore)

                    let frames = view.cardFrames()
                    let pane = view.bounds.insetBy(dx: -0.5, dy: -0.5)
                    let framesInPane = frames.allSatisfy { frame in
                        frame.width > 0 && frame.height > 0 && pane.contains(frame)
                    }
                    var ok = Metrics.tileRows(contentWidth: content) == wideRows
                    ok = ok && frames.count == 4 + Metrics.tileCount
                    ok = ok && MemoryCardLayout.disjoint(frames)
                    ok = ok && framesInPane
                    ok = ok && view.textFits()
                    ok = ok && tilesLaidOut(view, model: model, frames: frames)
                    if ok {
                        // Row 1: the gauges card at its cap, and the three cards with their
                        // two gaps spanning the content exactly.
                        let span = frames[0].width + frames[1].width + frames[2].width + Metrics.gap * 2
                        ok = frames[0].width <= Metrics.gaugesMaxWidth + 0.5
                        ok = ok && abs(span - content) < 0.5
                        ok = ok && frames[1].width > frames[2].width
                        // The first instrument stays pinned to the top.
                        let top = view.bounds.height - Metrics.outerPadding
                        ok = ok && abs(frames[3].maxY - top) < 0.5
                    }
                    if ok {
                        // Every tile of a row shares its row's place, height and width.
                        for row in wideRows where ok {
                            let first = frames[4 + row[0]]
                            for index in row where ok {
                                let card = frames[4 + index]
                                ok = abs(card.minY - first.minY) < 0.5
                                ok = ok && abs(card.height - first.height) < 0.5
                                ok = ok && abs(card.width - first.width) < 0.5
                            }
                        }
                    }
                    if ok {
                        // Spare height: each row takes up to the cap, the rest stays below.
                        let growth = min(Metrics.tileRowMaxGrowth, spare / rowCount)
                        let band = spare - growth * rowCount
                        let heights: [CGFloat] = wideRows.map { (row: [Int]) -> CGFloat in frames[4 + row[0]].height }
                        if spare == 0 { baseHeights = heights }
                        ok = baseHeights.count == heights.count
                        for (grown, base) in zip(heights, baseHeights) where ok {
                            ok = abs(grown - (base + growth)) < 0.5
                        }
                        let lowest = frames[4 + wideRows[wideRows.count - 1][0]]
                        ok = ok && abs(lowest.minY - (Metrics.outerPadding + band)) < 0.5
                    }
                    // Twelve renders, to a directory of their own so CI can keep them: a
                    // person can then look at the wide profile without the display.
                    if let directory = ProcessInfo.processInfo.environment["GLOWTOP_SELFCHECK_PNG_WIDE_DIRECTORY"] {
                        view.pinChartsToOffscreenScale()
                        if let (context, _) = renderPaneOffscreen(view, width: width, height: Int(view.bounds.height)) {
                            let name = "wide-\(width)-\(mode.rawValue)-spare\(Int(spare)).png"
                            writeSelfCheckPNG(context, to: "\(directory)/\(name)")
                        }
                    }
                    valid = valid && ok
                    notes.append("\(width)+\(Int(spare)):\(ok ? "ok" : "bad")")
                }
            }
            results.append(PaneAssertion(name: "wide-layout-\(mode.rawValue)", pass: valid,
                                         detail: notes.joined(separator: " ")))
        }
        return results
    }

    /// Each tile's title, headline, plot and footer disjoint and inside its card, the plot
    /// tall enough to read, and a Details control inside its own tile, clear of the text
    /// and the plot, enabled exactly when it has something to show.
    private static func tilesLaidOut(_ view: SummaryPaneView, model: SummaryModel, frames: [CGRect]) -> Bool {
        guard frames.count == 4 + Metrics.tileCount, model.tiles.count == Metrics.tileCount else { return false }
        var ok = true
        for index in 0..<Metrics.tileCount where ok {
            let key = "tile.\(index)"
            let card = frames[4 + index].insetBy(dx: -0.5, dy: -0.5)
            let title = view.textLayers["\(key).title"]?.frame ?? .zero
            let headline = view.textLayers["\(key).headline"]?.frame ?? .zero
            let footer = view.textLayers["\(key).footer"]?.frame ?? .zero
            let plot = view.tilePlotRect(frames[4 + index])
            ok = MemoryCardLayout.disjoint([title, headline, plot, footer])
            ok = ok && card.contains(title) && card.contains(headline)
            ok = ok && card.contains(footer) && card.contains(plot)
            ok = ok && plot.height >= 40
            if let control = view.tileDetails[index] {
                let button = control.button.frame
                let hasText = !model.tiles[index].details.isEmpty
                ok = ok && card.contains(button) && !button.intersects(headline)
                ok = ok && !button.intersects(plot) && !button.intersects(title)
                ok = ok && control.button.isEnabled == hasText
            }
        }
        return ok
    }

    /// §4.3.2's strip across a resize, for each fixture machine: one view laid out at the
    /// default width, then at a 5K and a 6K pane, then back. At every step the marks are
    /// the width the card's current width gives (so they were rebuilt, not stretched or
    /// left behind), they span the card's inner width, the gaps between clusters are the
    /// wide ones and there is one fewer of them than there are clusters, and each caption
    /// sits under its own mark. Ends with §6.5's bound on the texture cache, which is what
    /// a strip rebuilt at many widths would otherwise grow.
    private static func wideStripSelfCheck() -> [PaneAssertion] {
        var results: [PaneAssertion] = []
        for machine in SelfCheckMachine.allCases {
            let fixture = selfCheckFrames(machine: machine)
            let model = SummaryModel.project(fixture)
            let order = model.coreLayout.order
            let runs = CoreStripLayout.runs(order: order, groups: model.coreLayout.groups)
            let view = SummaryPaneView(frame: CGRect(x: 0, y: 0, width: 1172, height: selfCheckHeight))
            view.apply(model, sampledAt: nil, interval: SampleRate.hz10, processSampledAt: fixture.capturedAt)
            var valid = order.sorted() == Array(0..<model.perCore.count)
            var notes: [String] = []
            var widthsSeen: [CGFloat] = []
            for width in [1172, 2400, 2850, 1172] where valid {
                let paneWidth = CGFloat(width)
                view.setFrameSize(CGSize(width: paneWidth, height: view.minimumDocumentHeight(forWidth: paneWidth)))
                view.needsLayout = true
                view.layoutSubtreeIfNeeded()

                let inner = view.cardFrames()[1].insetBy(dx: Metrics.cardPadding, dy: Metrics.cardPadding)
                let expected = CoreStripLayout.make(width: Double(inner.width), groupSizes: runs)
                let cell = CGFloat(expected.cellWidth)
                var ok = view.perCoreMeters.count == order.count
                ok = ok && view.perCoreCaptions.count == order.count
                ok = ok && expected.offsets.count == order.count
                ok = ok && cell >= CGFloat(CoreStripLayout.minimumCellWidth)
                if ok {
                    let marks: [CGRect] = order.map { (core: Int) -> CGRect in view.perCoreMeters[core].unlit.frame }
                    let captions: [CGRect] = order.map { (core: Int) -> CGRect in view.perCoreCaptions[core].frame }
                    for (mark, caption) in zip(marks, captions) where ok {
                        ok = abs(mark.width - cell) < 0.01
                        ok = ok && abs(caption.minX - mark.minX) < 0.01
                        ok = ok && abs(caption.width - mark.width) < 0.01
                    }
                    ok = ok && abs(marks[0].minX - inner.minX) < 0.01
                    ok = ok && abs(marks[marks.count - 1].maxX - inner.maxX) < 0.5
                    var wideGaps = 0
                    for (earlier, later) in zip(marks, marks.dropFirst()) where ok {
                        let gap = later.minX - earlier.maxX
                        ok = gap >= CGFloat(CoreStripLayout.cellGap) - 0.01
                        if gap >= CGFloat(CoreStripLayout.groupGap) - 0.01 { wideGaps += 1 }
                    }
                    // One cluster's spare width goes to the gaps between its marks, so
                    // only a strip of several clusters has wide gaps to count.
                    if runs.count > 1 { ok = ok && wideGaps == runs.count - 1 }
                    widthsSeen.append(cell)
                }
                valid = valid && ok
                let note: String = ok ? String(format: "%.1f", Double(cell)) : "bad"
                notes.append("\(width)pt:\(note)")
            }
            // The resize changed the marks, and coming back restored them.
            if valid, widthsSeen.count == 4 {
                valid = widthsSeen[1] > widthsSeen[0] + 1
                valid = valid && widthsSeen[2] > widthsSeen[1]
                valid = valid && abs(widthsSeen[3] - widthsSeen[0]) < 0.01
            }
            results.append(PaneAssertion(
                name: "wide-strip-\(machine.rawValue)", pass: valid,
                detail: "\(order.count) cores in \(runs.map { String($0) }.joined(separator: "+")); "
                    + notes.joined(separator: " ")
            ))
        }

        // §6.5: more widths than the cache holds, and it never holds more than its limit.
        let theme = Theme.neon
        var peak = 0
        for step in 0..<(MeterLayer.textureCacheLimit * 2) {
            let meter = MeterLayer(geometry: .perCoreStrip(width: 8 + CGFloat(step) * 0.5),
                                   accentHex: theme.accentCPU, theme: theme)
            meter.updateScale(2)
            peak = max(peak, MeterLayer.textureCacheCount)
        }
        results.append(PaneAssertion(
            name: "meter-texture-cache-bounded",
            pass: peak > 0 && peak <= MeterLayer.textureCacheLimit,
            detail: "peak=\(peak) limit=\(MeterLayer.textureCacheLimit)"
        ))
        return results
    }

    /// Renders the whole pane offscreen over §5.10's construction — five providers live with
    /// known values, five not built — and asserts §4.8 against the **pixels**, which is the
    /// part of §5.10 no unit test reaches. Five assertions; the fifth (chart pixels inside
    /// the CPU plot) exists because every check in this project passed while every chart
    /// rendered beneath the card chrome (phase-03's gap record, G1) — §13.7.1's shape.
    ///
    /// A sixth and seventh assertion (3.3) run over a second fixture with all ten providers
    /// live: an absence-only suite passes on a blank render, so proving the right axis and
    /// the four private tiles *appear* needs its own fixture, the same reasoning phase-03
    /// applied one level down when it added assertion 3 for the CPU meter and headline.
    /// An eighth (phase-05, 4.2) re-renders with the FPS overlay on and checks the process card's
    /// title survives.
    static func paneSelfCheck() -> [PaneAssertion] {
        // `context` is never read again below, but the binding must keep its name -- never
        // `_` -- so ARC keeps it (and the bitmap `scan` points into) alive for the rest of
        // this function. See `renderSelfCheck(_:)`'s doc comment.
        guard let (view, context, scan) = renderSelfCheck(selfCheckFrames()) else {
            return [PaneAssertion(name: "render", pass: false, detail: "no bitmap")]
        }

        // Phase-09's parity instrument A: the first fixture's bitmap, dumped **here** -- before
        // assertion 8 turns the FPS overlay on and re-renders into this same context. A dump
        // taken after it carries the overlay inside the CPU plot rect the diff is computed over.
        if let path = ProcessInfo.processInfo.environment["GLOWTOP_SELFCHECK_PNG"] {
            writeSelfCheckPNG(context, to: path)
        }

        let theme = view.theme
        let cards = view.cardFrames()
        var results: [PaneAssertion] = []
        view.updateAccessibility(force: true)
        results += view.metricAccessibility.selfCheck(expectedCards: 4 + Metrics.tileCount)
        results += MetricAccessibility.stateSelfCheck()
        results.append(MetricDetailsButton.keyboardSelfCheck())
        results.append(MetricDetailsButton.focusVisibilitySelfCheck())
        results += MetricDetailsControl.scrollingSelfCheck()
        results += MemoryPressureStrip.selfCheck(theme: theme)
        results += ProcessRowsLayer.selfCheck(theme: theme)
        results += ChartLayer.gapSelfCheck()
        results += initialPaneGeometrySelfCheck()
        results += memoryLayoutSelfCheck()
        results += memoryCapacitySelfCheck()
        results += coreStripSelfCheck()
        results += detailTilesSelfCheck()
        results += wideLayoutSelfCheck()
        results += wideStripSelfCheck()
        results.append(view.memorySummary.details.selfCheck())
        results.append(view.neuralDetails.selfCheck())

        // 1 — §4.8: a not-built tile contains no pixel of its own accent. An Energy tile
        // drawing a yellow trace fails here.
        let tileAccents = [(6, theme.accentEnergy), (7, theme.accentGPU),
                           (8, theme.accentNPU), (9, theme.accentThermal)]
        let tileHits = tileAccents.map { index, accent in
            scan.hits(in: cards[index].insetBy(dx: 2, dy: 2), ofHex: accent, tolerance: 24)
        }
        results.append(PaneAssertion(
            name: "unavailable-tiles", pass: tileHits.allSatisfy { $0 == 0 },
            detail: "accent_hits=\(tileHits.map(String.init).joined(separator: "/"))"
        ))

        // 2 — §4.8: the Clock, Temp and GPU meter columns show nothing above the unlit
        // 4 % opacity. A meter whose `fraction` defaulted to 1.0 fails here.
        let inner0 = cards[0].insetBy(dx: Metrics.cardPadding, dy: Metrics.cardPadding)
        let meterWidth: CGFloat = 22
        let spacing = (inner0.width - meterWidth * 4) / 3
        func meterRect(_ index: Int) -> CGRect {
            CGRect(x: inner0.minX + CGFloat(index) * (meterWidth + spacing),
                   y: inner0.minY + 48, width: meterWidth,
                   height: MeterGeometry.verticalMeter.size.height)
        }
        let meterAccents = [(1, theme.accentClock), (2, theme.accentThermal),
                            (3, theme.accentGPU)]
        let meterHits = meterAccents.map { index, accent in
            scan.hits(in: meterRect(index), ofHex: accent, tolerance: 24)
        }
        results.append(PaneAssertion(
            name: "unavailable-meters", pass: meterHits.allSatisfy { $0 == 0 },
            detail: "accent_hits=\(meterHits.map(String.init).joined(separator: "/"))"
        ))

        // 3 — the live marks are actually there. An absence-only suite passes on an
        // all-black render, which is what makes negative pixel tests worthless alone.
        let cpuMeterHits = scan.hits(in: meterRect(0), ofHex: theme.accentCPU, tolerance: 24)
        let headlineRect = view.textLayers["cpu.headline"]?.frame ?? .zero
        let headlineHits = scan.hits(in: headlineRect, ofHex: theme.accentCPU, tolerance: 24)
        results.append(PaneAssertion(
            name: "cpu-live-marks", pass: cpuMeterHits > 0 && headlineHits > 0,
            detail: "meter_hits=\(cpuMeterHits) headline_hits=\(headlineHits)"
        ))

        // 4 — §4.4: the omitted right axis leaves no textDisabled pixels along the plot's
        // right edge. (The left axis labels sit at the plot's left edge; the footer, whose
        // grey is within a stone's throw of textDisabled, is below the plot.)
        let plot = view.cpuPlotRect(cards[1])
        let rightStrip = CGRect(x: plot.maxX - 22, y: plot.minY, width: 22,
                                height: plot.height)
        let axisHits = scan.hits(in: rightStrip, ofHex: theme.textDisabled, tolerance: 12)
        results.append(PaneAssertion(
            name: "right-axis-omitted", pass: axisHits == 0, detail: "hits=\(axisHits)"
        ))

        // 5 — the chart itself has pixels inside the CPU plot (phase-03's gap record G1's
        // regression catch: charts drawn beneath the chrome leave this at zero).
        let chartHits = scan.hits(in: plot, ofHex: theme.accentCPU, tolerance: 60)
        // Phase-09's parity check A3 needs the same count for the other seven plot rects, each
        // against its own card's accent, so every rect has a before count from the before tree.
        // Diagnostic detail only -- the assertion is still the CPU plot's.
        let tileAccentHexes = [theme.accentDisk, theme.accentNetwork, theme.accentEnergy,
                               theme.accentGPU, theme.accentNPU, theme.accentThermal]
        let tilePlotHits = tileAccentHexes.enumerated().map { index, hex in
            scan.hits(in: view.tilePlotRect(cards[4 + index]), ofHex: hex, tolerance: 60)
        }
        results.append(PaneAssertion(
            name: "cpu-chart-pixels", pass: chartHits > 0,
            detail: "hits=\(chartHits) "
                + "tile_hits=\(tilePlotHits.map(String.init).joined(separator: "/"))"
        ))

        // 6 and 7 (3.3) — the same two rectangles (assertion 4's `rightStrip` and assertion
        // 1's four tile rects), now over the second fixture where all ten providers are
        // live, proving the right axis and the four private tiles *appear* rather than
        // merely proving they can be made to disappear.
        guard let (liveView, liveContext, liveScan) = renderSelfCheck(selfCheckFramesPrivateLive()) else {
            results.append(PaneAssertion(name: "render-private-live", pass: false, detail: "no bitmap"))
            return results
        }
        let liveCards = liveView.cardFrames()
        let livePlot = liveView.cpuPlotRect(liveCards[1])
        let liveRightStrip = CGRect(x: livePlot.maxX - 22, y: livePlot.minY, width: 22,
                                    height: livePlot.height)
        // Tolerance 48, not assertion 4's 12: a 9 pt digit has no fully-opaque interior pixel
        // at this size against `cardBackground`, so every rendered pixel is a partial
        // antialiased blend toward `textDisabled` rather than the solid colour itself.
        // Measured empirically -- 30 finds nothing here, 40 finds the first hits.
        let liveAxisHits = liveScan.hits(in: liveRightStrip, ofHex: theme.textDisabled, tolerance: 48)
        results.append(PaneAssertion(
            name: "right-axis-present", pass: liveAxisHits > 0, detail: "hits=\(liveAxisHits)"
        ))

        let liveTileAccents = [(6, theme.accentEnergy), (7, theme.accentGPU),
                               (8, theme.accentNPU), (9, theme.accentThermal)]
        let liveTileHits = liveTileAccents.map { index, accent in
            liveScan.hits(in: liveCards[index].insetBy(dx: 2, dy: 2), ofHex: accent, tolerance: 24)
        }
        results.append(PaneAssertion(
            name: "private-tiles-live", pass: liveTileHits.allSatisfy { $0 > 0 },
            detail: "accent_hits=\(liveTileHits.map(String.init).joined(separator: "/"))"
        ))

        // 8 (4.2) — the FPS overlay moved off the process card's title line and into the CPU
        // card's plot rect (phase-03's G6 regression: the top-right placement began
        // overlapping "Top CPU processes"'s title once G6 removed the dead band). Turning the
        // overlay on and re-rendering must leave the process card's own title text intact.
        view.showFPSOverlay = true
        view.layer?.render(in: context)
        let processesInner = cards[2].insetBy(dx: Metrics.cardPadding, dy: Metrics.cardPadding)
        let processesTitleRect = CGRect(x: processesInner.minX, y: processesInner.maxY - 17,
                                        width: processesInner.width, height: 17)
        let processesTitleHits = scan.hits(in: processesTitleRect, ofHex: theme.textSecondary, tolerance: 48)
        results.append(PaneAssertion(
            name: "fps-overlay-title-clear", pass: processesTitleHits > 0,
            detail: "hits=\(processesTitleHits)"
        ))

        // Neither context is read again, but both must stay retained (bound to a real name,
        // not `_`) for as long as their scan is used above -- see `renderSelfCheck(_:)`.
        // 9, 10 -- §4.10 (1.2). The Temperature tile's verdict word must reach the pixels, and
        // in the pressure's own colour: a `.serious` fixture paints `warning` in that
        // tile's verdict rect. A verdict that never reached a layer, or one drawn in
        // `textSecondary` whatever the level, fails here.
        if let (hotView, hotContext, hotScan) = renderSelfCheck(
            selfCheckFramesPrivateLive(thermalPressure: .serious), mode: .simple
        ) {
            let hotCards = hotView.cardFrames()
            let inner = hotCards[9].insetBy(dx: Metrics.cardPadding, dy: Metrics.cardPadding)
            let verdictRect = CGRect(x: inner.maxX - 120, y: inner.minY, width: 120, height: 16)
            let warned = hotScan.hits(in: verdictRect, ofHex: hotView.theme.warning, tolerance: 24)
            results.append(PaneAssertion(
                name: "simple-verdict-is-drawn-in-the-pressure-colour",
                pass: warned > 0, detail: "warning_hits=\(warned)"
            ))
            _ = hotContext
        }

        // §4.8 holds in Simple mode too: a tile that is not live carries no verdict, so the
        // four not-built tiles of the base fixture stay free of verdict pixels.
        if let (coldView, coldContext, coldScan) = renderSelfCheck(selfCheckFrames(), mode: .simple) {
            let coldCards = coldView.cardFrames()
            let hits = [6, 7, 8, 9].map { index -> Int in
                let cardInner = coldCards[index].insetBy(dx: Metrics.cardPadding, dy: Metrics.cardPadding)
                let rect = CGRect(x: cardInner.maxX - 120, y: cardInner.minY, width: 120, height: 16)
                return coldScan.hits(in: rect, ofHex: coldView.theme.textSecondary, tolerance: 24)
            }
            results.append(PaneAssertion(
                name: "simple-unavailable-tiles-carry-no-verdict",
                pass: hits.allSatisfy { $0 == 0 },
                detail: "verdict_hits=\(hits.map(String.init).joined(separator: "/"))"
            ))
            _ = coldContext
        }

        _ = context
        _ = liveContext
        if let (simpleView, simpleContext, _) = renderSelfCheck(selfCheckFramesPrivateLive(), mode: .simple) {
            simpleView.updateAccessibility(force: true)
            results += simpleView.metricAccessibility.selfCheck(expectedCards: 4 + Metrics.tileCount).map {
                PaneAssertion(name: "simple-\($0.name)", pass: $0.pass, detail: $0.detail)
            }
            if let path = ProcessInfo.processInfo.environment["GLOWTOP_SELFCHECK_PNG_SIMPLE"] {
                writeSelfCheckPNG(simpleContext, to: path)
            }
            if let path = ProcessInfo.processInfo.environment["GLOWTOP_SELFCHECK_PNG_DETAILS"] {
                simpleView.neuralDetails.exportPNG(to: path)
            }
            if let path = ProcessInfo.processInfo.environment["GLOWTOP_SELFCHECK_PNG_MEMORY_DETAILS"] {
                simpleView.memorySummary.details.exportPNG(to: path)
            }
        }
        return results
    }

    /// 3.2's addition: proves `ThemeStore`'s live switch reaches rendered pixels, not just a
    /// `MeterLayer` constructed with an explicit theme (every other assertion in this file
    /// already gets that for free). Renders against an **isolated** `ThemeStore` backed by
    /// `MemoryDefaults`, so the check never touches the real, persisted `theme.presetName`
    /// the running app reads on its own next launch -- and never hands `cfprefsd` a domain to
    /// write. The previous on-disk scratch suite leaked one empty plist per run under
    /// `~/Library/Preferences/`: the daemon's write-back of the emptied domain landed after
    /// the in-process delete, a race no ordering of `synchronize()` and `removeItem` could win.
    static func themeSwitchSelfCheck() -> PaneAssertion {
        guard let scratchDefaults = MemoryDefaults(suiteName: "com.glowtop.selfcheck.theme") else {
            return PaneAssertion(name: "theme-switch", pass: false, detail: "no scratch defaults")
        }

        let store = ThemeStore(defaults: scratchDefaults)
        store.select(preset: "Classic Green")

        guard let (view, context, scan) = renderSelfCheck(selfCheckFrames(), themeStore: store) else {
            return PaneAssertion(name: "theme-switch", pass: false, detail: "no bitmap")
        }
        let cards = view.cardFrames()
        let inner0 = cards[0].insetBy(dx: Metrics.cardPadding, dy: Metrics.cardPadding)
        let meterWidth: CGFloat = 22
        let cpuMeterRect = CGRect(x: inner0.minX, y: inner0.minY + 30, width: meterWidth,
                                  height: MeterGeometry.verticalMeter.size.height)

        // The CPU meter's lit pixels must read Classic Green's accent and not the shipped
        // default's -- proving the switch reached the rendered pixel, not merely the model.
        // The comparison hex is §7.2's shipped-default `accentCPU` written literally rather
        // than through the preset constant, which this file's "one owner" grep check (3.2's
        // Expected block) bans outside `ThemeStore.swift`.
        let classicGreenHits = scan.hits(in: cpuMeterRect, ofHex: Theme.classicGreen.accentCPU, tolerance: 24)
        let neonHits = scan.hits(in: cpuMeterRect, ofHex: "#39FF14", tolerance: 24)
        _ = context
        return PaneAssertion(
            name: "theme-switch",
            pass: classicGreenHits > 0 && neonHits == 0,
            detail: "switch=classicGreen accent_hits=\(classicGreenHits)/\(neonHits)"
        )
    }
}

/// ponytail: dictionary-backed `UserDefaults` for the theme self-check. Overrides exactly the
/// six methods `ThemeStore` calls, so no read or write ever reaches `cfprefsd` and there is no
/// plist to leak. The suite name only names the fallback domain for a method this does not
/// override -- a fixed, visible one, never the app's own.
private final class MemoryDefaults: UserDefaults {
    private var storage: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { storage[key] }
    override func string(forKey key: String) -> String? { storage[key] as? String }
    override func data(forKey key: String) -> Data? { storage[key] as? Data }
    override func set(_ value: Any?, forKey key: String) { storage[key] = value }
    override func set(_ value: Int, forKey key: String) { storage[key] = value }
    override func removeObject(forKey key: String) { storage[key] = nil }
}
