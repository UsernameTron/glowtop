import AppKit
import GlowTopCore

/// Hosts §14.10's Performance pane and drives it from the store.
///
/// Mirrors `SummaryPaneController` — the same 100 ms loop, the same one-hop
/// `summaryFrames()`, the same `isVisible` gate on layer writes — and differs in four
/// deliberate ways: the view fills the viewport and scrolls below its legible minimum;
/// the projection is `PerformanceModel.project`; it writes nothing SwiftUI
/// observes (§4.7's status bar stays Summary's, like every other non-Summary pane); and
/// ⇧⌘F is ignored because this pane has no FPS overlay.
///
/// It asks the store to sample nothing of its own: §3.3 exempts Summary's providers from
/// suspension, and every number this pane draws comes from those providers.
@MainActor
final class PerformancePaneController: NSViewController, PaneController {
    private let store: MetricStore
    private let state: AppState
    private var task: Task<Void, Never>?
    private var paneView: PerformancePaneView!

    /// §3.3. Whether this pane is the one installed in `PaneHostView`. Written by the host's
    /// visibility hooks; `paneView.isOccluded` is the gate that fires in steady state.
    private var isVisible = false

    init(store: MetricStore, state: AppState) {
        self.store = store
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    /// §6.2. `isOccluded`'s `didSet` pauses the pane's display link.
    func paneDidChangeOcclusion(_ occluded: Bool) {
        paneView?.isOccluded = occluded
    }

    // §3.3. Declared in the type body, not an extension — an extension method would not
    // satisfy the protocol witness through `any PaneController` and the default no-op would
    // win (`SummaryPaneController`'s own comment records the failure: one frame, then frozen).
    func paneDidBecomeVisible() { isVisible = true }
    func paneDidResignVisible() { isVisible = false }

    /// Preserve readable chart/header bands at short window heights.
    override func loadView() {
        let paneView = PerformancePaneView(frame: .zero)
        self.paneView = paneView
        view = Self.makeScrollView(hosting: paneView)
    }

    static func makeScrollView(hosting paneView: PerformancePaneView) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        let clipView = PerformanceTopPinnedClipView()
        clipView.drawsBackground = false
        scrollView.contentView = clipView
        paneView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = paneView
        let minimum = paneView.heightAnchor.constraint(
            greaterThanOrEqualToConstant: paneView.minimumDocumentHeight(forWidth: 1172)
        )
        paneView.minimumDocumentHeightConstraint = minimum
        let fill = paneView.heightAnchor.constraint(equalTo: clipView.heightAnchor)
        fill.priority = .defaultLow
        NSLayoutConstraint.activate([
            paneView.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            paneView.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            paneView.topAnchor.constraint(equalTo: clipView.topAnchor),
            paneView.heightAnchor.constraint(greaterThanOrEqualTo: clipView.heightAnchor),
            minimum, fill
        ])
        return scrollView
    }

    static func scrollingSelfCheck() -> [PaneAssertion] {
        let pane = PerformancePaneView(frame: .zero)
        pane.apply(PerformanceModel.project(selfCheckFrames()), sampledAt: nil, interval: SampleRate.hz10)
        let scroll = makeScrollView(hosting: pane)
        var minimumsHold = true
        var fillsTallViewport = true
        var topPinned = true
        for size in [CGSize(width: 840, height: 540), CGSize(width: 1172, height: 778),
                     CGSize(width: 1660, height: 980), CGSize(width: 840, height: 540)] {
            scroll.frame = CGRect(origin: .zero, size: size)
            scroll.layoutSubtreeIfNeeded()
            scroll.tile()
            pane.needsLayout = true
            scroll.layoutSubtreeIfNeeded()
            let minimum = pane.minimumDocumentHeight(forWidth: pane.bounds.width)
            let viewport = scroll.contentView.bounds.height
            minimumsHold = minimumsHold && pane.bounds.height >= minimum - 1
                && pane.cardFrames()[1].height >= PerformancePaneView.minimumCPUHeight
                && pane.cardFrames()[2].height >= PerformancePaneView.minimumMemoryHeight
            if viewport >= minimum {
                fillsTallViewport = fillsTallViewport && abs(pane.bounds.height - viewport) < 1
            }
            // A new viewport initially reveals the top, even though the document draws
            // in bottom-left coordinates. Reset the viewport before measuring each resize.
            pane.scrollToVisible(CGRect(x: 0, y: pane.bounds.maxY - 1, width: 1, height: 1))
            let inScroll = pane.convert(pane.bounds, to: scroll)
            let gapAbove = scroll.isFlipped ? inScroll.minY : scroll.bounds.height - inScroll.maxY
            topPinned = topPinned && abs(gapAbove) < 1
        }
        return [
            PaneAssertion(name: "perf-scroll-preserves-chart-minimums", pass: minimumsHold,
                          detail: "short/default/wide and resize back preserve 180pt CPU and 240pt memory"),
            PaneAssertion(name: "perf-scroll-fills-tall-viewport", pass: fillsTallViewport,
                          detail: "extra viewport height is shared by the two charts"),
            PaneAssertion(name: "perf-scroll-top-pinned", pass: topPinned,
                          detail: "core grid remains the top of the scrolling document")
        ]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        start()
    }

    private func start() {
        guard task == nil else { return }
        let store = store
        let state = state
        let paneView = paneView!

        // §3.5's Space and ⌘R are global, not Summary's; ⇧⌘F is not handled here because
        // this pane draws no overlay (§6.7's counter still prints to stdout).
        paneView.onKey = { [weak paneView] action in
            switch action {
            case .pause:
                state.paused.toggle()
                paneView?.isPaused = state.paused
                let paused = state.paused
                Task {
                    if paused { await store.pause() } else { await store.resume() }
                }
            case .forceSample:
                Task { await store.forceSample() }
            }
        }

        task = Task { [weak paneView] in
            var tick = 0
            while !Task.isCancelled {
                // 100 ms always, with a divisor when hidden — never a longer sleep
                // (`SummaryPaneController`'s reason).
                try? await Task.sleep(for: .milliseconds(100))
                guard let paneView else { return }
                tick += 1

                // §3.3 / §6.2. Hidden or occluded, nine ticks in ten do nothing.
                let hidden = !isVisible || paneView.isOccluded
                if hidden && tick % 10 != 0 { continue }

                // One hop, the same one Summary takes.
                let frames = await store.summaryFrames()
                let model = PerformanceModel.project(frames, paused: state.paused, mode: state.displayMode)

                if isVisible {
                    paneView.apply(model, sampledAt: frames.cpu.sampledAt,
                                   interval: frames.cpu.interval)
                }
            }
        }
    }

    deinit {
        task?.cancel()
    }
}

private final class PerformanceTopPinnedClipView: NSClipView {
    override var isFlipped: Bool { true }
}
