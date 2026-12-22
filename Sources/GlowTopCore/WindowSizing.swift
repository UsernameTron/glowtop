import Foundation

/// SPEC.md §3.1: the window's frame the first time GlowTop opens, when no frame has been
/// saved yet. Sized from the screen it opens on, so a 5K or 6K display gets the wide
/// Summary layout (§4.1) without the user dragging a corner, and a laptop gets what it
/// always got. A saved frame always wins: this is asked once.
///
/// `PlotRect` and Doubles, as everywhere in Core: nothing here imports CoreGraphics.
public enum WindowSizing {
    /// §3.1's default, and the floor on a screen large enough to hold it.
    public static let defaultWidth: Double = 1440
    public static let defaultHeight: Double = 900
    /// The most a first launch takes, whatever the screen.
    public static let maximumWidth: Double = 2560
    public static let maximumHeight: Double = 1500
    /// The share of the screen's usable width and height a first launch takes.
    public static let widthShare: Double = 0.8
    public static let heightShare: Double = 0.9

    /// The frame to open with, centred in `visibleFrame` (the screen less the menu bar and
    /// Dock). Nil when the screen's frame is not usable, so the caller leaves the window
    /// where the system put it.
    public static func firstLaunchFrame(visibleFrame: PlotRect) -> PlotRect? {
        guard visibleFrame.width.isFinite, visibleFrame.height.isFinite,
              visibleFrame.x.isFinite, visibleFrame.y.isFinite,
              visibleFrame.width > 0, visibleFrame.height > 0 else { return nil }
        let width = side(share: widthShare, of: visibleFrame.width,
                         floor: defaultWidth, ceiling: maximumWidth)
        let height = side(share: heightShare, of: visibleFrame.height,
                          floor: defaultHeight, ceiling: maximumHeight)
        let x = visibleFrame.x + ((visibleFrame.width - width) / 2).rounded(.down)
        let y = visibleFrame.y + ((visibleFrame.height - height) / 2).rounded(.down)
        return PlotRect(x: x, y: y, width: width, height: height)
    }

    /// A share of the screen, no smaller than the default, no larger than the cap, and
    /// never larger than the screen itself.
    private static func side(share: Double, of available: Double,
                             floor: Double, ceiling: Double) -> Double {
        let wanted = (available * share).rounded(.down)
        let bounded = Swift.min(Swift.max(wanted, floor), ceiling)
        return Swift.min(bounded, available)
    }
}
