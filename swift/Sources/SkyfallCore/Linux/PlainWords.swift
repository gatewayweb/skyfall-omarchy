#if os(Linux)
import Foundation

// ---------------------------------------------------------------------------
// Rules for what the published models get wrong
//
// Upstream's thresholds belong to its own trained model, which says "none" on
// a screen that has no answer. The published ones name something all the same,
// and are as sure of it: "click the trash icon" was the Close button of a tab,
// with p = 0.98. What can be told from the words is not left to them.
// ---------------------------------------------------------------------------

/// "Set the language to French", "change my quantity to 3".
struct Setting: Equatable {
    var name: String
    var value: String
}

private let settingRegex = try! NSRegularExpression(
    pattern: "^(?:please )?(?:set|change|switch) (?:the |my )?(.{1,40}?)(?: field| box| menu)? to (?:the )?(.{1,80})$",
    options: [.caseInsensitive]
)

func setting(_ part: String) -> Setting? {
    let part = part.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
    guard let match = settingRegex.firstMatch(in: part, range: NSRange(part.startIndex..., in: part)),
        let name = Range(match.range(at: 1), in: part), let value = Range(match.range(at: 2), in: part)
    else { return nil }
    return Setting(
        name: String(part[name]),
        value: part[value].trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D}' "))
    )
}

private let choosingVerbs: Set<String> = ["choose", "select", "pick", "tick", "check", "enable", "set", "use"]

/// The next step to give one control a value, when exactly one has the name:
/// a list is opened and the value clicked, a field gets it in place of what it
/// holds. nil leaves the part to the model.
func settingStep(_ wanted: Setting, in elements: [Element], done: [String]) -> NextStep? {
    let name = Set(words(wanted.name))
    func isNamed(_ element: Element) -> Bool { !name.isEmpty && Set(words(element.label)) == name }
    let named = elements.filter { $0.enabled && isNamed($0) }
    let value = words(wanted.value)
    func did(_ step: String) -> Bool { done.contains { $0 == step || $0.hasPrefix(step + " (") } }

    let lists = named.filter { ["AXPopUpButton", "AXComboBox"].contains($0.role) }
    if lists.count == 1, let list = lists.first {
        let options = elements.filter {
            $0.enabled && ["AXMenuItem", "AXRow", "AXRadioButton", "AXStaticText"].contains($0.role) && words($0.label) == value
        }
        if options.count == 1, let option = options.first { return .click(option) }
        return did("click \(list.label)") ? nil : .click(list)
    }
    let fields = named.filter { isTextField($0.role) }
    if fields.count == 1, let field = fields.first {
        guard did("click \(field.label)") else { return .click(field) }
        guard done.last?.hasPrefix("press ") == true else { return .press(KeyCombo(machine: "cmd+a")!) }
        return .type(wanted.value, into: field)
    }
    return nil
}

/// True when the steps done gave the control its value.
func isSet(_ wanted: Setting, done: [String]) -> Bool {
    done.contains { step in
        step.hasPrefix("click ") && words(String(step.dropFirst(6))).starts(with: words(wanted.value))
            || step.hasPrefix("type ") && quotedString(step) == wanted.value
    }
}

/// "Choose express shipping" is done once "Express" was clicked and is on,
/// though nothing says "shipping".
func isChosen(_ part: String, in elements: [Element], done: [String]) -> Bool {
    let said = words(part)
    guard let verb = said.first, choosingVerbs.contains(verb) else { return false }
    return elements.contains { element in
        element.on == true && !words(element.label).isEmpty && words(element.label).allSatisfy(said.contains)
            && done.contains { $0 == "click \(element.label)" || $0.hasPrefix("click \(element.label) (") }
    }
}

private let texts: Set<String> = [
    "AXHeading", "AXStaticText", "AXCell", "AXRow", "AXGroup", "AXImage", "AXWebArea", "AXWindow", "AXList", "AXTable",
]

