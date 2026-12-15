import CoreGraphics

/// Keeps the menu bar panel's window exactly as tall as its content (Promostrat fork, 1.3.2).
/// Pure, so the rule is tested without a window (Tests/panel_fit_test.swift).
///
/// Caleb's screenshot (15 Dec 2026) shows white strips about 7 pt tall above and below the
/// panel's content and none at the sides: the window is taller than the content, which sits
/// centred in it. Since 1.3.1 the status line changes while the panel is open (the mic opens
/// for the meters, then an app starts listening), and a two-line status becoming a one-line
/// one is about that much shorter; the menu bar window doesn't shrink with it.
enum PanelFit {
    /// Differences up to this are rounding, not strips.
    static let tolerance: CGFloat = 2

    /// At most this many fits each time the panel shows: a window inset this rule can't see
    /// could otherwise make every fit squeeze the content and ask for another.
    static let maxFitsPerShow = 3

    /// The window frame that fits the content, keeping the top edge where it is (the panel
    /// hangs from the menu bar), or nil if it already fits. `windowContentHeight` is the
    /// height of the window's content area, `contentHeight` the panel content's current
    /// height and `idealContentHeight` the height it asks for: the window never gets less.
    static func frame(window: CGRect, windowContentHeight: CGFloat, contentHeight: CGFloat,
                      idealContentHeight: CGFloat = 0) -> CGRect? {
        let wanted = max(contentHeight, idealContentHeight)
        guard wanted > 0, windowContentHeight > 0 else { return nil }
        let extra = windowContentHeight - wanted
        guard abs(extra) > tolerance else { return nil }
        let height = window.height - extra
        guard height > 0 else { return nil }
        return CGRect(x: window.minX, y: window.maxY - height, width: window.width, height: height)
    }
}
