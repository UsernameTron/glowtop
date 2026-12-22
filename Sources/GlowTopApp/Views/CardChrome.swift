import AppKit
import GlowTopCore
import QuartzCore

/// §4.1's grid constants and §4.2's card chrome, shared by every pane that draws cards.
///
/// Moved out of `SummaryPaneView` in phase-10 (sub-step 2.1) by mechanical move only, so the
/// Performance pane constructs the same chrome rather than copying it. `SummaryPaneView.Metrics`
/// is a typealias onto this.
enum CardMetrics {
    static let outerPadding: CGFloat = 16
    static let gap: CGFloat = 12
    static let row1Height: CGFloat = 260
    static let tileRowHeight: CGFloat = 150
    static let memoryRowHeight: CGFloat = 280
    static let cardPadding: CGFloat = 12
    /// §4.10: the gap between a footer and the verdict word sharing its line.
    static let verdictGap: CGFloat = 8
    static let cornerRadius: CGFloat = 10

    /// §4.1's three row-1 cards are 22 / 45 / 33 % of the content width **after** the two
    /// gaps are removed, so cards plus gaps sum to exactly the content width.
    ///
    /// §4.3.1-4.3.3's `≈253 / 517 / 379` are the percentages of the *ungapped* width and
    /// are approximate by their own `≈`: laid out literally they come to 253 + 517 + 379
    /// + 24 = 1173 inside 1148 and clip 25 pt off the right edge of the process card.
    /// §4.1 is amended in sub-step 4.3 to say which reading holds.
    static func row1Widths(contentWidth: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        let usable = contentWidth - gap * 2
        return (usable * 0.22, usable * 0.45, usable * 0.33)
    }

    static func tileWidth(contentWidth: CGFloat) -> CGFloat {
        (contentWidth - gap * 2) / 3
    }

    /// §4.1: memory first, then CPU and two tile rows, with top-pinned vertical scrolling.
    static let paneHeight: CGFloat =
        outerPadding * 2 + memoryRowHeight + row1Height + 2 * tileRowHeight + 3 * gap

    /// §4.4's left axis: gridlines at 0/25/50/75/100 and their labels. The right-hand
    /// 0-110 axis is absent along with its series — §4.4 says an unavailable series takes
    /// its axis with it, because a scale beside a chart with nothing plotted against it
    /// invites the reader to map the green line onto degrees.
    static let percentGridlines: [Double] = [0, 25, 50, 75, 100]

    /// AppKit may request layout while SwiftUI is still proposing zero/tiny sizes for
    /// its key-view loop. Insetting an undersized CGRect produces CGRect.null (infinity).
    static func canLayout(_ bounds: CGRect, cards: [CGRect], minimumInnerWidth: CGFloat = 1) -> Bool {
        guard finite(bounds), bounds.width > 0, bounds.height > 0, !cards.isEmpty else { return false }
        return cards.allSatisfy {
            finite($0) && $0.width >= cardPadding * 2 + minimumInnerWidth
                && $0.height > cardPadding * 2
        }
    }

    static func finite(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.width.isFinite && rect.height.isFinite
            && rect.width >= 0 && rect.height >= 0
    }
}

/// Summary can breathe without changing Performance or Power & Freq's geometry.
enum SummaryMetrics {
    static let outerPadding: CGFloat = 16
    static let gap: CGFloat = 12
    static let row1Height: CGFloat = 320
    static let tileRowHeight: CGFloat = 180
    static let memoryRowHeight: CGFloat = 360
    static let cardPadding: CGFloat = 16
    static let verdictGap: CGFloat = 12
    static let processBreakpoint: CGFloat = 1120
    /// §4.6: eight tiles since 1.3. Six until then.
    static let tileCount = 8
    /// The pane's height at its default width: three tile rows since 1.3.
    static let paneHeight: CGFloat =
        outerPadding * 2 + memoryRowHeight + row1Height + 3 * tileRowHeight + 4 * gap
    /// The tiles that carry a Details control (§4.11), by tile index.
    static let tilesWithDetails: Set<Int> = [0, 1, 2, 4, 6, 7]

    /// §4.1's wide profile: from this content width the eight tiles sit four across in two
    /// rows and the gauges card stops growing. A 5K or 6K display reaches it; a laptop's
    /// own panel does not.
    static let wideBreakpoint: CGFloat = 1700
    /// §4.1: the gauges card's width in the wide profile. Four 22 pt meters gain nothing
    /// from more, and the CPU chart beside them does.
    static let gaugesMaxWidth: CGFloat = 320
    /// §4.1: the most one tile row grows when the viewport is taller than the document.
    /// 160 pt is what two rows need to take the spare height of a first-launch window on a
    /// 6K display (about 313 pt); at 80 pt half of it was left as an empty band.
    static let tileRowMaxGrowth: CGFloat = 160

