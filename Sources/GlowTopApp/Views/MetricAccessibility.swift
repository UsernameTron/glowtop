import AppKit
import GlowTopCore
import QuartzCore

/// SPEC.md §4.11: retained accessibility counterparts for the layer-drawn cards.
/// Native parent-space geometry follows AppKit's view/window conversion on every AX query.
@MainActor
final class MetricAXElement: NSAccessibilityElement {}

@MainActor
final class MetricAccessibility {
    struct Value {
        let id: String
        let label: String
        let value: String
        var help: String = ""
        var rect: CGRect = .zero
    }

    struct Card {
        let id: String
        let label: String
        let rect: CGRect
        let values: [Value]
        var button: NSButton?
        var additionalButtons: [NSButton] = []
    }

    private weak var host: NSView?
    private let namespace: String
    private var elements: [String: MetricAXElement] = [:]
    private var lastUpdated: ContinuousClock.Instant?
    private(set) var groups: [MetricAXElement] = []

    init(host: NSView, namespace: String) {
        self.host = host
        self.namespace = namespace
        host.setAccessibilityElement(true)
        host.setAccessibilityRole(.group)
        host.setAccessibilityLabel(namespace)
    }

    /// Content is coalesced to 1 Hz. Geometry can be refreshed without changing values.
    func update(_ cards: [Card], now: ContinuousClock.Instant = .now, force: Bool = false) {
        let refresh = force || (lastUpdated.map { $0.duration(to: now) >= .seconds(1) } ?? true)
        var currentIDs = Set<String>()
        var nextGroups: [MetricAXElement] = []
        for card in cards {
            let group = element(card.id, role: .group, parent: host)
            currentIDs.insert(card.id)
            group.setAccessibilityFrameInParentSpace(card.rect)
            if refresh || group.accessibilityLabel() == nil { group.setAccessibilityLabel(card.label) }
            var children: [Any] = []
            for metric in card.values {
                let id = card.id + "." + metric.id
                let value = element(id, role: .staticText, parent: group)
                currentIDs.insert(id)
                let hostRect = metric.rect == .zero ? card.rect : metric.rect
                value.setAccessibilityFrameInParentSpace(hostRect.offsetBy(dx: -card.rect.minX,
                                                                           dy: -card.rect.minY))
                if refresh || value.accessibilityValue() == nil {
                    value.setAccessibilityLabel(metric.label)
                    value.setAccessibilityValue(Self.spoken(metric.value))
                    value.setAccessibilityHelp(metric.help)
                }
                children.append(value)
            }
            if let button = card.button {
                button.setAccessibilityParent(group)
                children.append(button)
            }
            for button in card.additionalButtons {
                button.setAccessibilityParent(group)
                children.append(button)
            }
            group.setAccessibilityChildren(children)
            nextGroups.append(group)
        }
        // Retain stable objects across changes in order and value, including process rows.
        elements = elements.filter { currentIDs.contains($0.key) }
        groups = nextGroups
        host?.setAccessibilityChildren(groups)
        if refresh { lastUpdated = now }
        // Deliberately no valueChanged/announcement notification on the sample path.
    }

    private func element(_ id: String, role: NSAccessibility.Role, parent: Any?) -> MetricAXElement {
        if let existing = elements[id] { return existing }
        let element = MetricAXElement()
        element.setAccessibilityElement(true)
        element.setAccessibilityRole(role)
        element.setAccessibilityIdentifier(namespace + "." + id)
        element.setAccessibilityParent(parent)
        elements[id] = element
        return element
    }

    static func state(_ state: CardState) -> String {
        switch state {
        case .live: return "Current reading"
        case .warming: return "Waiting for first reading"
        case .stalled: return "Readings are stale"
        case .unavailable(let reason):
            return reason == "permission denied"
                ? "Permission denied. \(reason)" : "Unavailable. \(reason)"
        }
    }

    static func value(_ value: String, state: CardState) -> String {
        switch state {
        case .live: return value
        case .stalled: return "Last reading: \(value). Readings are stale"
        case .warming, .unavailable: return Self.state(state)
        }
    }

