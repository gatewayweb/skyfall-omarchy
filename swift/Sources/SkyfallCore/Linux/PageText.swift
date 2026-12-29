#if os(Linux)
import AppKit
import ApplicationServices
import Foundation

// ---------------------------------------------------------------------------
// The words between the controls
//
// A question is answered from the list of controls, headings and cells. What a
// page says in its paragraphs is not on that list, and the model then replies
// that the screen does not say it.
// ---------------------------------------------------------------------------

/// The lines of `texts` to show the model, in their order. Of a long page the
/// ones that share words with the question come first.
func linesFor(_ question: String, of texts: [String], limit: Int) -> [String] {
    var length = 0
    func fits(_ text: String) -> Bool {
        length += text.count + 1
        return length <= limit
    }
    guard texts.reduce(0, { $0 + $1.count + 1 }) > limit else { return texts }
    let asked = Set(words(question).filter { $0.count > 3 })
    let shared = texts.map { asked.intersection(words($0)).count }
    let best = texts.indices.sorted { (-shared[$0], $0) < (-shared[$1], $1) }.prefix(while: { fits(texts[$0]) })
    return best.sorted().map { texts[$0] }
}

/// What the window of `elements` says besides them; empty for a saved tree.
func textBetween(_ elements: [Element], question: String, limit: Int = 4000) -> [String] {
    var pid: pid_t = 0
    guard let element = elements.lazy.compactMap(\.ref).first?.element, AXUIElementGetPid(element, &pid) == .success else { return [] }
    let known = Set(elements.map { cleanLabel($0.label) })
    let texts = readWindow(pid: pid, elements: elements, budgetMs: 400).items.compactMap { item -> String? in
        guard case .text(let text) = item else { return nil }
        let line = cleanLabel(text)
        return line.isEmpty || known.contains(line) ? nil : String(line.prefix(1500))
    }
    return linesFor(question, of: texts, limit: limit)
}
#endif