    static func isWide(contentWidth: CGFloat) -> Bool {
        contentWidth >= wideBreakpoint
    }

    /// §4.6: which tiles share each row, by tile index, in reading order. The six tiles 1.2
    /// shipped keep the two rows and the places they had; the two 1.3 added make a third
    /// row. Tiles in a row share its width equally, so a row of two is two wide tiles.
    ///
    /// The wide profile puts all eight in two rows of four: storage, network and the two
    /// GPU readings above; power, temperature, fans and the Neural Engine below.
    static func tileRows(contentWidth: CGFloat) -> [[Int]] {
        if isWide(contentWidth: contentWidth) {
            return [[0, 1, 3, 6], [2, 5, 7, 4]]
        }
        return [[0, 1, 2], [3, 4, 5], [6, 7]]
    }

    /// §4.1: what each tile row gains from `extra` points of viewport beyond the document.
    /// Nothing below the wide profile, where the document is already taller than any
    /// viewport that width comes with.
    static func tileRowGrowth(contentWidth: CGFloat, extra: CGFloat, rows: Int) -> CGFloat {
        guard isWide(contentWidth: contentWidth), rows > 0, extra > 0 else { return 0 }
        return min(tileRowMaxGrowth, extra / CGFloat(rows))
    }

    /// The width of one tile in a row of `count`.
    static func tileWidth(contentWidth: CGFloat, inRowOf count: Int) -> CGFloat {
        let columns = CGFloat(max(1, count))
        return max(0, (contentWidth - gap * (columns - 1)) / columns)
    }

    static func row1Widths(contentWidth: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        if contentWidth < processBreakpoint {
            let usable = max(0, contentWidth - gap)
            return (usable * 0.28, usable * 0.72, contentWidth)
        }
        guard isWide(contentWidth: contentWidth) else {
            return CardMetrics.row1Widths(contentWidth: contentWidth)
        }
        // §4.1's wide profile: the gauges card is capped and the CPU card takes what it
        // gives up. The three cards and two gaps still sum to the content width.
        let usable = contentWidth - gap * 2
        let gauges = min(usable * 0.22, gaugesMaxWidth)
        let processes = usable * 0.33
        return (gauges, usable - gauges - processes, processes)
    }

    static func tileWidth(contentWidth: CGFloat) -> CGFloat {
        CardMetrics.tileWidth(contentWidth: contentWidth)
    }
}

/// The card-chrome and card-text routines `SummaryPaneView` used to own privately. A
/// namespace rather than free functions so the view's own `setText(_ key:…)` wrapper can keep
/// its name without overload ambiguity.
@MainActor
enum CardChrome {
    struct Typography {
        let title: CGFloat
        let caption: CGFloat
        let value: CGFloat
        let gap: CGFloat
        let wrapBeforeShrinking: Bool
        static let compact = Typography(title: 11, caption: 10, value: 24, gap: 8, wrapBeforeShrinking: false)
        static let summary = Typography(title: 13, caption: 12, value: 26, gap: 8, wrapBeforeShrinking: true)
    }
    struct HeaderLayout {
        let title: CGRect
        let headline: CGRect
        let height: CGFloat
    }

