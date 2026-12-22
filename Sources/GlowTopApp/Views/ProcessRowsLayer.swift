import AppKit
import GlowTopCore
import QuartzCore

/// §4.3.3's twelve rows.
///
/// Rows retain PID identity and update at 1 Hz, but snap into stable measured slots.
/// Animating one row through another makes their text cross; direct placement keeps each
/// reading legible during reorders and resizes. Only changed strings are rewritten (§6.9).
@MainActor
final class ProcessRowsLayer {
    /// §4.3.3's column widths, in points.
    private enum Columns {
        static let pid: CGFloat = 44
        static let cpu: CGFloat = 52
        static let gpu: CGFloat = 44
        static let memory: CGFloat = 64
        static let rowHeight: CGFloat = 20
        static let count = 12
    }

    private struct Row {
        let pid = CATextLayer()
        let name = CATextLayer()
        let cpu = CATextLayer()
        let gpu = CATextLayer()
        let memory = CATextLayer()

        var all: [CATextLayer] { [pid, name, cpu, gpu, memory] }
    }

    private let root: CALayer
    private var theme: Theme
    private var rows: [Int32: Row] = [:]
    private var orderedPIDs: [Int32] = []
    private var frame: CGRect = .zero
    private var scale: CGFloat = 2
    private var columnWidths: [CGFloat] = [44, 52, 44, 64]

    /// Instrument, not a feature: `GLOWTOP_LOG_PROCROWS` reports what the reorder actually
    /// did, so "keyed by PID" is a checkable claim rather than an assertion in a comment.
    private let logRows = ProcessInfo.processInfo.environment["GLOWTOP_LOG_PROCROWS"] != nil
    private var lastLog = Date()
    private var movesSinceLog = 0
    private var stringsSinceLog = 0

    init(root: CALayer, theme: Theme) {
        self.root = root
        self.theme = theme
    }

    func layout(in cardFrame: CGRect, scale: CGFloat) {
        guard cardFrame != frame || scale != self.scale else { return }
        self.frame = cardFrame
        self.scale = scale
        relayoutExistingRows()
    }

    /// Re-colours every already-built row's five columns. `makeRow()` only colours a row at
    /// creation, and rows are reused across `apply(_:)` calls once their PID exists — without
    /// this, a theme change repaints only the *new* rows the next reorder happens to create.
    func updateTheme(_ newTheme: Theme) {
        theme = newTheme
        for row in rows.values {
            row.pid.foregroundColor = Theme.cgColor(hex: theme.textSecondary)
            row.name.foregroundColor = Theme.cgColor(hex: SpecLiteralColor.processName)
            row.cpu.foregroundColor = Theme.cgColor(hex: theme.accentCPU)
            row.gpu.foregroundColor = Theme.cgColor(hex: theme.accentGPU)
            row.memory.foregroundColor = Theme.cgColor(hex: theme.accentMemory)
        }
    }

    /// §5.5.3's 1 Hz. The coordinator polls at 10 Hz, so the caller gates on the sample's
    /// timestamp changing rather than on the tick.
    func apply(_ models: [ProcessRowModel]) {
        let numericFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let columns = [models.map(\.pidText), models.map(\.cpu), models.map(\.gpu), models.map(\.memory)]
        columnWidths = zip(columns, [CGFloat(44), 52, 44, 64]).map { values, minimum in
            values.reduce(minimum) { max($0, ceil(($1 as NSString).size(withAttributes: [.font: numericFont]).width) + 12) }
        }
        orderedPIDs = models.prefix(Columns.count).map(\.pid)
        let wanted = Set(orderedPIDs)

        for (pid, row) in rows where !wanted.contains(pid) {
            for layer in row.all { layer.removeFromSuperlayer() }
            rows[pid] = nil
        }

        for (index, model) in models.prefix(Columns.count).enumerated() {
            let existing = rows[model.pid]
            let row = existing ?? makeRow()
            if existing == nil { rows[model.pid] = row }

            let changed = write(row, model)
            stringsSinceLog += changed

            let target = rowFrames(at: index)
            if existing == nil || row.pid.frame != target.pid || row.memory.frame != target.memory {
                if existing != nil { movesSinceLog += 1 }
                place(row, at: target)
            }
        }

        logIfDue(models)
    }

