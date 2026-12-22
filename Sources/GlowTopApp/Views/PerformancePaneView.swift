import AppKit
import GlowTopCore
import QuartzCore

/// §14.10's Performance pane: three stacked full-width cards in §4.2's chrome — the per-core
/// grid, the CPU history chart and the memory history chart.
///
/// Built the way `SummaryPaneView` is built — one `NSView`, every mark a `CALayer`, the
/// view itself draws nothing — and out of the same parts: `CardChrome` for §4.1/§4.2,
/// `MeterLayer.perCoreStrip(width:)` for the grid's cells, `ChartLayer` for both charts.
/// Nothing in this file builds a chart path.
@MainActor
final class PerformancePaneView: NSView {
    // MARK: - §14.10's grid geometry (phase-10 plan, Phase 0)

    enum Grid {
        /// §4.3.2's strip gutter, verbatim. A second gutter width on a second pane is a
        /// §4.1 the document does not have.
        static let gutter: CGFloat = 2
        /// D-07's label is `NN  NN%` — 8 glyphs of SF Mono 9 pt ≈ 43.2 pt; 48 leaves room
        /// so a 3-digit index truncates rather than the common case. The only number in the
        /// grid derived from a font metric, and it is derived from the widest string D-07
        /// can produce.
        static let minCellWidth: CGFloat = 48
        /// §4.3.2: "height 6 pt each" — `MeterGeometry.perCoreStrip(width:)`'s thickness.
        static let cellHeight: CGFloat = 6
        /// SF Mono 9 pt line box, the height Summary's strip gives its captions.
        static let labelHeight: CGFloat = 11
        /// Cell to its label.
        static let labelGap: CGFloat = 2
        /// Between rows inside one cluster block.
        static let rowGap: CGFloat = 6
        /// The block caption, SF Mono 9 pt.
        static let captionHeight: CGFloat = 11
        /// Caption to its first row.
        static let captionGap: CGFloat = 4
        /// Between one tier's block and the next. Larger than `rowGap`, because the gap *is*
        /// the grouping D-06 asks for.
        static let blockGap: CGFloat = 10
        /// §4.2's 24 pt headline band, the height `layoutCardText` gives a headline.
        static let headerHeight: CGFloat = 29
        /// Header band to the first block caption.
        static let headerGap: CGFloat = 8
        /// §4.2's footer, `layoutCardText`'s own value.
        static let footerHeight: CGFloat = 12
        /// Last row's label to the footer.
        static let footerGap: CGFloat = 6

        /// Capped at the largest block's core count so every cell in the grid is one width:
        /// blocks at different cell widths would make a core of one tier at 100 % look
        /// different from a core of another at 100 % by *size* as well as by caption
        /// (§5.1.4). `blockSizes` is one entry per tier, however many tiers the chip has.
        static func cellsPerRow(cardWidth: CGFloat, blockSizes: [Int]) -> Int {
            let inner = cardWidth - CardMetrics.cardPadding * 2
            let fits = max(1, Int((inner + gutter) / (minCellWidth + gutter)))
            return max(1, min(fits, blockSizes.max() ?? 1))
        }

        static func cellWidth(cardWidth: CGFloat, cellsPerRow: Int) -> CGFloat {
            let inner = cardWidth - CardMetrics.cardPadding * 2
            return (inner - CGFloat(cellsPerRow - 1) * gutter) / CGFloat(cellsPerRow)
        }

        static func rows(_ cores: Int, cellsPerRow: Int) -> Int {
            cores == 0 ? 0 : Int((Double(cores) / Double(cellsPerRow)).rounded(.up))
        }

        static func blockHeight(_ cores: Int, cellsPerRow: Int) -> CGFloat {
            let rows = rows(cores, cellsPerRow: cellsPerRow)
            guard rows > 0 else { return 0 }
            return captionHeight + captionGap
                + CGFloat(rows) * (cellHeight + labelGap + labelHeight)
                + CGFloat(rows - 1) * rowGap
        }

        /// 157 pt at 14 cores (10 P + 4 E) at every window width §3.1 allows.
        static func gridHeight(blockSizes: [Int], cardWidth: CGFloat) -> CGFloat {
            let perRow = cellsPerRow(cardWidth: cardWidth, blockSizes: blockSizes)
            let drawn = blockSizes.filter { $0 > 0 }
            var blocks: CGFloat = 0
            for size in drawn { blocks += blockHeight(size, cellsPerRow: perRow) }
            blocks += CGFloat(max(0, drawn.count - 1)) * blockGap
            return CardMetrics.cardPadding + headerHeight + headerGap
                + blocks
                + footerGap + footerHeight + CardMetrics.cardPadding
        }
    }

    // MARK: - State

    /// Defaults to `.shared`; gate 12's self-check renders against an isolated store.
    private var themeStore: ThemeStore = .shared
    private var theme: Theme { themeStore.theme }
    private var model: PerformanceModel?
    private var sampledAt: ContinuousClock.Instant?
    private var sampleInterval: Duration = SampleRate.hz10

    /// §6.8 and §6.2. Both stop the display link; neither stops the store from this view.
    var isPaused = false { didSet { updateLinkState() } }
    var isOccluded = false { didSet { updateLinkState() } }

    var onKey: ((KeyAction) -> Void)?
    enum KeyAction { case pause, forceSample }

    // MARK: - Layers

    /// §14.10's three cards, in order: grid, CPU history, memory history.
    private var cardLayers: [CALayer] = []
    private var textLayers: [String: CATextLayer] = [:]
    /// The charts, one `ChartLayer` per plot rect: CPU history, then memory history.
    /// Constructed with their series and colours as parameters (RENDER-05); this pane
    /// builds no path of its own.
    private var chartLayers: [ChartLayer] = []
    private var lastPlottedSignature: Int = 0
    private var lastScrollStep: Int = -1
    private lazy var metricAccessibility = MetricAccessibility(host: self, namespace: "Performance")
    private lazy var memoryDetails = MetricDetailsControl(host: self, label: "Memory")
    private let memoryPressureStrip = MemoryPressureStrip()
    private var memoryLegendSwatches: [CAShapeLayer] = []
    /// Updated by layout when core rows wrap at a different document width.
    var minimumDocumentHeightConstraint: NSLayoutConstraint?
    static let minimumCPUHeight: CGFloat = 180
    static let minimumMemoryHeight: CGFloat = 240

    // MARK: - §6.2's link and §6.7's counter

    private var link: CADisplayLink?
    private let counter = FrameRateCounter()
    private let logFPS = ProcessInfo.processInfo.environment["GLOWTOP_LOG_FPS"] != nil

