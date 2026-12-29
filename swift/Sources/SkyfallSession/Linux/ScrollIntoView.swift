#if os(Linux)
import ApplicationServices
import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// Controls further down a page are in its tree. The Mac presses them where they
// are; here the pointer goes to what is pressed, and a click may be needed, so
// they are scrolled into view first.
// ---------------------------------------------------------------------------

extension AXActions {
    static func broughtIntoView(_ action: PlannedAction, pid: pid_t) -> PlannedAction {
        switch action {
        case .click(let element, _, _) where element.menu == nil:
            guard let shown = broughtIntoView(element, pid: pid) else { return action }
            return .click(element: shown, x: shown.center.x, y: shown.center.y)
        case .type(let text, .some(let into)):
            guard let shown = broughtIntoView(into, pid: pid) else { return action }
            return .type(text: text, into: shown)
        default: return action
        }
    }

    /// The element where it is after scrolling; nil when it did not have to
    /// move, or could not.
    private static func broughtIntoView(_ element: Element, pid: pid_t) -> Element? {
        guard !isInView(element, pid: pid), let object = element.ref?.element,
            AXUIElementPerformAction(object, kAXScrollToVisibleAction) == .success
        else { return nil }
        // Smooth scrolling takes a moment: it is there when it stays there.
        var last: CGRect?
        for _ in 0..<8 {
            usleep(60_000)
            let now = AXUIElementCurrentFrame(object)
            if let now, now == last { break }
            last = now
        }
        guard let frame = last else { return nil }
        var shown = element
        (shown.x, shown.y, shown.width, shown.height) = (frame.minX, frame.minY, frame.width, frame.height)
        return shown
    }
}
#endif