    /// Reserve actual text widths, moving the value below the title when needed.
    /// Compact cards can wrap a long rate without letting it enter the plot.
    static func headerLayout(in inner: CGRect, title: CATextLayer?, headline: CATextLayer?,
                             caption: Bool = false, hasDetails: Bool = false,
                             typography: Typography = .compact) -> HeaderLayout {
        let titleText = (title?.string as? String) ?? ""
        let valueText = (headline?.string as? String) ?? ""
        let titleFont = NSFont.systemFont(ofSize: typography.title, weight: .semibold)
        let titleWidth = ceil((titleText as NSString).size(withAttributes: [.font: titleFont]).width) + 8
        let defaultSize: CGFloat = caption ? typography.caption : typography.value
        var size = defaultSize
        var font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: caption ? .regular : .medium)
        var valueWidth = ceil((valueText as NSString).size(withAttributes: [.font: font]).width) + 4
        if valueWidth > inner.width && !caption && !typography.wrapBeforeShrinking {
            size = max(16, floor(defaultSize * inner.width / valueWidth))
            font = .monospacedDigitSystemFont(ofSize: size, weight: .medium)
            valueWidth = ceil((valueText as NSString).size(withAttributes: [.font: font]).width) + 4
        }
        headline?.font = font
        headline?.fontSize = size
        let wrapped = valueWidth > inner.width
        headline?.isWrapped = wrapped
        headline?.truncationMode = .none
        let lineHeight: CGFloat = typography.wrapBeforeShrinking ? ceil(size * 1.25) : (caption ? 13 : ceil(size * 1.2))
        let titleHeight: CGFloat = typography.wrapBeforeShrinking ? ceil(typography.title * 1.25) : 13
        let valueHeight = wrapped ? max(lineHeight, ceil((valueText as NSString).boundingRect(
            with: CGSize(width: inner.width, height: 100), options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]).height)) : lineHeight
        let twoRows = hasDetails || titleWidth + 8 + valueWidth > inner.width
        if twoRows {
            let height = titleHeight + typography.gap + valueHeight
            return HeaderLayout(
                title: CGRect(x: inner.minX, y: inner.maxY - titleHeight,
                              width: max(0, inner.width - (hasDetails ? (typography.wrapBeforeShrinking ? 80 : 66) : 0)), height: titleHeight),
                headline: CGRect(x: inner.minX, y: inner.maxY - height, width: inner.width, height: valueHeight),
                height: height)
        }
        return HeaderLayout(
            title: CGRect(x: inner.minX, y: inner.maxY - titleHeight,
                          width: max(0, inner.width - valueWidth - typography.gap), height: titleHeight),
            headline: CGRect(x: inner.maxX - valueWidth, y: inner.maxY - valueHeight,
                             width: valueWidth, height: valueHeight), height: max(titleHeight, valueHeight))
    }

    /// §4.2's chrome: background, 1 pt border, corner radius. The caller adds it to its root
    /// layer and keeps its own reference for theme changes.
    static func makeCardLayer(theme: Theme) -> CALayer {
        let chrome = CALayer()
        chrome.backgroundColor = Theme.cgColor(hex: theme.cardBackground)
        chrome.borderColor = Theme.cgColor(hex: theme.cardBorder)
        chrome.borderWidth = 1
        chrome.cornerRadius = CardMetrics.cornerRadius
        return chrome
    }

    static func makeTextLayer(_ string: String, size: CGFloat, weight: NSFont.Weight,
                              token: String, alignment: CATextLayerAlignmentMode,
                              tracking: CGFloat = 0, monospacedDigits: Bool = false,
                              theme: Theme) -> CATextLayer {
        let layer = CATextLayer()
        layer.string = string
        let font = monospacedDigits
            ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            : NSFont.systemFont(ofSize: size, weight: weight)
        layer.font = font
        layer.fontSize = size
        layer.foregroundColor = theme.cgColor(token)
        layer.alignmentMode = alignment
        layer.truncationMode = .middle
        // A standalone CATextLayer crossfades `contents` for 250 ms on every string change;
        // at 1 Hz that is a quarter of every second with two values legible at once.
        layer.actions = ["contents": NSNull()]
        return layer
    }

    /// §6.9: a `CATextLayer` per label whose string is set **only when it changes**, so text
    /// left the per-frame path for the same reason the meters did.
    static func setText(_ layer: CATextLayer?, _ value: String, token: String? = nil,
                        opacity: Float = 1, theme: Theme) {
        guard let layer else { return }
        if (layer.string as? String) != value { layer.string = value }
        if let token {
            let colour = theme.cgColor(token)
            if layer.foregroundColor != colour { layer.foregroundColor = colour }
        }
        if layer.opacity != opacity { layer.opacity = opacity }
    }

    /// §4.8 applied to one card's three text layers. `headlineToken` overrides the card's
    /// own accent for a live headline (Summary's process count is a `textTertiary` caption).
    static func applyCardText(_ card: CardModel, headline: CATextLayer?, footer: CATextLayer?,
                              unavailable: CATextLayer?, theme: Theme,
                              headlineToken: String? = nil) {
        // §4.8: warming is `···`, unavailable is `—`, stalled holds the last value at 35 %.
        let dimmed: Float = card.state == .stalled ? 0.35 : 1
        let live = card.state == .live || card.state == .stalled
        let token = !live ? "textDisabled" : (headlineToken ?? card.colorToken)
        setText(headline, card.headline, token: token, opacity: dimmed, theme: theme)
        setText(footer, card.footer, token: "textTertiary", opacity: dimmed, theme: theme)
        let availability: String
        switch card.state {
        case .live: availability = ""
        case .warming: availability = "Waiting for readings"
        case .stalled: availability = "Last reading · not updating"
        case .unavailable(let reason):
            availability = reason == "permission denied"
                ? "Permission denied" : "Unavailable · \(reason)"
        }
        setText(unavailable, availability, token: "textSecondary", theme: theme)
    }
}
