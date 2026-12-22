import AppKit
import GlowTopCore
import QuartzCore

/// One chart plot, composited by Core Animation. SPEC.md §4.4, §4.5, §4.6, §6.5.
///
/// RENDER-05: takes its series and its resolved colours as parameters and holds no
/// Summary-private state, so any pane constructs one. Phase 10's Performance pane
/// constructs this type; it does not copy it.
///
/// One container per plot rect, `masksToBounds` standing in for `context.clip(to: plot)`.
/// Beneath it: one `CAShapeLayer` per stroked series, one per `.solid` band, one
/// `CAGradientLayer` masked by a shape layer per `.gradient` fill, and one shape layer for the
/// gridlines. Assigning one series' `path` leaves every other layer's rasterization alone,
/// which is the whole reason this path exists (phase-09 plan, Phase 0). Paths are built in the
/// container's own space -- `PlotRect(x: 0, y: 0, ...)` -- so no coordinate conversion exists
/// to get wrong; the view is unflipped and a layer's `geometryFlipped` is false, so both are
/// bottom-left origin and the mapping is the identity.
///
/// Nothing here animates. `actions` are nulled at construction and every write sits inside a
/// `CATransaction` with actions disabled: §6.6 rule 4 forbids interpolating a time series'
/// *values*, and an implicit 0.25 s `path` animation is exactly that, ten times a second.
@MainActor
final class ChartLayer: CALayer {
    /// The ring buffer's capacity (§6.4), not `values.count` — 600 for §4.4 and §4.5, 240 for
    /// §4.6's tiles. Fixed per plot, so it is an initializer parameter.
    nonisolated let capacity: Int

    private let gridlineLayer = CAShapeLayer()
    private let endpoint = CAShapeLayer()
    private var glowEnabled = false
    private var plotPadding: CGFloat = 0
    private var slots: [Slot] = []
    private var slotKeys: [SlotKey] = []
    private var gridKey: GridKey?
    private var laidOutSize = CGSize.zero
    private var laidOutScale: CGFloat = 0
    private var theme: Theme?
    private var colors: ThemeColors?

    /// The sublayers one `SeriesDescriptor` owns, in z-order: its fill, then its stroke.
    private struct Slot {
        let stroke: CAShapeLayer
        let band: CAShapeLayer?
        let gradient: CAGradientLayer?
        let area: CAShapeLayer?
        let key: SlotKey

        func clear() {
            stroke.path = nil
            band?.path = nil
            area?.path = nil
        }
    }

    /// Everything about a descriptor other than its values. Slots are rebuilt when this
    /// changes (a series appearing or vanishing, §4.4's temperature line) and reused otherwise,
    /// so a per-tick `apply` touches `path` and nothing else.
    private struct SlotKey: Equatable {
        let colorToken: String
        let opacity: Double
        let lineWidth: Double
        let dash: [Double]?
        let fill: Fill?

        init(_ descriptor: SeriesDescriptor) {
            colorToken = descriptor.colorToken
            opacity = descriptor.opacity
            lineWidth = descriptor.lineWidth
            dash = descriptor.dash
            fill = descriptor.fill
        }
    }

    private struct GridKey: Equatable {
        let gridlines: [Double]
        let axis: ChartAxis
        let rightGridlines: [Double]
        let rightAxis: ChartAxis?
        let size: CGSize
        let padding: CGFloat
    }

    private static let noActions: [String: CAAction] = [
        "path": NSNull(), "position": NSNull(), "bounds": NSNull(), "contents": NSNull(),
        "strokeColor": NSNull(), "fillColor": NSNull(), "colors": NSNull(), "hidden": NSNull(),
    ]

    init(capacity: Int) {
        self.capacity = capacity
        super.init()
        masksToBounds = true
        actions = Self.noActions
        gridlineLayer.fillColor = nil
        gridlineLayer.lineWidth = 1
        gridlineLayer.actions = Self.noActions
        addSublayer(gridlineLayer)
        endpoint.actions = Self.noActions
        endpoint.isHidden = true
        addSublayer(endpoint)
    }