    /// The grid: one `MeterLayer` per logical core, one label per cell, one caption per
    /// cluster block. Rebuilt when the core count or the cell width changes — a
    /// `MeterLayer` is constructed with its width.
    private var perCoreMeters: [MeterLayer] = []
    private var cellLabels: [CATextLayer] = []
    private var blockCaptions: [CATextLayer] = []
    private var builtCoreCount = 0
    /// One list of kernel indices per drawn block, in display order (§5.1.4), and whether
    /// each block's caption is the dimmer one.
    private var builtBlocks: [[Int]] = []
    private var builtBlockDimming: [Bool] = []
    private var builtCellWidth: CGFloat = 0

    /// Phase 0's grid-card height: 157 pt until the first sample says how many cores there
    /// are, then `Grid.gridHeight` from the model's own counts.
    private var gridHeight: CGFloat = 157

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = Theme.cgColor(hex: theme.background)
        buildStaticLayers()
        layer?.addSublayer(memoryPressureStrip)
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleThemeDidChange(_:)),
            name: ThemeStore.didChange, object: nil
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    /// Gate 12's self-check entry point: renders against `themeStore` instead of `.shared`.
    convenience init(frame frameRect: NSRect, themeStore: ThemeStore) {
        self.init(frame: frameRect)
        self.themeStore = themeStore
        applyThemeChange()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Data

    func apply(_ model: PerformanceModel, sampledAt: ContinuousClock.Instant?, interval: Duration) {
        self.model = model
        self.sampledAt = sampledAt
        self.sampleInterval = interval

        if ensureGrid(for: model) {
            needsLayout = true
        }
        applyGrid(model, interval: interval)
        applyText(model)
        memoryDetails.update(model.memory.details)
        memoryPressureStrip.apply(model.memory.pressureHistory,
                                  endingAt: model.memory.pressureHistoryEndAt, theme: theme)
        updateAccessibility()

        // A chart redraws when a plotted value changed, not on every tick.
        let signature = plotSignature(model)
        if signature != lastPlottedSignature {
            lastPlottedSignature = signature
            applyChartLayers()
        }
    }

    private func plotSignature(_ model: PerformanceModel) -> Int {
        var hasher = Hasher()
        hasher.combine(model.cpuSeries.first?.values.last)
        hasher.combine(model.cpuSeries.last?.values.last)
        hasher.combine(model.memory.series.first?.values.last)
        for point in model.memory.pressureHistory {
            hasher.combine(point.observedAt)
            hasher.combine(point.colorToken)
        }
        return hasher.finalize()
    }

    /// §4.8 through `CardChrome.applyCardText`, the same routine Summary's cards go through.
    /// The CPU history card has no headline (Phase 0's discretion table): its layer is passed
    /// as `nil` so the total CPU % is printed once, on the grid card.
    private func applyText(_ model: PerformanceModel) {
        // §4.10: titles are the model's. `setText` writes only on change.
        for (key, title) in zip(["grid", "cpu", "memory"], model.titles) {
            CardChrome.setText(textLayers["\(key).title"], title, token: "textSecondary", theme: theme)
        }
        let grid = CardModel(
            title: "PER-CORE UTILIZATION", headline: model.cpuHeadline, footer: "",
            colorToken: "accentCPU", state: model.cpuState, series: [], axis: nil, rightAxis: nil
        )
        CardChrome.applyCardText(
            grid, headline: textLayers["grid.headline"], footer: textLayers["grid.footer"],
            unavailable: textLayers["grid.unavailable"], theme: theme
        )
        let cpu = CardModel(
            title: "CPU HISTORY", headline: "", footer: model.cpuFooter,
            colorToken: "accentCPU", state: model.cpuState, series: model.cpuSeries,
            axis: .percent, rightAxis: nil
        )
        CardChrome.applyCardText(
            cpu, headline: nil, footer: textLayers["cpu.footer"],
            unavailable: textLayers["cpu.unavailable"], theme: theme
        )
        CardChrome.applyCardText(
            model.memory, headline: textLayers["memory.headline"],
            footer: textLayers["memory.footer"], unavailable: textLayers["memory.unavailable"],
            theme: theme, headlineToken: model.memory.verdict?.colorToken
        )
    }

    // MARK: - The per-core grid (§14.10, D-05..D-07)

    private var gridCardWidth: CGFloat { contentWidth }

    /// The model's blocks reduced to what this grid can draw: indices it has a cell for,
    /// and no empty block.
    private static func drawableBlocks(_ model: PerformanceModel) -> (cores: [[Int]], dimming: [Bool]) {
        let count = model.perCore.count
        var cores: [[Int]] = []
        var dimming: [Bool] = []
        for block in model.coreLayout.blocks {
            let valid = block.cores.filter { $0 >= 0 && $0 < count }
            guard !valid.isEmpty else { continue }
            cores.append(valid)
            dimming.append(block.isDimmed)
        }
        return (cores, dimming)
    }

    /// Rebuilds the grid's layers when the core count, the tier blocks or the cell width
    /// changed. Returns `true` when it did.
    @discardableResult
    private func ensureGrid(for model: PerformanceModel) -> Bool {
        let count = model.perCore.count
        let blocks = Self.drawableBlocks(model)
        let sizes = blocks.cores.map(\.count)
        guard CardMetrics.finite(bounds),
              gridCardWidth >= CardMetrics.cardPadding * 2 + Grid.minCellWidth,
              count > 0 else { return false }

        let perRow = Grid.cellsPerRow(cardWidth: gridCardWidth, blockSizes: sizes)
        let width = Grid.cellWidth(cardWidth: gridCardWidth, cellsPerRow: perRow)
        let height = Grid.gridHeight(blockSizes: sizes, cardWidth: gridCardWidth)
        let changed = count != builtCoreCount || blocks.cores != builtBlocks
            || blocks.dimming != builtBlockDimming
            || abs(width - builtCellWidth) > 0.01 || height != gridHeight
        guard changed else { return false }

        gridHeight = height
        buildGrid(coreCount: count, blocks: blocks.cores, dimming: blocks.dimming, cellWidth: width)
        return true
    }

    private func buildGrid(coreCount: Int, blocks: [[Int]], dimming: [Bool], cellWidth: CGFloat) {
        for meter in perCoreMeters {
            meter.unlit.removeFromSuperlayer()
            meter.lit.removeFromSuperlayer()
        }
        for label in cellLabels { label.removeFromSuperlayer() }
        for caption in blockCaptions { caption.removeFromSuperlayer() }
        perCoreMeters = []
        cellLabels = []
        blockCaptions = []
        builtCoreCount = coreCount
        builtBlocks = blocks
        builtBlockDimming = dimming
        builtCellWidth = cellWidth
        guard let root = layer, coreCount > 0 else { return }

        let scale = window?.backingScaleFactor ?? 2
        for _ in 0..<coreCount {
            let meter = MeterLayer(geometry: .perCoreStrip(width: cellWidth),
                                   accentHex: theme.accentCPU, theme: theme)
            meter.addTo(root)
            meter.updateScale(scale)
            perCoreMeters.append(meter)

            let label = Self.monoLabel(hex: theme.textTertiary, scale: scale)
            root.addSublayer(label)
            cellLabels.append(label)
        }

        // §4.3.2's cluster caption colours: literals with no §7.2 token, so they stay
        // call-site constants naming their section (`SpecLiteralColor`). One caption per
        // block; the slowest tier of a multi-tier chip takes the dimmer of the two.
        for isDimmed in dimming {
            let hex = isDimmed ? SpecLiteralColor.clusterCaptionE : SpecLiteralColor.clusterCaptionP
            let caption = Self.monoLabel(hex: hex, scale: scale)
            root.addSublayer(caption)
            blockCaptions.append(caption)
        }
    }

    /// SF Mono 9 pt, left-aligned, no `contents` crossfade — Summary's per-core caption.
    private static func monoLabel(hex: String, scale: CGFloat) -> CATextLayer {
        let label = CATextLayer()
        label.font = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
        label.fontSize = 9
        label.alignmentMode = .left
        label.truncationMode = .end
        label.foregroundColor = Theme.cgColor(hex: hex)
        label.contentsScale = scale
        label.actions = ["contents": NSNull()]
        return label
    }

    /// Per cell: §4.8's warming and unavailable are `fraction == nil`, which `MeterLayer`
    /// already renders as unlit — this pane adds no second treatment. Per label: the logical
    /// core index and §4.9's percentage, through `Format` (D-07).
    private func applyGrid(_ model: PerformanceModel, interval: Duration) {
        for (index, core) in model.perCore.enumerated() where index < perCoreMeters.count {
            perCoreMeters[index].set(fraction: core.fraction, state: core.state, over: interval)
            let text = if core.state == .live || core.state == .stalled, let value = core.fraction {
                String(format: "%2d  %@", index, Format.percent(fraction: value))
            } else {
                String(format: "%2d  %@", index, Format.unknown)
            }
            CardChrome.setText(cellLabels[index], text, theme: theme)
        }

        // The words and the counts come from the model, never from index order (§5.1.4).
        // The captions were built from the same blocks, so the two lists line up.
        let drawn = model.coreLayout.blocks.filter { block in
            block.cores.contains { $0 >= 0 && $0 < model.perCore.count }
        }
        for (position, block) in drawn.enumerated() where position < blockCaptions.count {
            CardChrome.setText(blockCaptions[position], block.caption, theme: theme)
        }
    }

    /// Bottom-left origin, laid out top-down from `inner.maxY`: the header band, then each
    /// tier's block (caption, then rows) with `blockGap` between blocks. A cell's
    /// `layout(origin:)` takes the bottom-left of its unlit body; its label sits `labelGap`
    /// below. A block lists kernel indices, which need not be contiguous or ascending.
    private func layoutGrid(in cardFrame: CGRect, scale: CGFloat) {
        guard !perCoreMeters.isEmpty else { return }
        let inner = cardFrame.insetBy(dx: CardMetrics.cardPadding, dy: CardMetrics.cardPadding)
        let perRow = Grid.cellsPerRow(cardWidth: cardFrame.width, blockSizes: builtBlocks.map(\.count))
        let cellWidth = builtCellWidth

        var y = inner.maxY - Grid.headerHeight - Grid.headerGap
        var drawnBlocks = 0
        for (block, cores) in builtBlocks.enumerated() where block < blockCaptions.count {
            let caption = blockCaptions[block]
            caption.contentsScale = scale
            guard !cores.isEmpty else {
                caption.frame = .zero
                continue
            }
            if drawnBlocks > 0 { y -= Grid.blockGap }
            drawnBlocks += 1
            caption.frame = CGRect(x: inner.minX, y: y - Grid.captionHeight,
                                   width: inner.width, height: Grid.captionHeight)
            y -= Grid.captionHeight + Grid.captionGap

            let rows = Grid.rows(cores.count, cellsPerRow: perRow)
            for row in 0..<rows {
                let cellBottom = y - Grid.cellHeight
                for column in 0..<perRow {
                    let position = row * perRow + column
                    guard position < cores.count else { break }
                    let index = cores[position]
                    guard index < perCoreMeters.count, index < cellLabels.count else { continue }
                    let x = inner.minX + CGFloat(column) * (cellWidth + Grid.gutter)
                    perCoreMeters[index].updateScale(scale)
                    perCoreMeters[index].layout(origin: CGPoint(x: x, y: cellBottom))
                    let label = cellLabels[index]
                    label.contentsScale = scale
                    label.frame = CGRect(x: x, y: cellBottom - Grid.labelGap - Grid.labelHeight,
                                         width: cellWidth, height: Grid.labelHeight)
                }
                y = cellBottom - Grid.labelGap - Grid.labelHeight
                if row < rows - 1 { y -= Grid.rowGap }
            }
        }
    }

    // MARK: - Theme

    @objc private func handleThemeDidChange(_ notification: Notification) {
        guard notification.object as AnyObject? === themeStore else { return }
        applyThemeChange()
    }

    private static let cardKeys = ["grid", "cpu", "memory"]

    /// §7.3's live-apply: every built layer's colour re-derived from the new theme. The shared
    /// texture cache is cleared **before** any meter reads it again, or a meter reads back
    /// its own stale image under the new key (`SummaryPaneView.applyThemeChange`'s order).
    private func applyThemeChange() {
        MeterLayer.invalidateTextureCache()
        for meter in perCoreMeters {
            meter.updateTheme(accentHex: theme.accentCPU, theme: theme)
        }

        layer?.backgroundColor = Theme.cgColor(hex: theme.background)
        for chrome in cardLayers {
            chrome.backgroundColor = Theme.cgColor(hex: theme.cardBackground)
            chrome.borderColor = Theme.cgColor(hex: theme.cardBorder)
        }
        let titleColor = Theme.cgColor(hex: theme.textSecondary)
        for key in Self.cardKeys {
            textLayers["\(key).title"]?.foregroundColor = titleColor
        }
        let labelColor = Theme.cgColor(hex: theme.textTertiary)
        for label in cellLabels { label.foregroundColor = labelColor }
        let disabledColor = Theme.cgColor(hex: theme.textDisabled)
        for value in CardMetrics.percentGridlines {
            textLayers["cpu.axis.\(Int(value))"]?.foregroundColor = disabledColor
        }
        if let model {
            applyText(model)
        }
        for chart in chartLayers { chart.applyTheme(theme, colors: themeStore.colors) }
        applyMemoryLegendTheme()
    }

    // MARK: - Static layer construction

    private func buildStaticLayers() {
        guard let root = layer else { return }

        // §14.10's table: title, headline, footer per card. `accent` is a §7.2 token name.
        let cards: [(key: String, accent: String, title: String)] = [
            ("grid", "accentCPU", "PER-CORE UTILIZATION"),
            ("cpu", "accentCPU", "CPU HISTORY"),
            ("memory", "accentMemory", "MEMORY HISTORY"),
        ]

        // Sublayer order is z-order (gate 12's `render(in:)` honours only that): chrome
        // first, then everything drawn on it.
        for _ in cards {
            let chrome = CardChrome.makeCardLayer(theme: theme)
            root.addSublayer(chrome)
            cardLayers.append(chrome)
        }

        // §6.5: the charts, one container per plot rect, above the chrome and below the
        // marks (phase-03's G1: a chart beneath its chrome is composited away). §4.4 and
        // §4.5 both plot 600.
        let cpuChart = ChartLayer(capacity: 600)
        cpuChart.applyTheme(theme, colors: themeStore.colors)
        root.addSublayer(cpuChart)
        chartLayers.append(cpuChart)
        let memoryChart = ChartLayer(capacity: 600)
        memoryChart.applyTheme(theme, colors: themeStore.colors)
        root.addSublayer(memoryChart)
        chartLayers.append(memoryChart)

        for card in cards {
            addText("\(card.key).title", card.title, size: 11, weight: .semibold,
                    token: "textSecondary", alignment: .left, tracking: 0.66)
            // The CPU history card's headline layer exists for §4.2's uniform chrome and
            // stays `""` — the total CPU % is printed once, on the grid card.
            addText("\(card.key).headline", card.key == "cpu" ? "" : "···", size: 24,
                    weight: .medium, token: card.accent, alignment: .right,
                    monospacedDigits: true)
            addText("\(card.key).footer", "", size: 10, weight: .regular,
                    token: "textTertiary", alignment: .left)
            addText("\(card.key).unavailable", "", size: 11, weight: .regular,
                    token: "textDisabled", alignment: .center)
        }
        addText("memory.pressureLabel", "Pressure · last 60 seconds", size: 11, weight: .medium,
                token: "textSecondary", alignment: .left)
        for (index, label) in ["Wired", "Active", "Compressed", "Reclaimable", "Swap (dashed)"].enumerated() {
            addText("memory.legend.\(index)", label, size: 11, weight: .regular,
                    token: "textSecondary", alignment: .left)
            let swatch = CAShapeLayer()
            swatch.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull()]
            root.addSublayer(swatch)
            memoryLegendSwatches.append(swatch)
        }
        applyMemoryLegendTheme()

        // §4.4's left axis labels. No right-hand axis exists on this pane (§14.10): there is
        // no temperature series for one to belong to, so none is created, blank or hidden.
        for value in CardMetrics.percentGridlines {
            addText("cpu.axis.\(Int(value))", "\(Int(value))", size: 9, weight: .regular,
                    token: "textDisabled", alignment: .right)
        }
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

    // MARK: - Layout

    private var contentWidth: CGFloat { bounds.width - CardMetrics.outerPadding * 2 }
    private var canLayoutCards: Bool {
        CardMetrics.canLayout(bounds, cards: cardFrames(), minimumInnerWidth: Grid.minCellWidth)
    }

    private let logGeometry = ProcessInfo.processInfo.environment["GLOWTOP_LOG_GEOM"] != nil

    override func layout() {
        super.layout()
        guard CardMetrics.finite(bounds), bounds.width > 0, bounds.height > 0 else { return }
        if let model, ensureGrid(for: model) { applyGrid(model, interval: sampleInterval) }
        let minimum = minimumDocumentHeight(forWidth: bounds.width)
        if minimumDocumentHeightConstraint?.constant != minimum {
            minimumDocumentHeightConstraint?.constant = minimum
        }
        guard canLayoutCards else { return }
        layoutCards()
        updateAccessibility()
        // `GLOWTOP_LOG_GEOM`, Summary's own hook: the grid's arithmetic as laid out, so a
        // record can quote `cellsPerRow` / `cellWidth` at a width rather than eyeball them.
        if logGeometry, bounds.width > 1, builtCoreCount > 0 {
            let sizes = builtBlocks.map(\.count)
            let perRow = Grid.cellsPerRow(cardWidth: gridCardWidth, blockSizes: sizes)
            // `cores=10/4` on the first reference machine: one number per tier block.
            let split = sizes.map { String($0) }.joined(separator: "/")
            print(String(format: "perf grid bounds=%.1fx%.1f cores=", bounds.width, bounds.height) + split
                + String(format: " cellsPerRow=%d cellWidth=%.1f gridHeight=%.1f history=%.1f",
                         perRow, builtCellWidth, gridHeight, cardFrames()[1].height))
            fflush(stdout)
        }
    }

    /// A window dragged from a 2× panel to a 1× external otherwise keeps 2× text (soft) and
    /// 2× textures (half size).
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        MeterLayer.invalidateTextureCache()
        needsLayout = true
    }

    /// A short viewport scrolls instead of compressing labels into chart marks.
    func minimumDocumentHeight(forWidth width: CGFloat) -> CGFloat {
        let cardWidth = max(CardMetrics.cardPadding * 2 + Grid.minCellWidth,
                            width - CardMetrics.outerPadding * 2)
        let height: CGFloat
        if let model, !model.perCore.isEmpty {
            height = Grid.gridHeight(blockSizes: Self.drawableBlocks(model).cores.map(\.count),
                                     cardWidth: cardWidth)
        } else {
            height = gridHeight
        }
        return height + Self.minimumCPUHeight + Self.minimumMemoryHeight
            + CardMetrics.gap * 2 + CardMetrics.outerPadding * 2
    }

    /// The grid keeps its measured height. Each history receives half of the height
    /// remaining after its own legible minimum has been reserved.
    func cardFrames() -> [CGRect] {
        let content = contentWidth
        let extra = max(0, bounds.height - minimumDocumentHeight(forWidth: bounds.width)) / 2
        let cpuHeight = Self.minimumCPUHeight + extra
        let memoryHeight = Self.minimumMemoryHeight + extra
        let x0 = CardMetrics.outerPadding
        let memoryY = CardMetrics.outerPadding
        let cpuY = memoryY + memoryHeight + CardMetrics.gap
        let gridY = cpuY + cpuHeight + CardMetrics.gap
        return [
            CGRect(x: x0, y: gridY, width: content, height: gridHeight),
            CGRect(x: x0, y: cpuY, width: content, height: cpuHeight),
            CGRect(x: x0, y: memoryY, width: content, height: memoryHeight),
        ]
    }

    private func layoutCards() {
        guard canLayoutCards else { return }
        let frames = cardFrames()
        let scale = window?.backingScaleFactor ?? 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, frame) in frames.enumerated() where index < cardLayers.count {
            cardLayers[index].frame = frame
        }
        for (index, key) in Self.cardKeys.enumerated() where index < frames.count {
            layoutCardText(key, in: frames[index], scale: scale)
        }
        layoutGrid(in: frames[0], scale: scale)

        // Each container is framed to its plot rect, in the pane's own bottom-left space.
        // No conversion: the view is unflipped and a layer's `geometryFlipped` is false.
        // `contentsScale` before `frame`, so the layer never rasterizes at the wrong scale.
        let plots = [cpuPlotRect(frames[1]), memoryPlotRect(frames[2])]
        for (chart, plot) in zip(chartLayers, plots) {
            chart.contentsScale = scale
            chart.frame = plot
        }
        layoutAxisLabels(in: frames[1], scale: scale)
        let memory = memoryLayout(frames[2])
        memoryDetails.button.frame = memory.details
        memoryPressureStrip.frame = memory.pressureStrip
        textLayers["memory.pressureLabel"]?.contentsScale = scale
        textLayers["memory.pressureLabel"]?.frame = memory.pressureLabel
        layoutMemoryLegend(in: memory.legend, scale: scale)
        if let model {
            memoryPressureStrip.apply(model.memory.pressureHistory,
                                      endingAt: model.memory.pressureHistoryEndAt, theme: theme)
        }
        CATransaction.commit()

        // The paths are built in each container's own space, so a new frame is a new path.
        applyChartLayers()
    }

    /// §14.10's card 2: no headline, so the plot's top is 18 pt under the inner edge (the
    /// title line); the footer takes 16 pt at the bottom.
    func cpuPlotRect(_ cardFrame: CGRect) -> CGRect {
        let inner = cardFrame.insetBy(dx: CardMetrics.cardPadding, dy: CardMetrics.cardPadding)
        // 26, not Phase 0's 18: the `100` label sits 11 pt above the plot's top edge and at
        // 18 it overlapped the 13 pt title band (seen in 4.2's first screenshot).
        let top = inner.maxY - 26
        let bottom = inner.minY + 16
        return CGRect(x: inner.minX, y: bottom, width: inner.width,
                      height: max(top - bottom, 0))
    }

    private func memoryLayout(_ cardFrame: CGRect) -> MemoryCardLayout.History {
        MemoryCardLayout.History(inner: cardFrame.insetBy(dx: CardMetrics.cardPadding,
                                                        dy: CardMetrics.cardPadding))
    }

    func memoryPlotRect(_ cardFrame: CGRect) -> CGRect { memoryLayout(cardFrame).plot }

    private func applyMemoryLegendTheme() {
        let tokens = ["accentMemory", "accentMemory", SummaryModel.memoryCompressedToken,
                      SummaryModel.memoryCachedToken, "textSecondary"]
        let opacity: [Float] = [0.9, 0.6, 0.55, 0.4, 1]
        for (index, swatch) in memoryLegendSwatches.enumerated() {
            let color = themeStore.colors.color(hex: Theme.hex(for: tokens[index], theme: theme))
            swatch.fillColor = index == 4 ? nil : color
            swatch.strokeColor = index == 4 ? color : nil
            swatch.opacity = opacity[index]
            swatch.lineWidth = 1
            swatch.lineDashPattern = index == 4 ? [3, 2] : nil
            textLayers["memory.legend.\(index)"]?.foregroundColor = theme.cgColor("textSecondary")
        }
        textLayers["memory.pressureLabel"]?.foregroundColor = theme.cgColor("textSecondary")
    }

    private func layoutMemoryLegend(in rect: CGRect, scale: CGFloat) {
        let cellWidth = rect.width / 5
        for index in memoryLegendSwatches.indices {
            let x = rect.minX + CGFloat(index) * cellWidth
            let swatch = memoryLegendSwatches[index]
            swatch.contentsScale = scale
            swatch.frame = CGRect(x: x, y: rect.minY + 3, width: 14, height: 8)
            if index == 4 {
                let path = CGMutablePath()
                path.move(to: CGPoint(x: 0, y: 4))
                path.addLine(to: CGPoint(x: 14, y: 4))
                swatch.path = path
            } else {
                swatch.path = CGPath(rect: CGRect(x: 0, y: 0, width: 14, height: 8), transform: nil)
            }
            textLayers["memory.legend.\(index)"]?.contentsScale = scale
            textLayers["memory.legend.\(index)"]?.frame = CGRect(
                x: x + 20, y: rect.minY, width: max(0, cellWidth - 28), height: rect.height
            )
        }
    }

    private func layoutAxisLabels(in cardFrame: CGRect, scale: CGFloat) {
        let plot = cpuPlotRect(cardFrame)
        guard plot.height > 1 else { return }
        for value in CardMetrics.percentGridlines {
            guard let label = textLayers["cpu.axis.\(Int(value))"] else { continue }
            label.contentsScale = scale
            let y = plot.minY + plot.height * ChartAxis.percent.normalise(value)
            label.frame = CGRect(x: plot.minX, y: y + 1, width: 22, height: 11)
        }
    }

    // MARK: - Charts

    /// §6.5: the charts as parameters to their `ChartLayer`s at the current scroll offset.
    /// One transaction, actions disabled. Called when a plotted value changed (`apply(_:)`),
    /// when the scroll crossed a backing pixel (`tick()`), and on layout. §6.7's second
    /// number is counted here, where new pixels are actually produced.
    private func applyChartLayers() {
        guard let model, chartLayers.count == 2, canLayoutCards else { return }
        counter.countDraw()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let cpu = chartLayers[0]
        cpu.apply(series: model.cpuSeries, gridlines: CardMetrics.percentGridlines,
                  axis: .percent, scrollOffset: scrollOffset(for: cpu.bounds, capacity: 600))

        // §4.5's timeline, argument for argument Summary's call: the four layers arrive
        // already cumulative from `projectMemory`, swap is the unstacked fifth descriptor,
        // and without an axis nothing is drawn — an empty series is that, in parameters.
        let memory = chartLayers[1]
        memory.apply(series: model.memory.axis == nil ? [] : model.memory.series,
                     gridlines: [], axis: model.memory.axis ?? .percent,
                     scrollOffset: scrollOffset(for: memory.bounds, capacity: 600))
        CATransaction.commit()
    }

    /// Gate 12 renders into a 1× context; a layer rasterized at one scale and captured at
    /// another reads as a quarter-pixel phase difference along every stroke (phase-09). The
    /// charts are pinned to the context's own scale here, for the offscreen check only.
    func pinChartsToOffscreenScale() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for chart in chartLayers { chart.contentsScale = 1 }
        CATransaction.commit()
        applyChartLayers()
    }

    /// §6.6 rule 4: the plot's x-offset advances continuously between samples and each
    /// plotted point keeps its measured value. `sampledAt == nil` pins the offset at 0 —
    /// gate 12's fixed fixture must not read the wall clock.
    private func scrollOffset(for plot: CGRect, capacity: Int) -> Double {
        guard let sampledAt else { return 0 }
        let fraction = Interpolation.fraction(now: ContinuousClock().now,
                                              sampledAt: sampledAt, interval: sampleInterval)
        let rect = PlotRect(x: plot.minX, y: plot.minY, width: plot.width, height: plot.height)
        return ChartSeries.sampleWidth(in: rect, capacity: capacity) * fraction
    }

    private var plotWidth: Double {
        Double(contentWidth - CardMetrics.cardPadding * 2)
    }

    /// §4.2's placements: title top-leading, headline top-trailing (29 pt band), footer
    /// bottom-leading, the unavailable line centred.
    private func layoutCardText(_ key: String, in frame: CGRect, scale: CGFloat) {
        let inner = frame.insetBy(dx: CardMetrics.cardPadding, dy: CardMetrics.cardPadding)
        if key == "memory" {
            let layout = memoryLayout(frame)
            for (suffix, rect) in [("title", layout.title), ("headline", layout.headline),
                                   ("footer", layout.footer)] {
                textLayers["memory.\(suffix)"]?.contentsScale = scale
                textLayers["memory.\(suffix)"]?.frame = rect
            }
            textLayers["memory.headline"]?.font = NSFont.systemFont(ofSize: 20, weight: .medium)
            textLayers["memory.headline"]?.fontSize = 20
            textLayers["memory.headline"]?.alignmentMode = .left
            textLayers["memory.footer"]?.font = NSFont.systemFont(ofSize: 11, weight: .regular)
            textLayers["memory.footer"]?.fontSize = 11
            // Availability text occupies the empty chart in warming/unavailable states.
            textLayers["memory.unavailable"]?.contentsScale = scale
            textLayers["memory.unavailable"]?.frame = CGRect(
                x: layout.plot.minX, y: layout.plot.midY - 7, width: layout.plot.width, height: 14
            )
            return
        }
        let headline = textLayers["\(key).headline"]
        let headlineText = headline?.string as? String ?? ""
        let measured = ceil((headlineText as NSString).size(
            withAttributes: [.font: NSFont.systemFont(ofSize: 24, weight: .medium)]).width)
        let largestPercentage = ceil(("100.0%" as NSString).size(
            withAttributes: [.font: NSFont.systemFont(ofSize: 24, weight: .medium)]).width)
        let headlineWidth = headlineText.isEmpty ? 0 : min(inner.width, max(measured, largestPercentage) + 2)
        if let title = textLayers["\(key).title"] {
            title.contentsScale = scale
            title.frame = CGRect(x: inner.minX, y: inner.maxY - 13,
                                 width: max(0, inner.width - headlineWidth - 8), height: 13)
        }
        headline?.contentsScale = scale
        headline?.frame = CGRect(x: inner.maxX - headlineWidth, y: inner.maxY - 29,
                                 width: headlineWidth, height: 29)
        if let footer = textLayers["\(key).footer"] {
            footer.contentsScale = scale
            footer.frame = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: 12)
        }
        if let unavailable = textLayers["\(key).unavailable"] {
            unavailable.contentsScale = scale
            unavailable.frame = CGRect(x: inner.minX, y: inner.midY - 7, width: inner.width, height: 14)
        }
    }

    private func updateAccessibility(force: Bool = false) {
        guard let model, canLayoutCards else { return }
        let frames = cardFrames()
        let cores = model.perCore.enumerated().map { index, core in
            MetricAccessibility.Value(id: "core.\(index)",
              label: model.coreLayout.spokenLabel(core: index),
              value: MetricAccessibility.value(core.label, state: core.state),
              rect: index < cellLabels.count ? cellLabels[index].frame : frames[0])
        }
        let cards: [MetricAccessibility.Card] = [
            .init(id: "cores", label: "Each processor core", rect: frames[0],
                  values: [.init(id: "total", label: "Processor activity",
                                 value: MetricAccessibility.value(model.cpuHeadline, state: model.cpuState))] + cores),
            .init(id: "processor", label: "Processor history", rect: frames[1],
                  values: [.init(id: "history", label: "Chart",
                                 value: MetricAccessibility.value(model.cpuFooter, state: model.cpuState),
                                 help: "Recent processor and system activity samples. Busy hardware is not automatically a problem.")]),
            .init(id: "memory", label: "Memory", rect: frames[2],
                  values: MetricAccessibility.cardValues(model.memory,
                    chart: "Recent memory allocation samples: wired, active, compressed, and reclaimable. Dashed line: swap, not part of physical RAM. " + MemoryPressureStrip.summary(model.memory.pressureHistory,
                                                                               endingAt: model.memory.pressureHistoryEndAt)),
                  button: memoryDetails.button)
        ]
        metricAccessibility.update(cards, force: force)
    }

    // MARK: - Display link (§6.2)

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
        // The counter window starts over with the link (`FrameRateCounter.reset()`).
        counter.reset()
        let newLink = displayLink(target: self, selector: #selector(tick))
        newLink.add(to: .main, forMode: .common)
        link = newLink
    }

    @objc private func tick() {
        // §6.6 rule 4: the plot's x-offset advances continuously between samples. Redraw
        // only when that offset crosses a whole backing pixel — a tick whose output would be
        // pixel-identical to the frame already on screen is skipped (§6.7).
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

        // §6.7's counter closes a whole second and prints the harness's `fps` line itself —
        // which is what gives the Performance-visible arm an `fps` number (F-2).
        _ = counter.tick(window: window, logFPS: logFPS)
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
}