/// A page called "Shop" has a heading, a title and a link with that name. The
/// one that can be pressed is meant.
func controlsFirst(_ matches: [Int], of elements: [Element]) -> [Int] {
    let controls = matches.filter { !texts.contains(elements[$0].role) }
    return matches.count > 1 && controls.count == 1 ? controls : matches
}

/// The controls the request names outright. "Click on shop" is about "shop",
/// and "sort by price" about the header "Price".
func namedControls(_ request: String, phrase: String, in elements: [Element]) -> [Int] {
    let names = [sortedBy(request).map(normalizePhrase) ?? phrase, Language.clickTarget(request).map(normalizeLabel)]
    for name in names.compactMap({ $0 }) {
        let matches = controlsFirst(ruleMatches(elements, phrase: name), of: elements)
        if !matches.isEmpty { return matches }
    }
    return []
}

private let sortRegex = try! NSRegularExpression(
    pattern: "^(?:please )?(?:sort|order)(?: it| them| this| these| the (?:list|table|results))? by (?:the )?(.+)$",
    options: [.caseInsensitive]
)

/// "Sort by price": what the header is called that does it.
func sortedBy(_ request: String) -> String? {
    let request = request.trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
    guard let match = sortRegex.firstMatch(in: request, range: NSRange(request.startIndex..., in: request)),
        let name = Range(match.range(at: 1), in: request)
    else { return nil }
    return String(request[name])
}

/// What the model picked, held against the request. A label that shares a word
/// with it stands. Any other has to pass the question whether pressing it does
/// what was asked, and one that closes or removes something never passes.
/// Words that a step done has answered to vouch for no other one: for "the
/// star on the map" all that is called "map" was clicked in turn.
func isBorneOut(
    _ element: Element, task: String, done: [String] = [], appName: String? = nil, model: any Model
) throws -> Bool {
    guard model.needsSecondLook else { return true }
    if ["AXWindow", "AXWebArea"].contains(element.role) { return false }
    let said = done.isEmpty ? words(task).filter { !rankingStopWords.contains($0) }
        : uncoveredWords(goal: task, done: done, appName: appName)
    if words(element.label).contains(where: { word in said.contains { sameWord($0, word) } }) { return true }
    if undoesSomething(element, unasked: task) { return false }
    return try model.verify(label: element.label, role: element.role, task: task).pYes >= 0.5
}

/// Which end "to the bottom" and "all the way up" mean.
func scrolledToEnd(_ rest: String) -> Direction? {
    let said = words(rest).filter { !["the", "all", "way", "very", "of", "this", "page", "window", "list", "to", "right", "back"].contains($0) }
    switch said {
    case ["bottom"], ["end"], ["down", "bottom"], ["down", "end"]: return .down
    case ["top"], ["start"], ["beginning"], ["up", "top"], ["up", "start"], ["up", "beginning"]: return .up
    case ["down"] where rest.contains("way"): return .down
    case ["up"] where rest.contains("way"): return .up
    default: return nil
    }
}

/// "Type 12*12 and press enter" is two things. nil for a text that only
/// mentions a key.
func typeThenPress(_ request: String) -> (text: String, key: KeyCombo)? {
    let request = request.trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
    guard request.lowercased().hasPrefix("type "),
        let match = typeThenPressRegex.firstMatch(in: request, range: NSRange(request.startIndex..., in: request)),
        let text = Range(match.range(at: 1), in: request), let key = Range(match.range(at: 2), in: request),
        let combo = KeyCombo(machine: request[key].lowercased()), combo.isPressable
    else { return nil }
    return (String(request[text]).trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D}' ")), combo)
}

private let typeThenPressRegex = try! NSRegularExpression(
    pattern: "^type (.+?),?(?: and)?(?: then)? (?:press|hit) (?:the )?(enter|return|tab|escape)(?: key)?$",
    options: [.caseInsensitive]
)
#endif