    /// The actual visible row, keyed exactly as its accessibility counterpart.
    func accessibilityRect(for pid: Int32) -> CGRect? {
        guard let row = rows[pid] else { return nil }
        return row.all.reduce(CGRect.null) { $0.union($1.frame) }
    }

    func geometryIsValid() -> Bool {
        let rects = orderedPIDs.compactMap { accessibilityRect(for: $0) }
        return MemoryCardLayout.disjoint(rects) && rows.values.allSatisfy { row in
            row.all.allSatisfy { layer in
                guard frame.contains(layer.frame), CardMetrics.finite(layer.frame) else { return false }
                if layer === row.name { return layer.bounds.width > 0 }
                let font = (layer.font as? NSFont) ?? .systemFont(ofSize: layer.fontSize)
                let text = layer.string as? String ?? ""
                let size = (text as NSString).size(withAttributes: [.font: font])
                return ceil(size.width) <= layer.bounds.width && ceil(size.height) <= layer.bounds.height
            }
        }
    }

    // MARK: - Rows

    private func makeRow() -> Row {
        let row = Row()
        configure(row.pid, size: 12, mono: true, align: .right, hex: theme.textSecondary)
        configure(row.name, size: 13, mono: false, align: .left, hex: SpecLiteralColor.processName)
        configure(row.cpu, size: 12, mono: true, align: .right, hex: theme.accentCPU)
        configure(row.gpu, size: 12, mono: true, align: .right, hex: theme.accentGPU)
        configure(row.memory, size: 12, mono: true, align: .right, hex: theme.accentMemory)
        for layer in row.all { root.addSublayer(layer) }
        return row
    }

