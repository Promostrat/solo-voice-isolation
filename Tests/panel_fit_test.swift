// Unit test for fitting the menu bar panel's window to its content (no strips above and below)
// (App/Sources/VoiceIsolator/PanelFit.swift; pure, no window):
//   swiftc -parse-as-library App/Sources/VoiceIsolator/PanelFit.swift Tests/panel_fit_test.swift \
//     -o /tmp/panel_fit_test && /tmp/panel_fit_test
import CoreGraphics
import Foundation

@main
enum PanelFitTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        }
    }

    static func main() {
        // The screenshot's case: a window 14 pt taller than its content (7 pt strips).
        let window = CGRect(x: 1000, y: 400, width: 330, height: 485)
        let fitted = PanelFit.frame(window: window, windowContentHeight: 485, contentHeight: 471)
        check(fitted == CGRect(x: 1000, y: 414, width: 330, height: 471), "shrinks to the content: \(String(describing: fitted))")
        check(fitted.map { $0.maxY == window.maxY } == true, "top edge stays under the menu bar")
        // Content grew (a long warning): the window grows downwards.
        let grown = PanelFit.frame(window: window, windowContentHeight: 485, contentHeight: 520)
        check(grown == CGRect(x: 1000, y: 365, width: 330, height: 520), "grows with the content: \(String(describing: grown))")
        // Already fits, or within rounding: leave it alone.
        check(PanelFit.frame(window: window, windowContentHeight: 485, contentHeight: 485) == nil, "fits: no change")
        check(PanelFit.frame(window: window, windowContentHeight: 485, contentHeight: 483.5) == nil, "rounding: no change")
        // Nothing measured yet: no change.
        check(PanelFit.frame(window: window, windowContentHeight: 485, contentHeight: 0) == nil, "no content height: no change")
        // A window frame taller than its content area (a title strip): only the difference moves.
        let titled = CGRect(x: 0, y: 0, width: 330, height: 500)
        let t = PanelFit.frame(window: titled, windowContentHeight: 485, contentHeight: 471)
        check(t?.height == 486, "keeps non-content height: \(String(describing: t))")
        // Never below the content's ideal height: if the window squeezed the content (an
        // inset this rule can't see), the fit stops at what the content asks for.
        let floor = PanelFit.frame(window: window, windowContentHeight: 485, contentHeight: 440, idealContentHeight: 471)
        check(floor?.height == 471, "floored at the ideal height: \(String(describing: floor))")
        check(PanelFit.frame(window: window, windowContentHeight: 471, contentHeight: 457, idealContentHeight: 471) == nil,
              "content squeezed below its ideal while the window fits the ideal: no further shrink")
        check(PanelFit.maxFitsPerShow >= 1 && PanelFit.maxFitsPerShow <= 3, "bounded fits per show")
        if failures > 0 {
            print("panel_fit_test: \(failures) failure(s)")
            exit(1)
        }
        print("panel_fit_test: all passed")
    }
}