// MARK: - Gate 12's Performance arm (§14.10, D-14; plan sub-step 5.1)

extension PerformancePaneView {
    private static let selfCheckWidth = 1172
    private static let selfCheckHeight = 778

    /// Renders one fixture offscreen at Summary's own self-check size. `sampledAt: nil`
    /// pins §6.6's scroll offset at 0 — a fixed fixture must not read the wall clock. The
    /// context is part of the return value on purpose (`renderPaneOffscreen`'s comment).
    private static func renderSelfCheck(
        _ frames: SummaryFrames, themeStore: ThemeStore = .shared
    ) -> (view: PerformancePaneView, context: CGContext, scan: PixelScan)? {
        let width = selfCheckWidth, height = selfCheckHeight
        let view = PerformancePaneView(
            frame: NSRect(x: 0, y: 0, width: width, height: height), themeStore: themeStore
        )
        let model = PerformanceModel.project(frames)
        view.apply(model, sampledAt: nil, interval: SampleRate.hz10)
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        view.pinChartsToOffscreenScale()
        guard let (context, scan) = renderPaneOffscreen(view, width: width, height: height)
        else { return nil }
        return (view, context, scan)
    }

    /// Gate 12, M04: the grid on machines whose tiers are not the classic pair (§5.1.4).
    /// One block per tier, fastest first; every cell one width, inside the card and clear of
    /// every other cell; the block captions worded by the model; and VoiceOver's label for
    /// each core taken from the same layout the pixels use.
    private static func coreTopologySelfCheck() -> [PaneAssertion] {
        var results: [PaneAssertion] = []
        for machine in SelfCheckMachine.allCases {
            let frames = selfCheckFrames(machine: machine)
            for mode in [DisplayMode.simple, .technical] {
                let model = PerformanceModel.project(frames, mode: mode)
                let blocks = model.coreLayout.blocks
                var valid = !blocks.isEmpty && model.coreLayout.order.sorted() == Array(0..<model.perCore.count)
                var notes: [String] = []
                for width in [840, 1172, 1660] {
                    let view = PerformancePaneView(frame: CGRect(x: 0, y: 0, width: width, height: selfCheckHeight))
                    view.apply(model, sampledAt: nil, interval: SampleRate.hz10)
                    let height = max(CGFloat(selfCheckHeight), view.minimumDocumentHeight(forWidth: CGFloat(width)))
                    view.setFrameSize(CGSize(width: CGFloat(width), height: height))
                    view.needsLayout = true
                    view.layoutSubtreeIfNeeded()

                    let card = view.cardFrames()[0].insetBy(dx: -0.5, dy: -0.5)
                    let cells = view.cellLabels.map(\.frame)
                    var ok = cells.count == model.perCore.count
                        && view.perCoreMeters.count == model.perCore.count
                        && view.blockCaptions.count == blocks.count
                        && MemoryCardLayout.disjoint(cells)
                        && cells.allSatisfy { $0.width > 0 && $0.height > 0 && card.contains($0) }
                    if ok, let first = cells.first {
                        ok = cells.allSatisfy { abs($0.width - first.width) < 0.01 }
                    }
                    var floor = CGFloat.greatestFiniteMagnitude
                    for (position, block) in blocks.enumerated() where ok {
                        let caption = view.blockCaptions[position]
                        ok = (caption.string as? String) == block.caption
                            && card.contains(caption.frame) && caption.frame.maxY <= floor + 0.5
                        // Reading order inside a block follows the block's own core list.
                        for (earlier, later) in zip(block.cores, block.cores.dropFirst()) where ok {
                            let a = cells[earlier], b = cells[later]
                            let sameRow = abs(a.minY - b.minY) < 0.01
                            ok = sameRow ? b.minX >= a.maxX : b.maxY <= a.minY + 0.01
                        }
                        // Every cell of this block sits under its caption and above the next block.
                        for core in block.cores where ok {
                            ok = cells[core].maxY <= caption.frame.minY + 0.5
                            floor = min(floor, cells[core].minY)
                        }
                    }
                    view.updateAccessibility(force: true)
                    valid = valid && ok
                    notes.append("\(width)pt:\(ok ? "ok" : "bad")")
                }
                let spoken = (0..<model.perCore.count).map { model.coreLayout.spokenLabel(core: $0) }
                let namesItsTiers = spoken.allSatisfy { $0.contains(", ") }
                let hasEfficiencyTier = frames.topology?.tiers.contains { $0.name.lowercased() == "efficiency" } ?? true
                let wording = hasEfficiencyTier || !spoken.contains { $0.contains("efficien") }
                results.append(PaneAssertion(
                    name: "perf-core-topology-\(machine.rawValue)-\(mode.rawValue)",
                    pass: valid && namesItsTiers && wording,
                    detail: "\(model.perCore.count) cores; \(blocks.map(\.caption).joined(separator: " | ")); "
                        + notes.joined(separator: " ")
                ))
            }
        }
        return results
    }