    static func cardValues(_ card: CardModel, chart: String = "") -> [Value] {
        var values = [
            Value(id: "reading", label: "Reading", value: value(card.headline, state: card.state)),
            Value(id: "status", label: "Status",
                  value: [card.verdict?.text, state(card.state)].compactMap { $0 }.joined(separator: ". "))
        ]
        if !card.footer.isEmpty { values.append(Value(id: "supporting", label: "Details", value: card.footer)) }
        if !card.explanation.isEmpty {
            values.append(Value(id: "explanation", label: "Explanation", value: card.explanation))
        }
        if !chart.isEmpty { values.append(Value(id: "history", label: "Chart", value: chart)) }
        return values
    }

    static func spoken(_ value: String) -> String {
        if value.trimmingCharacters(in: .whitespacesAndNewlines) == "—" { return "Unavailable" }
        var result = value
        for (source, replacement) in [
            // §5.6.3's mark on an estimated power figure, said as a word.
            (#"~(?=\d)"#, "about "),
            // Link speeds are bits, and the lower-case b is the only thing that says so.
            (#"\bGb/s\b"#, "gigabits per second"), (#"\bMb/s\b"#, "megabits per second"),
            (#"\bkb/s\b"#, "kilobits per second"),
            (#"(?<=\d)[\s\u00A0]+b/s\b"#, " bits per second"),
            (#"(?<=\d)[\s\u00A0]+rpm\b"#, " revolutions per minute"),
            (#"\bGB/s\b"#, "gigabytes per second"), (#"\bMB/s\b"#, "megabytes per second"),
            (#"\bKB/s\b"#, "kilobytes per second"), (#"\bB/s\b"#, "bytes per second"),
            (#"(?<=\d)[\s\u00A0]+GHz\b"#, " gigahertz"),
            (#"(?<=\d)[\s\u00A0]+MHz\b"#, " megahertz"),
            (#"(?<=\d)[\s\u00A0]+mW\b"#, " milliwatts"),
            (#"(?<=\d)[\s\u00A0]+W\b"#, " watts"),
            (#"(?<=\d)[\s\u00A0]+°C\b"#, " degrees Celsius"),
            (#"(?<=\d)[\s\u00A0]+GB\b"#, " gigabytes"),
            (#"(?<=\d)[\s\u00A0]+MB\b"#, " megabytes"),
            (#"(?<=\d)[\s\u00A0]+KB\b"#, " kilobytes"),
            (#"(?<=\d)[\s\u00A0]+B\b"#, " bytes"),
            ("%", " percent"), ("↓", "Receiving "), ("↑", "Sending "), ("·", ". ")
        ] { result = result.replacingOccurrences(of: source, with: replacement, options: .regularExpression) }
        return result
    }

    /// Actual AX tree assertions, separate from the live VoiceOver navigation check.
    func selfCheck(expectedCards: Int) -> [PaneAssertion] {
        let exposedGroups = (host?.accessibilityChildren() ?? []).compactMap { $0 as? MetricAXElement }
        let childValues = exposedGroups.flatMap { $0.accessibilityChildren() ?? [] }
            .compactMap { $0 as? MetricAXElement }
        let allHaveValues = childValues.allSatisfy {
            !($0.accessibilityLabel() ?? "").isEmpty
                && !(($0.accessibilityValue() as? String) ?? "").isEmpty
        }
        let ids = childValues.compactMap { $0.accessibilityIdentifier() }
        return [
            PaneAssertion(name: "accessible-card-groups",
                          pass: exposedGroups.count == expectedCards && exposedGroups.count == groups.count,
                          detail: "groups=\(exposedGroups.count)"),
            PaneAssertion(name: "accessible-metric-values",
                          pass: !childValues.isEmpty && allHaveValues && Set(ids).count == ids.count,
                          detail: "readable_values=\(childValues.count)"),
            PaneAssertion(name: "accessible-card-geometry",
                          pass: exposedGroups.allSatisfy { $0.accessibilityFrame().width > 0 && $0.accessibilityFrame().height > 0 },
                          detail: "nonempty card frames")
        ]
    }

    static func stateSelfCheck() -> [PaneAssertion] {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        let bridge = MetricAccessibility(host: host, namespace: "State fixture")
        let clock = ContinuousClock().now
        let states: [CardState] = [.live, .unavailable(reason: "unsupported on this Mac"),
                                   .stalled, .unavailable(reason: "permission denied"), .warming]
        var first: MetricAXElement?
        var retainedIdentity = true
        var readings: [String] = []
        for (index, state) in states.enumerated() {
            bridge.update([.init(id: "neural", label: "Neural Engine", rect: host.bounds,
                                 values: [.init(id: "power", label: "Power",
                                                value: value("0 mW", state: state))])],
                          now: clock.advanced(by: .seconds(index)), force: true)
            let child = bridge.groups[0].accessibilityChildren()?.first as? MetricAXElement
            if let first { retainedIdentity = retainedIdentity && child === first }
            else { first = child }
            readings.append((child?.accessibilityValue() as? String) ?? "")
        }
        let movedRect = CGRect(x: 40, y: 20, width: 320, height: 60)
        let lastUpdate = clock.advanced(by: .seconds(4))
        let movingCard = Card(id: "neural", label: "Neural Engine", rect: movedRect,
                             values: [.init(id: "power", label: "Power", value: "4 mW")])
        bridge.update([movingCard], now: lastUpdate.advanced(by: .milliseconds(500)))
        let throttled = (first?.accessibilityValue() as? String) == readings.last
        let geometryUpdated = first?.accessibilityFrame() == movedRect
        bridge.update([movingCard], now: lastUpdate.advanced(by: .seconds(1)))
        let refreshed = (first?.accessibilityValue() as? String) == "4 milliwatts"

        // A real, hidden AppKit window verifies coordinate conversion after scrolling.
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 400, height: 150),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 150))
        host.frame.size.height = 600
        scroll.documentView = host
        window.contentView = scroll
        let initialScreenFrame = first?.accessibilityFrame()
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 200))
        let scrolledFrame = first?.accessibilityFrame()
        let expectedFrame = window.convertToScreen(host.convert(movedRect, to: nil))
        let followsScroll = scrolledFrame == expectedFrame && initialScreenFrame != scrolledFrame
        window.close()
        var newUnits = spoken("10 Gb/s link") == "10 gigabits per second link"
        newUnits = newUnits && spoken("866.7 Mb/s link") == "866.7 megabits per second link"
        newUnits = newUnits && spoken("1320 rpm") == "1320 revolutions per minute"
        newUnits = newUnits && spoken("1.2 GB/s") == "1.2 gigabytes per second"
        let estimateSpoken = spoken("~19.7 W") == "about 19.7 watts"
            && spoken("CPU ~19.5 W").hasSuffix("about 19.5 watts")
            && spoken("19.7 W") == "19.7 watts"
        return [
            PaneAssertion(name: "accessible-link-and-fan-units-are-spoken", pass: newUnits,
                          detail: "bits are not read as bytes; rpm is spelled out"),
            PaneAssertion(name: "accessible-estimated-power-is-spoken-as-about", pass: estimateSpoken,
                          detail: "the mark on an estimated power figure is read as a word"),
            PaneAssertion(name: "accessible-states-distinguish-zero",
                          pass: readings[0] == "0 milliwatts"
                            && readings[1].contains("Unavailable")
                            && !readings[1].contains("0 milliwatts")
                            && readings[2].contains("stale")
                            && readings[3].contains("Permission denied")
                            && readings[4].contains("Waiting"),
                          detail: "zero, unavailable, stale, permission, warming"),
            PaneAssertion(name: "accessible-values-preserve-identity",
                          pass: retainedIdentity, detail: "same AX element across state transitions"),
            PaneAssertion(name: "accessible-values-coalesced-with-live-geometry",
                          pass: throttled && refreshed && geometryUpdated && followsScroll,
                          detail: "values update at 1 Hz; live screen frames follow layout and scroll"),
            PaneAssertion(name: "accessible-unconfirmed-permission-is-unavailable",
                          pass: state(.unavailable(reason: "channel missing; permissions unknown"))
                            .hasPrefix("Unavailable."),
                          detail: "only a confirmed permission-denied reason is announced as denied"),
            PaneAssertion(name: "accessible-spoken-units-and-unavailable",
                          pass: !spoken("R reading · W writing").contains("watts")
                            && spoken("R reading · W writing").contains("W writing")
                            && spoken("63.3\u{00A0}°C") == "63.3 degrees Celsius"
                            && spoken("4\u{00A0}mW") == "4 milliwatts"
                            && spoken("5\u{00A0}W") == "5 watts"
                            && spoken("12\u{00A0}GB") == "12 gigabytes"
                            && spoken("—") == "Unavailable",
                          detail: "numeric units include nonbreaking spaces; W writing is not watts")
        ]
    }
}

/// A real AppKit control, reachable by keyboard and accessibility, instead of a painted label.
@MainActor
final class MetricDetailsControl: NSObject {
    let button = MetricDetailsButton(title: "Details", target: nil, action: nil)
    private let popover = NSPopover()
    private let content = MetricDetailsController()
    private var lastRefresh: ContinuousClock.Instant?
    private(set) var text = ""

    init(host: NSView, label: String) {
        super.init()
        button.target = self
        button.action = #selector(toggle)
        button.bezelStyle = .roundRect
        button.controlSize = .small
        button.font = .systemFont(ofSize: 10)
        button.setAccessibilityLabel("\(label) details")
        button.setAccessibilityIdentifier("details." + label)
        host.addSubview(button)
        popover.behavior = .transient
        popover.contentViewController = content
        popover.contentSize = NSSize(width: 440, height: 340)
        content.onClose = { [weak self] in self?.popover.performClose(nil) }
    }

    func update(_ text: String, now: ContinuousClock.Instant = .now) {
        self.text = text
        button.isEnabled = !text.isEmpty
        // A closed popover shows nothing, so nothing is written to it: `toggle()` fills it
        // on opening. Every closed popover was otherwise loading its view and comparing
        // its text once a second.
        guard popover.isShown else { return }
        guard lastRefresh.map({ $0.duration(to: now) >= .seconds(1) }) ?? true else { return }
        content.update(text)
        lastRefresh = now
    }

    /// The name the control is spoken under: `<name> details`. The identifier stays the
    /// one given at creation, so a test can find the control whatever the mode.
    func setSpokenName(_ name: String) {
        let label = "\(name) details"
        if button.accessibilityLabel() != label { button.setAccessibilityLabel(label) }
    }

    @objc private func toggle() {
        if popover.isShown { popover.performClose(button); return }
        content.update(text)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        content.view.window?.makeFirstResponder(content.textView)
    }

    func selfCheck() -> PaneAssertion {
        content.loadViewIfNeeded()
        content.update(text)
        return PaneAssertion(name: "accessible-selectable-details",
                             pass: button.isEnabled && content.textView.isSelectable
                                && !content.textView.isEditable
                                && button.acceptsFirstResponder && button.canBecomeKeyView
                                && content.textView.string == text
                                && !(button.accessibilityLabel() ?? "").isEmpty,
                             detail: "native button and selectable text")
    }

    static func scrollingSelfCheck() -> [PaneAssertion] {
        let controller = MetricDetailsController()
        controller.loadViewIfNeeded()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 440, height: 340),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = controller.view
        let text = (1...30).map {
            "Paragraph \($0): The measured power describes only the Neural Engine. "
                + "Other AI processing and workload attribution are outside this reading."
        }.joined(separator: "\n\n")
        controller.update(text)
        let textView = controller.textView
        let scroll = textView.enclosingScrollView!
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        let textHeight = (textView.layoutManager?.usedRect(for: textView.textContainer!).height ?? 0)
            + 2 * textView.textContainerInset.height
        textView.scrollRangeToVisible(NSRange(location: (text as NSString).length, length: 0))
        let reachedEnd = textView.frame.height >= textHeight - 1
            && scroll.contentView.bounds.origin.y > 0
            && textView.visibleRect.maxY >= textHeight - 1
        let origin = scroll.contentView.bounds.origin
        let selection = NSRange(location: 24, length: 12)
        textView.setSelectedRange(selection)
        controller.update(text + "\n\nUpdated sample age: 0.4 seconds.")
        let retainedPosition = abs(scroll.contentView.bounds.origin.y - origin.y) < 1
            && textView.selectedRange() == selection
        window.close()
        return [
            PaneAssertion(name: "details-scroll-reaches-final-paragraph", pass: reachedEnd,
                          detail: "document=\(Int(textView.frame.height)) text=\(Int(textHeight))"),
            PaneAssertion(name: "details-refresh-preserves-reading-position", pass: retainedPosition,
                          detail: "selection and scroll origin survive updated source text")
        ]
    }

    func exportPNG(to path: String) {
        content.loadViewIfNeeded()
        content.update(text)
        content.view.frame = NSRect(x: 0, y: 0, width: 440, height: 340)
        content.view.layoutSubtreeIfNeeded()
        guard let bitmap = content.view.bitmapImageRepForCachingDisplay(in: content.view.bounds) else { return }
        content.view.cacheDisplay(in: content.view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
        do { try data.write(to: URL(fileURLWithPath: path)) }
        catch { print("selfcheck details png FAILED: \(error)") }
    }
}

@MainActor
final class MetricDetailsButton: NSButton {
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { isEnabled && !isHidden }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { scrollToVisible(bounds) }
        return accepted
    }

    override func keyDown(with event: NSEvent) {
        let modified = !event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        if isEnabled && !modified && [49, 36, 76].contains(event.keyCode) {
            // Space/Return belongs to this focused control, not the pane's pause shortcut.
            performClick(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    static func keyboardSelfCheck() -> PaneAssertion {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 80),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let recorder = DetailsActionRecorder()
        let button = MetricDetailsButton(title: "Details", target: recorder,
                                         action: #selector(DetailsActionRecorder.open(_:)))
        button.frame = CGRect(x: 20, y: 20, width: 70, height: 22)
        window.contentView?.addSubview(button)
        let focused = window.makeFirstResponder(button) && window.firstResponder === button
        for (keyCode, characters) in [(UInt16(49), " "), (UInt16(36), "\r")] {
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                           timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                           characters: characters, charactersIgnoringModifiers: characters,
                                           isARepeat: false, keyCode: keyCode) {
                button.keyDown(with: event)
            }
        }
        window.close()
        return PaneAssertion(name: "focused-details-space-and-return",
                             pass: focused && recorder.opens == 2,
                             detail: "focused native button activates for Space and Return")
    }

    static func focusVisibilitySelfCheck() -> PaneAssertion {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 220, height: 140),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        let document = NSView(frame: CGRect(x: 0, y: 0, width: 220, height: 700))
        let button = MetricDetailsButton(title: "Details", target: nil, action: nil)
        button.frame = CGRect(x: 20, y: 20, width: 70, height: 22)
        document.addSubview(button)
        scroll.documentView = document
        window.contentView = scroll
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 560))
        scroll.reflectScrolledClipView(scroll.contentView)
        let beganOutside = !scroll.documentVisibleRect.intersects(button.frame)
        let focused = window.makeFirstResponder(button) && window.firstResponder === button
        let revealed = scroll.documentVisibleRect.contains(button.frame)
        window.close()
        return PaneAssertion(name: "focused-details-scrolls-into-view",
                             pass: beganOutside && focused && revealed,
                             detail: "keyboard focus reveals a button below a clipped pane")
    }
}

@MainActor
private final class DetailsActionRecorder: NSObject {
    var opens = 0
    @objc func open(_ sender: Any?) { opens += 1 }
}

@MainActor
private final class MetricDetailsController: NSViewController {
    let textView = NSTextView()
    var onClose: (() -> Void)?

    override func loadView() {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 340))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        textView.frame = scroll.bounds
        textView.autoresizingMask = [.width]
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 13)
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 16, height: 16)
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel("Measurement details")
        scroll.documentView = textView
        view = scroll
    }

    func update(_ text: String) {
        loadViewIfNeeded()
        guard textView.string != text else { return }
        let selection = textView.selectedRange()
        let scroll = textView.enclosingScrollView
        let origin = scroll?.contentView.bounds.origin
        textView.string = text
        // New age/status text must not move keyboard focus, lose a selection, or
        // jump back to the top while someone reads or copies the open details.
        let length = (text as NSString).length
        let location = min(selection.location, length)
        textView.setSelectedRange(NSRange(location: location,
                                         length: min(selection.length, length - location)))
        if let origin {
            scroll?.contentView.scroll(to: origin)
            if let scroll { scroll.reflectScrolledClipView(scroll.contentView) }
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onClose?()
    }
}

/// Pressure is categorical; its historical colors never describe allocated byte quantities.
@MainActor
final class MemoryPressureStrip: CALayer {
    enum Style { case neutral, memoryAccent }

    private struct Span {
        let left: Double
        var right: Double
        let state: MemoryPressureState
        let token: String
    }

    private var bands: [CALayer] = []
    private(set) var renderedTokens: [String] = []

    override init() {
        super.init()
        masksToBounds = true
        actions = ["bounds": NSNull(), "position": NSNull()]
    }

    nonisolated override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    func apply(_ points: [MemoryPressurePoint], endingAt: ContinuousClock.Instant?, theme: Theme,
               style: Style = .neutral) {
        let end = endingAt ?? points.last?.observedAt
        let recent = Self.recent(points, endingAt: end)
        func token(_ point: MemoryPressurePoint) -> String {
            style == .memoryAccent && point.state == .comfortable ? "accentMemory" : point.colorToken
        }
        renderedTokens = recent.map(token)
        var spans: [Span] = []
        for (index, point) in recent.enumerated() {
            guard point.state.isKnown, let end else { continue }
            let age = seconds(point.observedAt.duration(to: end))
            // Memory samples arrive at 10 Hz, or 1 Hz while occluded. Never stretch the
            // final known state across a sampler stall (both cadences have a 2 s deadline).
            let followingAge = index + 1 < recent.count
                ? seconds(recent[index + 1].observedAt.duration(to: end)) : 0
            let nextAge = max(followingAge, max(age - 2, 0))
            let left = max(0, min(1, 1 - age / 60))
            let right = max(left, min(1, 1 - nextAge / 60))
            // Consecutive readings of the same state form one solid span. Hundreds of
            // fractional layer edges otherwise look like a gray barcode. A missing
            // observation or a >2 s stall still leaves its original temporal gap.
            if let last = spans.last, last.state == point.state, last.right == left {
                spans[spans.count - 1].right = right
            } else {
                spans.append(Span(left: left, right: right, state: point.state, token: token(point)))
            }
        }
        while bands.count < spans.count {
            let band = CALayer()
            band.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull()]
            addSublayer(band)
            bands.append(band)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, band) in bands.enumerated() {
            guard index < spans.count else { band.isHidden = true; continue }
            let span = spans[index]
            band.isHidden = false
            band.frame = CGRect(x: bounds.width * span.left, y: 0,
                                width: max(1, bounds.width * (span.right - span.left)), height: bounds.height)
            band.backgroundColor = theme.cgColor(span.token)
            band.opacity = style == .memoryAccent && span.state == .comfortable ? 0.7 : 1
        }
        CATransaction.commit()
    }

    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private static func recent(_ points: [MemoryPressurePoint],
                               endingAt: ContinuousClock.Instant?) -> [MemoryPressurePoint] {
        guard let endingAt else { return [] }
        return points.filter {
            $0.observedAt <= endingAt && $0.observedAt.duration(to: endingAt) <= .seconds(60)
        }
    }

    static func summary(_ points: [MemoryPressurePoint], endingAt: ContinuousClock.Instant? = nil) -> String {
        guard let end = endingAt ?? points.last?.observedAt else {
            return "Memory pressure history is not available yet."
        }
        let recent = recent(points, endingAt: end)
        guard !recent.isEmpty else { return "No memory pressure readings in the last minute." }
        var states: [String] = []
        for point in recent where states.last != point.label { states.append(point.label) }
        let tailGap = recent.last.map { $0.observedAt.duration(to: end) > .seconds(2) } ?? false
        let innerGap = zip(recent, recent.dropFirst()).contains {
            $0.0.observedAt.duration(to: $0.1.observedAt) > .seconds(2)
        }
        let missing = recent.contains {
            switch $0.state {
            case .comfortable, .warning, .critical: false
            default: true
            }
        }
        let prefix = states.count > 12 ? "Most recent states: " : ""
        return "Memory pressure over the last minute. " + prefix
            + states.suffix(12).joined(separator: ", then ") + "."
            + (tailGap || innerGap || missing ? " Gaps indicate missing or stale readings." : "")
    }

    static func selfCheck(theme: Theme) -> [PaneAssertion] {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 10))
        view.wantsLayer = true
        let strip = MemoryPressureStrip()
        strip.frame = view.bounds
        view.layer?.addSublayer(strip)
        let now = ContinuousClock().now
        let states: [MemoryPressureState] = [.comfortable, .warning, .critical, .unknown, .comfortable]
        let points = (0..<50).map { index in
            MemoryPressurePoint(observedAt: now.advanced(by: .seconds(-60 + index)), state: states[index / 10])
        }
        strip.apply(points, endingAt: now, theme: theme)
        guard let (context, scan) = renderPaneOffscreen(view, width: 600, height: 10) else {
            return [.init(name: "pressure-history-colors", pass: false, detail: "no bitmap")]
        }
        let warning = scan.hits(in: CGRect(x: 105, y: 0, width: 90, height: 10),
                                ofHex: theme.warning, tolerance: 10)
        let critical = scan.hits(in: CGRect(x: 205, y: 0, width: 90, height: 10),
                                 ofHex: theme.critical, tolerance: 10)
        let endGap = scan.hits(in: CGRect(x: 550, y: 0, width: 45, height: 10),
                               ofHex: theme.textSecondary, tolerance: 10)
        _ = context
        let spoken = summary([
            MemoryPressurePoint(observedAt: now.advanced(by: .seconds(-100)), state: .critical),
            MemoryPressurePoint(observedAt: now.advanced(by: .seconds(-4)), state: .comfortable)
        ], endingAt: now)
        let neutralTokens = strip.renderedTokens
        strip.apply(points, endingAt: now, theme: theme, style: .memoryAccent)
        let visibleBands = strip.bands.filter { !$0.isHidden }
        let coherentStyle = visibleBands.count == 4
            && visibleBands.first?.backgroundColor == theme.cgColor("accentMemory")
            && visibleBands[1].backgroundColor == theme.cgColor("warning")
            && visibleBands[2].backgroundColor == theme.cgColor("critical")
            && !visibleBands.contains { $0.frame.intersects(CGRect(x: 310, y: 0, width: 80, height: 10)) }
            && !visibleBands.contains { $0.frame.intersects(CGRect(x: 550, y: 0, width: 45, height: 10)) }
        return [.init(name: "pressure-history-colors",
                      pass: warning > 0 && critical > 0 && endGap == 0
                        && neutralTokens == points.map(\.colorToken),
                      detail: "historical warning=\(warning) critical=\(critical); stale end stays blank"),
                .init(name: "pressure-history-solid-spans-preserve-gaps-and-alerts",
                      pass: coherentStyle,
                      detail: "comfortable uses memory accent; contiguous states merge; unknown and stale intervals stay empty"),
                .init(name: "pressure-history-spoken-window",
                      pass: !spoken.contains(MemoryPressureState.critical.label)
                        && spoken.contains(MemoryPressureState.comfortable.label)
                        && spoken.contains("Gaps"),
                      detail: "spoken history uses the same 60-second window and reports stale gaps")]
    }
}