    private func configure(_ layer: CATextLayer, size: CGFloat, mono: Bool,
                           align: CATextLayerAlignmentMode, hex: String) {
        layer.font = mono
            ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            : NSFont.systemFont(ofSize: size, weight: .regular)
        layer.fontSize = size
        layer.alignmentMode = align
        layer.foregroundColor = Theme.cgColor(hex: hex)
        layer.contentsScale = scale
        // §4.3.3: the Name column truncates with a middle ellipsis.
        layer.truncationMode = mono ? .none : .middle
        // Neither text nor geometry interpolates: values and their measured slots change
        // together, without a crossfade or one process moving through another's reading.
        layer.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull(),
                         "contentsScale": NSNull()]
    }

    /// Returns how many strings actually changed. §6.9: a `CATextLayer`'s string is assigned
    /// only when it differs, so a steady machine writes a handful per second, not sixty.
    private func write(_ row: Row, _ model: ProcessRowModel) -> Int {
        var changed = 0
        func set(_ layer: CATextLayer, _ value: String) {
            guard (layer.string as? String) != value else { return }
            layer.string = value
            changed += 1
        }
        set(row.pid, model.pidText)
        set(row.name, model.name)
        set(row.cpu, model.cpu)
        set(row.gpu, model.gpu)
        set(row.memory, model.memory)
        return changed
    }

    private struct RowFrames {
        let pid: CGRect
        let name: CGRect
        let cpu: CGRect
        let gpu: CGRect
        let memory: CGRect
    }

    /// §4.3.3's columns: PID · Name (flexible) · CPU · GPU · Memory.
    private func rowFrames(at index: Int) -> RowFrames {
        guard CardMetrics.finite(frame), frame.width > CardMetrics.cardPadding * 2,
              frame.height > CardMetrics.cardPadding * 2 else {
            return RowFrames(pid: .zero, name: .zero, cpu: .zero, gpu: .zero, memory: .zero)
        }
        let inner = frame.insetBy(dx: SummaryPaneView.Metrics.cardPadding,
                                  dy: SummaryPaneView.Metrics.cardPadding)
        // Rows run downward from just under the header, in a bottom-left origin space.
        let top = inner.maxY - 44
        let y = top - CGFloat(index + 1) * Columns.rowHeight

        let nameWidth = max(0, inner.width - columnWidths.reduce(0, +))
        var x = inner.minX
        let pid = CGRect(x: x, y: y, width: columnWidths[0], height: 18)
        x += columnWidths[0]
        let name = CGRect(x: x + 8, y: y, width: max(nameWidth - 16, 0), height: 18)
        x += nameWidth
        let cpu = CGRect(x: x, y: y, width: columnWidths[1], height: 18)
        x += columnWidths[1]
        let gpu = CGRect(x: x, y: y, width: columnWidths[2], height: 18)
        x += columnWidths[2]
        let memory = CGRect(x: x, y: y, width: columnWidths[3], height: 18)
        return RowFrames(pid: pid, name: name, cpu: cpu, gpu: gpu, memory: memory)
    }

    private func place(_ row: Row, at frames: RowFrames) {
        let targets = [frames.pid, frames.name, frames.cpu, frames.gpu, frames.memory]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (layer, target) in zip(row.all, targets) {
            // Remove an in-flight presentation position/bounds before setting the slot;
            // otherwise a resize can leave old movement crossing newly positioned text.
            layer.removeAllAnimations()
            layer.contentsScale = scale
            layer.frame = target
        }
        CATransaction.commit()
    }

    private func relayoutExistingRows() {
        guard !rows.isEmpty else { return }
        for (index, pid) in orderedPIDs.enumerated() {
            guard let row = rows[pid] else { continue }
            place(row, at: rowFrames(at: index))
        }
    }

    /// Gate 12: a complete rank reversal and width/scale change must preserve identities
    /// and produce nonintersecting visible slots, with no presentation animation left over.
    static func selfCheck(theme: Theme) -> [PaneAssertion] {
        let root = CALayer()
        let renderer = ProcessRowsLayer(root: root, theme: theme)
        let card = CGRect(x: 100, y: 50, width: 380, height: 320)
        let models = (0..<Columns.count).map { index in
            ProcessRowModel(pid: Int32(index + 100), pidText: String(index + 100),
                            name: "Fixture process \(index)", cpu: "10.0%", gpu: "—", memory: "64 MB")
        }
        renderer.layout(in: card, scale: 2)
        renderer.apply(models)
        let identities = renderer.rows.mapValues { ObjectIdentifier($0.name) }

        func injectMovement() {
            for row in renderer.rows.values {
                for layer in row.all {
                    for key in ["position", "bounds"] {
                        let animation = CABasicAnimation(keyPath: key)
                        animation.duration = 10
                        animation.isRemovedOnCompletion = false
                        layer.add(animation, forKey: key)
                    }
                }
            }
        }
        func validSlots(in frame: CGRect) -> Bool {
            let rects = renderer.orderedPIDs.compactMap { renderer.accessibilityRect(for: $0) }
            let layerFrames = renderer.orderedPIDs.flatMap { renderer.rows[$0]?.all.map(\.frame) ?? [] }
            return rects.count == Columns.count
                && rects.allSatisfy { CardMetrics.finite($0) && frame.contains($0) }
                && MemoryCardLayout.disjoint(rects) && MemoryCardLayout.disjoint(layerFrames)
                && renderer.rows.values.flatMap(\.all).allSatisfy { ($0.animationKeys() ?? []).isEmpty }
        }

        injectMovement()
        renderer.apply(Array(models.reversed()))
        let reversed = validSlots(in: card)
            && renderer.orderedPIDs == models.reversed().map(\.pid)
            && renderer.rows.allSatisfy { identities[$0.key] == ObjectIdentifier($0.value.name) }

        injectMovement()
        let narrow = CGRect(x: 80, y: 30, width: 808, height: 320)
        renderer.layout(in: narrow, scale: 1)
        let resized = validSlots(in: narrow)
            && renderer.rows.values.flatMap(\.all).allSatisfy { $0.contentsScale == 1 }
            && renderer.rows.allSatisfy { identities[$0.key] == ObjectIdentifier($0.value.name) }
        return [
            PaneAssertion(name: "process-summary-reversal-keeps-disjoint-slots",
                          pass: reversed, detail: "12 reversed PID rows retain identity without geometry animation"),
            PaneAssertion(name: "process-summary-resize-clears-movement-and-preserves-slots",
                          pass: resized, detail: "full-width narrow layout at 1x; disjoint text and cleared presentation animations"),
        ]
    }

    private func logIfDue(_ models: [ProcessRowModel]) {
        guard logRows, Date().timeIntervalSince(lastLog) >= 1 else { return }
        lastLog = Date()
        let pids = models.prefix(Columns.count).map { String($0.pid) }.joined(separator: ",")
        print("procrows pids=[\(pids)] moves=\(movesSinceLog) animated=0 "
              + "dur=0 strings=\(stringsSinceLog)")
        fflush(stdout)
        movesSinceLog = 0
        stringsSinceLog = 0
    }
}