    /// Exercise the real layers and controls at the minimum, default, and wide detail
    /// widths. Bounding-box checks catch collisions that a nonempty screenshot cannot.
    private static func memoryLayoutSelfCheck() -> [PaneAssertion] {
        var results: [PaneAssertion] = []
        let sizes = [CGSize(width: 840, height: 633), CGSize(width: 1172, height: 778),
                     CGSize(width: 1660, height: 980)]
        let states: [MetricState] = [.live, .warming, .stalled, .unavailable(reason: "permission denied")]
        let pressureStates: [MemoryPressureState] = [.comfortable, .warning, .critical, .unknown,
                                                     .unavailable, .warming, .stale]
        for (sizeIndex, size) in sizes.enumerated() {
            for mode in [DisplayMode.simple, .technical] {
                let view = PerformancePaneView(frame: CGRect(origin: .zero, size: size))
                var valid = true
                var checks = 0
                for state in states {
                    let frames = state == .live ? selfCheckFrames() : selfCheckFrames(cpuAndMemory: state)
                    view.apply(PerformanceModel.project(frames, mode: mode),
                               sampledAt: nil, interval: SampleRate.hz10)
                    for pressure in pressureStates {
                        view.textLayers["memory.headline"]?.string = pressure.label
                        view.needsLayout = true
                        view.layoutSubtreeIfNeeded()
                        let card = view.cardFrames()[2]
                        let layout = view.memoryLayout(card)
                        let headlineWidth = ceil((pressure.label as NSString).size(
                            withAttributes: [.font: NSFont.systemFont(ofSize: 20, weight: .medium)]).width)
                        let legendRegions = view.memoryLegendSwatches.map(\.frame)
                            + (0..<5).compactMap { view.textLayers["memory.legend.\($0)"]?.frame }
                        valid = valid && MemoryCardLayout.disjoint(layout.regions)
                            && MemoryCardLayout.disjoint(legendRegions)
                            && layout.regions.allSatisfy { card.contains($0) }
                            && headlineWidth <= layout.headline.width
                            && layout.plot.height >= 80
                            && view.cardFrames()[1].height >= minimumCPUHeight
                        checks += 1
                    }
                }
                results.append(PaneAssertion(
                    name: "perf-memory-bands-\(sizeIndex)-\(mode.rawValue)", pass: valid,
                    detail: "\(Int(size.width))pt; \(checks) state/headline combinations; no text/graphic collisions"
                ))
                if let directory = ProcessInfo.processInfo.environment["GLOWTOP_SELFCHECK_PNG_PERF_DIRECTORY"] {
                    view.apply(PerformanceModel.project(selfCheckFrames(), mode: mode),
                               sampledAt: nil, interval: SampleRate.hz10)
                    view.needsLayout = true
                    view.layoutSubtreeIfNeeded()
                    view.pinChartsToOffscreenScale()
                    if let (context, _) = renderPaneOffscreen(view, width: Int(size.width), height: Int(size.height)) {
                        writeSelfCheckPNG(context, to: "\(directory)/performance-\(Int(size.width))-\(mode.rawValue).png")
                    }
                }
            }
        }
        return results
    }

