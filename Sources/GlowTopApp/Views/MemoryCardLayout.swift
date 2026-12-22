import CoreGraphics

/// Reserved vertical bands for memory's distinct overview and history presentations.
/// All text and graphics consume these bands rather than choosing independent offsets.
enum MemoryCardLayout {
    static let gap: CGFloat = 8

    /// Coordinates are unflipped; `top` is measured down from the rectangle's top edge.
    static func band(in rect: CGRect, top: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: rect.maxY - top - height,
               width: max(0, rect.width), height: max(0, height))
    }

    static func disjoint(_ rects: [CGRect]) -> Bool {
        for (index, rect) in rects.enumerated() {
            guard rect.origin.x.isFinite, rect.origin.y.isFinite,
                  rect.width.isFinite, rect.height.isFinite,
                  rect.width >= 0, rect.height >= 0 else { return false }
            for other in rects.dropFirst(index + 1) {
                let intersection = rect.intersection(other)
                if !intersection.isNull, intersection.width > 0, intersection.height > 0 { return false }
            }
        }
        return true
    }

    struct History {
        let title: CGRect
        let details: CGRect
        let headline: CGRect
        let legend: CGRect
        let plot: CGRect
        let pressureLabel: CGRect
        let pressureStrip: CGRect
        let footer: CGRect

        init(inner: CGRect) {
            let header = MemoryCardLayout.band(in: inner, top: 0, height: 20)
            details = CGRect(x: header.maxX - 58, y: header.minY, width: 58, height: 20)
            title = CGRect(x: header.minX, y: header.minY,
                           width: max(0, header.width - 66), height: 20)
            headline = MemoryCardLayout.band(in: inner, top: 28, height: 26)
            legend = MemoryCardLayout.band(in: inner, top: 62, height: 14)
            let chartTop = inner.maxY - 84
            plot = CGRect(x: inner.minX, y: inner.minY + 44,
                          width: inner.width, height: max(0, chartTop - inner.minY - 44))
            pressureLabel = CGRect(x: inner.minX, y: inner.minY + 22,
                                   width: min(184, inner.width), height: 14)
            pressureStrip = CGRect(x: pressureLabel.maxX + MemoryCardLayout.gap,
                                   y: inner.minY + 23,
                                   width: max(0, inner.maxX - pressureLabel.maxX - MemoryCardLayout.gap),
                                   height: 12)
            footer = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: 14)
        }

        var regions: [CGRect] {
            [title, details, headline, legend, plot, pressureLabel, pressureStrip, footer]
        }
    }
}