    /// Core Animation's presentation-tree copy. Never called while nothing in the tree
    /// animates, and an unimplemented designated initializer is a crash the first time
    /// something does (`presentation()`, or any animation on a sibling).
    nonisolated override init(layer: Any) {
        capacity = (layer as? ChartLayer)?.capacity ?? 0
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    // MARK: - Parameters

    /// Per tick. Touches `path` and nothing else once the sublayers exist. An empty `series`
    /// clears every path including the gridlines' and returns — §4.8 omits the plot area
    /// entirely, and gridlines on an omitted plot are a plot.
    func apply(series: [SeriesDescriptor], gridlines: [Double], axis: ChartAxis,
               rightGridlines: [Double] = [], rightAxis: ChartAxis? = nil,
               scrollOffset: Double, timeWindow: ChartTimeWindow? = nil,
               glow: Bool = false, plotPadding: CGFloat = 0, liveEndpoint: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        self.glowEnabled = glow
        self.plotPadding = plotPadding
        endpoint.isHidden = true

        let size = bounds.size
        if size != laidOutSize || contentsScale != laidOutScale {
            laidOutSize = size
            laidOutScale = contentsScale
            gridKey = nil
            frameSublayers()
        }

        // A degenerate plot draws nothing, gridlines included (the CoreGraphics path's own guard).
        guard !series.isEmpty, size.width > 1, size.height > 1 else {
            gridlineLayer.path = nil
            for slot in slots { slot.clear() }
            return
        }

        let key = GridKey(gridlines: gridlines, axis: axis, rightGridlines: rightGridlines,
                          rightAxis: rightAxis, size: size, padding: plotPadding)
        if key != gridKey {
            gridKey = key
            gridlineLayer.path = Self.gridlinePath(key)
        }

        let keys = series.map(SlotKey.init)
        if keys != slotKeys {
            rebuildSlots(keys)
        }

        let rect = PlotRect(x: Double(plotPadding), y: Double(plotPadding),
                            width: max(0, size.width - 2 * plotPadding), height: max(0, size.height - 2 * plotPadding))
        var previous: [(x: Double, y: Double)] = []
        for (descriptor, slot) in zip(series, slots) {
            let points = timeWindow.map { ChartSeries.timestampedPoints(descriptor, in: rect, window: $0) }
                ?? ChartSeries.points(descriptor, in: rect, scrollOffset: scrollOffset)
                .enumerated().map { index, point in
                    descriptor.values[index].isFinite ? point : (x: point.x, y: Double.nan)
                }
            configureGlow(slot.stroke, enabled: glow)
            guard points.count > 1 else {
                slot.clear()
                previous = points
                continue
            }
            switch descriptor.fill {
            case .gradient:
                slot.area?.path = Self.areaPath(points, baseline: rect.y)
            case .solid:
                slot.band?.path = Self.bandPath(upper: points, lower: previous)
            case nil:
                break
            }
            slot.stroke.path = descriptor.lineWidth > 0 ? Self.linePath(points) : nil
            if liveEndpoint, let last = points.last, last.x.isFinite, last.y.isFinite {
                endpoint.path = CGPath(ellipseIn: CGRect(x: last.x - 2, y: last.y - 2, width: 4, height: 4), transform: nil)
                endpoint.fillColor = slot.stroke.strokeColor
                configureGlow(endpoint, enabled: glow)
                endpoint.isHidden = false
            }
            previous = points
        }
    }

    /// On a theme change only. Touches `strokeColor`, `fillColor` and the gradient `colors`
    /// array, and nothing else. Resolved once here, never per frame (§7.3's one-owner rule).
    func applyTheme(_ theme: Theme, colors: ThemeColors) {
        self.theme = theme
        self.colors = colors
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gridlineLayer.strokeColor = colors.color("gridline")
        for slot in slots { colour(slot) }
        CATransaction.commit()
    }

    // MARK: - Sublayers

    private func rebuildSlots(_ keys: [SlotKey]) {
        for slot in slots {
            slot.stroke.removeFromSuperlayer()
            slot.band?.removeFromSuperlayer()
            slot.gradient?.removeFromSuperlayer()
        }
        slots = keys.map { key in
            let stroke = CAShapeLayer()
            stroke.fillColor = nil
            stroke.lineWidth = key.lineWidth
            // §4.4: round joins and caps, no per-point markers.
            stroke.lineJoin = .round
            stroke.lineCap = .round
            stroke.lineDashPattern = key.dash.map { $0.map { NSNumber(value: $0) } }
            stroke.actions = Self.noActions

            var band: CAShapeLayer?
            var gradient: CAGradientLayer?
            var area: CAShapeLayer?
            switch key.fill {
            case .solid:
                let layer = CAShapeLayer()
                layer.strokeColor = nil
                layer.actions = Self.noActions
                band = layer
            case .gradient:
                // The CoreGraphics path drew from the plot's top (alpha 0) to its
                // baseline (`topOpacity`), clipped to the area under the line. Same here: the
                // gradient fills the container and the area path is its mask. A layer's unit
                // space is bottom-left origin, so `startPoint` y 0 is the baseline.
                let layer = CAGradientLayer()
                layer.startPoint = CGPoint(x: 0.5, y: 0)
                layer.endPoint = CGPoint(x: 0.5, y: 1)
                layer.actions = Self.noActions
                let mask = CAShapeLayer()
                mask.strokeColor = nil
                mask.fillColor = CGColor(gray: 0, alpha: 1)
                mask.actions = Self.noActions
                layer.mask = mask
                gradient = layer
                area = mask
            case nil:
                break
            }
            return Slot(stroke: stroke, band: band, gradient: gradient, area: area, key: key)
        }
        slotKeys = keys
        // Z-order is the CoreGraphics path's: series in order, each one's fill beneath its stroke.
        for slot in slots {
            if let band = slot.band { addSublayer(band) }
            if let gradient = slot.gradient { addSublayer(gradient) }
            addSublayer(slot.stroke)
        }
        endpoint.removeFromSuperlayer()
        addSublayer(endpoint)
        frameSublayers()
        for slot in slots { colour(slot) }
    }

    private func frameSublayers() {
        let scale = contentsScale
        for layer in sublayers ?? [] {
            layer.frame = bounds
            layer.contentsScale = scale
            if let mask = layer.mask {
                mask.frame = bounds
                mask.contentsScale = scale
            }
        }
    }

    private func colour(_ slot: Slot) {
        guard let theme, let colors else { return }
        let hex = Theme.hex(for: slot.key.colorToken, theme: theme)
        slot.stroke.strokeColor = colors.color(hex: hex, alpha: slot.key.opacity)
        configureGlow(slot.stroke, enabled: glowEnabled)
        switch slot.key.fill {
        case .solid(let opacity):
            slot.band?.fillColor = colors.color(hex: hex, alpha: opacity)
        case .gradient(let topOpacity):
            // §4.4's two stops: the accent at `topOpacity`, then fully transparent.
            slot.gradient?.colors = [Theme.cgColor(hex: hex, alpha: topOpacity),
                                     Theme.cgColor(hex: hex, alpha: 0)]
        case nil:
            break
        }
    }

    private func configureGlow(_ layer: CAShapeLayer, enabled: Bool) {
        guard enabled || layer.shadowOpacity != 0 else { return }
        layer.shadowOffset = .zero
        layer.shadowColor = layer.strokeColor ?? layer.fillColor
        layer.shadowRadius = enabled ? min(6, theme?.glowRadius ?? 0) : 0
        layer.shadowOpacity = enabled ? Float(theme?.glowOpacity ?? 0) : 0
    }

    // MARK: - Paths, in container space

    private static func gridlinePath(_ key: GridKey) -> CGPath? {
        guard !key.gridlines.isEmpty || (key.rightAxis != nil && !key.rightGridlines.isEmpty)
        else { return nil }
        let path = CGMutablePath()
        func add(_ values: [Double], _ axis: ChartAxis) {
            for value in values {
                let y = key.padding + (key.size.height - key.padding * 2) * axis.normalise(value)
                path.move(to: CGPoint(x: key.padding, y: y))
                path.addLine(to: CGPoint(x: key.size.width - key.padding, y: y))
            }
        }
        add(key.gridlines, key.axis)
        if let rightAxis = key.rightAxis { add(key.rightGridlines, rightAxis) }
        return path
    }

    private static func linePath(_ points: [(x: Double, y: Double)]) -> CGPath {
        let path = CGMutablePath()
        var drawing = false
        for point in points {
            guard point.x.isFinite, point.y.isFinite else { drawing = false; continue }
            if drawing { path.addLine(to: CGPoint(x: point.x, y: point.y)) }
            else { path.move(to: CGPoint(x: point.x, y: point.y)); drawing = true }
        }
        return path
    }

    /// §4.4's gradient clip: the area between the line and the baseline.
    private static func areaPath(_ points: [(x: Double, y: Double)], baseline: Double = 0) -> CGPath {
        let path = CGMutablePath()
        for run in finiteRuns(points) {
            path.move(to: CGPoint(x: points[run.lowerBound].x, y: baseline))
            for index in run {
                path.addLine(to: CGPoint(x: points[index].x, y: points[index].y))
            }
            path.addLine(to: CGPoint(x: points[run.upperBound - 1].x, y: baseline))
            path.closeSubpath()
        }
        return path
    }

    /// §4.5's stacked band: between this cumulative path and the one below it,
    /// or down to the baseline when there is none of matching length.
    private static func bandPath(upper: [(x: Double, y: Double)],
                                 lower: [(x: Double, y: Double)]) -> CGPath {
        let path = CGMutablePath()
        let paired = lower.count == upper.count
        let valid = upper.enumerated().map { index, point in
            paired && !lower[index].y.isFinite ? (x: point.x, y: Double.nan) : point
        }
        for run in finiteRuns(valid) {
            path.move(to: CGPoint(x: upper[run.lowerBound].x, y: upper[run.lowerBound].y))
            for index in run.dropFirst() {
                path.addLine(to: CGPoint(x: upper[index].x, y: upper[index].y))
            }
            if paired {
                for index in run.reversed() {
                    path.addLine(to: CGPoint(x: lower[index].x, y: lower[index].y))
                }
            } else {
                path.addLine(to: CGPoint(x: upper[run.upperBound - 1].x, y: 0))
                path.addLine(to: CGPoint(x: upper[run.lowerBound].x, y: 0))
            }
            path.closeSubpath()
        }
        return path
    }

    private static func finiteRuns(_ points: [(x: Double, y: Double)]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start: Int?
        for (index, point) in points.enumerated() {
            if point.x.isFinite && point.y.isFinite {
                if start == nil { start = index }
            } else if let first = start {
                if index - first > 1 { result.append(first..<index) }
                start = nil
            }
        }
        if let first = start, points.count - first > 1 { result.append(first..<points.count) }
        return result
    }

    /// A missing observation must split both strokes and filled regions. Inspect the
    /// rendered paths, including a lower stacked series with a missing sample.
    static func gapSelfCheck() -> [PaneAssertion] {
        let points: [(x: Double, y: Double)] = [
            (0, 20), (10, 22), (20, .nan), (30, 26), (40, 24)
        ]
        func inspect(_ path: CGPath) -> (moves: Int, closes: Int, finite: Bool) {
            var moves = 0, closes = 0, finite = true
            path.applyWithBlock { element in
                let count: Int
                switch element.pointee.type {
                case .moveToPoint: moves += 1; count = 1
                case .addLineToPoint: count = 1
                case .addQuadCurveToPoint: count = 2
                case .addCurveToPoint: count = 3
                case .closeSubpath: closes += 1; count = 0
                @unknown default: count = 0
                }
                for index in 0..<count {
                    let point = element.pointee.points[index]
                    finite = finite && point.x.isFinite && point.y.isFinite
                }
            }
            return (moves, closes, finite)
        }
        let line = inspect(linePath(points))
        let area = inspect(areaPath(points))
        let upper = points.map { (x: $0.x, y: 40.0) }
        let band = inspect(bandPath(upper: upper, lower: points))
        let chart = ChartLayer(capacity: 600)
        chart.frame = CGRect(x: 0, y: 0, width: 500, height: 116)
        chart.applyTheme(.neon, colors: ThemeColors(theme: .neon))
        let descriptor = SeriesDescriptor(values: [20, 21, .nan, 22, 28, 29, 30, 31], axis: .percent,
            colorToken: "accentMemory", lineWidth: 2, fill: .gradient(topOpacity: 0.2), capacity: 600)
        chart.apply(series: [descriptor], gridlines: [0, 50, 100], axis: .percent, scrollOffset: 0,
            timeWindow: ChartTimeWindow(sampleAges: [10, 9, 8, 7, 3, 2, 1, 0]), glow: true, plotPadding: 8,
            liveEndpoint: true)
        let timedLine = chart.slots.first?.stroke.path.map(inspect)
        let timedArea = chart.slots.first?.area?.path.map(inspect)
        let glowFits = chart.slots.first?.stroke.shadowRadius == 6 && !chart.endpoint.isHidden
            && chart.endpoint.path.map { chart.bounds.contains($0.boundingBoxOfPath.insetBy(dx: -6, dy: -6)) } == true
        chart.apply(series: [descriptor], gridlines: [0, 50, 100], axis: .percent, scrollOffset: 0,
            timeWindow: ChartTimeWindow(sampleAges: [10, 9, 8, 7, 3, 2, 1, 0]), glow: true, plotPadding: 8,
            liveEndpoint: false)
        return [
            PaneAssertion(name: "missing-chart-samples-remain-gaps",
                          pass: line.moves == 2 && line.finite
                            && area.moves == 2 && area.closes == 2 && area.finite
                            && band.moves == 2 && band.closes == 2 && band.finite,
                            detail: "stroke, area and stacked bands split at missing samples"),
            PaneAssertion(name: "timestamped-chart-gaps-and-bounded-glow",
                          pass: timedLine?.moves == 2 && timedArea?.closes == 2
                            && glowFits && chart.endpoint.isHidden,
                          detail: "moves=\(timedLine?.moves ?? -1) fills=\(timedArea?.closes ?? -1) glow=\(glowFits) staleHidden=\(chart.endpoint.isHidden)")
        ]
    }
}

extension Theme {
    /// Resolves a `SeriesDescriptor.colorToken` to hex.
    ///
    /// Most tokens are §7.2 rows. §4.5's timeline layers 3 and 4 are named literally in §4.5
    /// with no §7.2 token, and `SummaryModel` marks them with a `specLiteral.` prefix rather
    /// than inventing token names — a token phase-05's editor would show as a row the spec
    /// never specified is worse than a literal citing its section.
    static func hex(for token: String, theme: Theme) -> String {
        switch token {
        case SummaryModel.memoryCompressedToken: return SpecLiteralColor.memoryCompressed
        case SummaryModel.memoryCachedToken: return SpecLiteralColor.memoryCached
        default: return theme[token] ?? theme.textDisabled
        }
    }
}