    /// Five assertions over rendered pixels: the grid's cells, both charts' marks, §4.4's
    /// omitted right axis, and §4.8's warming appearance — a presence and two absences in
    /// one assertion, because an absence-only check passes on a blank render.
    static func paneSelfCheck() -> [PaneAssertion] {
        // `context` must keep its name so ARC keeps the bitmap `scan` points into alive.
        guard let (view, context, scan) = renderSelfCheck(selfCheckFrames()) else {
            return [PaneAssertion(name: "perf-render", pass: false, detail: "no bitmap")]
        }
        if let path = ProcessInfo.processInfo.environment["GLOWTOP_SELFCHECK_PNG_PERF"] {
            writeSelfCheckPNG(context, to: path)
        }

        let theme = view.theme
        let cards = view.cardFrames()
        var results: [PaneAssertion] = []
        view.updateAccessibility(force: true)
        results += view.metricAccessibility.selfCheck(expectedCards: 3)
        results.append(view.memoryDetails.selfCheck())
        results += memoryLayoutSelfCheck()
        results += coreTopologySelfCheck()
        results += PerformancePaneController.scrollingSelfCheck()

        // 1 — the grid's cells are lit somewhere inside the grid card.
        let gridInner = cards[0].insetBy(dx: CardMetrics.cardPadding, dy: CardMetrics.cardPadding)
        let gridHits = scan.hits(in: gridInner, ofHex: theme.accentCPU, tolerance: 24)
        results.append(PaneAssertion(
            name: "perf-grid-cells-present", pass: gridHits > 0, detail: "hits=\(gridHits)"
        ))

        // 2 — the CPU chart has pixels inside its plot (phase-03's gap record G1's shape: a
        // chart drawn beneath its chrome, or clipped away by a wrong rect, leaves this at 0).
        let cpuPlot = view.cpuPlotRect(cards[1])
        let cpuHits = scan.hits(in: cpuPlot, ofHex: theme.accentCPU, tolerance: 60)
        results.append(PaneAssertion(
            name: "perf-cpu-chart-pixels", pass: cpuHits > 0, detail: "hits=\(cpuHits)"
        ))

        // 3 — the memory chart likewise.
        let memoryPlot = view.memoryPlotRect(cards[2])
        let memoryHits = scan.hits(in: memoryPlot, ofHex: theme.accentMemory, tolerance: 60)
        results.append(PaneAssertion(
            name: "perf-memory-chart-pixels", pass: memoryHits > 0, detail: "hits=\(memoryHits)"
        ))

        // 4 — §4.4: no right-hand axis labels along the CPU plot's right edge.
        let rightStrip = CGRect(x: cpuPlot.maxX - 22, y: cpuPlot.minY, width: 22,
                                height: cpuPlot.height)
        let axisHits = scan.hits(in: rightStrip, ofHex: theme.textDisabled, tolerance: 12)
        results.append(PaneAssertion(
            name: "perf-right-axis-omitted", pass: axisHits == 0, detail: "hits=\(axisHits)"
        ))

        // 5 — §4.8's warming appearance over a warming fixture: `···` on the grid card's
        // headline, and nothing plotted in either chart.
        guard let (warmView, warmContext, warmScan) = renderSelfCheck(selfCheckFrames(cpuAndMemory: .warming))
        else {
            results.append(PaneAssertion(name: "perf-render-warming", pass: false, detail: "no bitmap"))
            _ = context
            return results
        }
        let warmCards = warmView.cardFrames()
        let warmInner = warmCards[0].insetBy(dx: CardMetrics.cardPadding, dy: CardMetrics.cardPadding)
        let headlineRect = CGRect(x: warmInner.minX, y: warmInner.maxY - 29,
                                  width: warmInner.width, height: 29)
        let headlineHits = warmScan.hits(in: headlineRect, ofHex: theme.textDisabled, tolerance: 24)
        let warmCPUHits = warmScan.hits(in: warmView.cpuPlotRect(warmCards[1]),
                                        ofHex: theme.accentCPU, tolerance: 60)
        let warmMemoryHits = warmScan.hits(in: warmView.memoryPlotRect(warmCards[2]),
                                           ofHex: theme.accentMemory, tolerance: 60)
        results.append(PaneAssertion(
            name: "perf-warming-headline",
            pass: headlineHits > 0 && warmCPUHits == 0 && warmMemoryHits == 0,
            detail: "headline_hits=\(headlineHits) cpu_hits=\(warmCPUHits) memory_hits=\(warmMemoryHits)"
        ))

        _ = context
        _ = warmContext
        return results
    }
}
