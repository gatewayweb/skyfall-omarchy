import Foundation

// ---------------------------------------------------------------------------
// Omarchy's installers and packages, as the menu has them
//
// Omarchy's menu catalog is the list of installers: its `install.*` rows name
// the software and carry the command the menu itself would run. Skyfall reads
// that list instead of keeping a copy, so an installer Omarchy adds or a user
// extends is known here too.
//
// A request can only pick a row from that catalog or a package name that Arch
// allows. A link names the row by its id and never carries a command.
// ---------------------------------------------------------------------------

/// One row of Omarchy's menu under `install.`.
public struct OmarchyInstallEntry: Equatable, Sendable {
    /// The full menu id, such as "install.ai.desktop.t3-code".
    public let id: String
    public let label: String
    public let description: String?
    /// What the menu runs for this row; nil for a submenu.
    public let action: String?
    /// A shell condition that is true when the software is already there.
    public let disabled: String?
    /// A shell condition that is false when the row does not apply here.
    public let when: String?
    public let aliases: [String]
    public let searchTerms: [String]
    /// Package names the row installs, taken from the action and disabled test.
    public let packageNames: [String]

    public init(
        id: String, label: String, description: String? = nil, action: String? = nil,
        disabled: String? = nil, when: String? = nil, aliases: [String] = [],
        searchTerms: [String] = [], packageNames: [String]? = nil
    ) {
        self.id = id
        self.label = label
        self.description = description
        self.action = action?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.disabled = disabled?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.when = when?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.aliases = aliases.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        self.searchTerms = searchTerms.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        self.packageNames = packageNames ?? OmarchyInstall.packageNames(action: self.action, disabled: self.disabled)
    }

    public var isAction: Bool { action != nil }
}

public enum OmarchyInstallStatus: Sendable, Equatable {
    case available
    case alreadyInstalled
    case unavailable
}

public enum OmarchyInstallMatch: Sendable, Equatable {
    case entry(OmarchyInstallEntry)
    case ambiguous([OmarchyInstallEntry])
    case none
}

public enum OmarchyInstallPicker: String, Sendable, Equatable, CaseIterable {
    case packages
    case aur
}

/// What a validated install link asks for.
public enum OmarchyInstallCommand: Equatable, Sendable {
    case curated(OmarchyInstallEntry, force: Bool)
    case package(name: String, aur: Bool)
    case picker(OmarchyInstallPicker)
}

public enum OmarchyInstall {
    public static let scheme = "omarchy-install"

    /// Names the catalog does not carry but people say. They only point at a
    /// row the catalog has; they never add a command.
    private static let spokenAliases: [String: String] = [
        "google chrome": "install.browser.chrome",
        "google chrome browser": "install.browser.chrome",
        "vs code": "install.editor.vscode",
        "visual studio code": "install.editor.vscode",
        "microsoft visual studio code": "install.editor.vscode",
        "chat gpt": "install.ai.desktop.chatgpt",
        "github cli": "install.cli.github",
        "gh cli": "install.cli.github",
        "t3": "install.ai.desktop.t3-code",
        "t3code": "install.ai.desktop.t3-code",
    ]

    // MARK: Where the catalog lives

    public static func catalogPaths() -> [String] {
        let environment = ProcessInfo.processInfo.environment
        let root = environment["OMARCHY_PATH"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/share/omarchy"
        let home = environment["HOME"] ?? NSHomeDirectory()
        return [
            root + "/default/omarchy/omarchy-menu.jsonc",
            home + "/.config/omarchy/extensions/omarchy-menu.jsonc",
        ]
    }

    public static func live() -> OmarchyInstallCatalog {
        load(paths: catalogPaths())
    }

    /// Read the shipped menu and the user extension, the same two files the
    /// menu watches. A user row overrides fields of the same id and keeps the
    /// fields it does not mention, as Omarchy's menu does.
    public static func load(paths: [String]) -> OmarchyInstallCatalog {
        var raw: [String: [String: Any]] = [:]
        for path in paths {
            guard let data = FileManager.default.contents(atPath: path),
                let text = String(data: data, encoding: .utf8),
                let source = parseJSONC(text)
            else { continue }
            for (id, fields) in source where id.hasPrefix("install.") {
                raw[id] = (raw[id] ?? [:]).merging(fields) { _, newer in newer }
            }
        }
        return OmarchyInstallCatalog(entries: raw.map { id, fields in
            entry(id: id, fields: fields)
        })
    }

    /// A single JSONC menu, for tests and callers that hold the text.
    public static func parse(jsonc: String) -> OmarchyInstallCatalog? {
        guard let source = parseJSONC(jsonc) else { return nil }
        return OmarchyInstallCatalog(entries: source.compactMap { id, fields in
            guard id.hasPrefix("install.") else { return nil }
            return entry(id: id, fields: fields)
        })
    }

    private static func parseJSONC(_ raw: String) -> [String: [String: Any]]? {
        let text = stripTrailingCommas(stripComments(raw))
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let data = text.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let source: [String: Any]
        if let items = object["items"] as? [String: Any] { source = items } else { source = object }
        var result: [String: [String: Any]] = [:]
        for (id, value) in source {
            guard let fields = value as? [String: Any] else { continue }
            result[id] = fields
        }
        return result
    }

    private static func entry(id: String, fields: [String: Any]) -> OmarchyInstallEntry {
        func text(_ key: String) -> String? {
            guard let value = fields[key] as? String else { return nil }
            return value.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        }
        return OmarchyInstallEntry(
            id: id,
            label: text("label") ?? id,
            description: text("description"),
            action: text("action"),
            disabled: text("disabled"),
            when: text("when"),
            aliases: aliases(fields["aliases"]),
            searchTerms: aliases(fields["searchTerms"])
        )
    }

    private static func aliases(_ value: Any?) -> [String] {
        if let list = value as? [String] { return list }
        if let one = value as? String, !one.isEmpty { return [one] }
        return []
    }

    /// Remove // and /* */ comments without touching quoted strings.
    private static func stripComments(_ raw: String) -> String {
        var out = ""
        var index = raw.startIndex
        var inString = false
        var escaped = false
        while index < raw.endIndex {
            let character = raw[index]
            if inString {
                out.append(character)
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                index = raw.index(after: index)
                continue
            }
            if character == "\"" {
                inString = true
                out.append(character)
                index = raw.index(after: index)
                continue
            }
            let next = raw.index(after: index)
            if character == "/", next < raw.endIndex, raw[next] == "/" {
                var cursor = raw.index(after: next)
                while cursor < raw.endIndex, raw[cursor] != "\n" {
                    cursor = raw.index(after: cursor)
                }
                index = cursor
                continue
            }
            if character == "/", next < raw.endIndex, raw[next] == "*" {
                var cursor = raw.index(after: next)
                while cursor < raw.endIndex {
                    let after = raw.index(after: cursor)
                    if raw[cursor] == "*", after < raw.endIndex, raw[after] == "/" {
                        cursor = raw.index(after: after)
                        break
                    }
                    cursor = after
                }
                out.append(" ")
                index = cursor
                continue
            }
            out.append(character)
            index = next
        }
        return out
    }

    /// Remove commas that stand before a closing brace or bracket, outside strings.
    private static func stripTrailingCommas(_ raw: String) -> String {
        var out = ""
        var index = raw.startIndex
        var inString = false
        var escaped = false
        while index < raw.endIndex {
            let character = raw[index]
            if inString {
                out.append(character)
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                index = raw.index(after: index)
                continue
            }
            if character == "\"" {
                inString = true
                out.append(character)
                index = raw.index(after: index)
                continue
            }
            if character == "," {
                var cursor = raw.index(after: index)
                while cursor < raw.endIndex, raw[cursor].isWhitespace {
                    cursor = raw.index(after: cursor)
                }
                if cursor < raw.endIndex, raw[cursor] == "}" || raw[cursor] == "]" {
                    index = raw.index(after: index)
                    continue
                }
            }
            out.append(character)
            index = raw.index(after: index)
        }
        return out
    }

    // MARK: Matching what was said

    fileprivate static func words(_ text: String) -> [String] {
        let cleaned = String(text.lowercased().map { character -> Character in
            character.isLetter || character.isNumber ? character : " "
        })
        return cleaned.split(separator: " ", omittingEmptySubsequences: true).map { String($0) }
    }

    fileprivate static func normalized(_ text: String) -> String {
        words(text).joined(separator: " ")
    }

    fileprivate static func candidates(for entries: [OmarchyInstallEntry]) -> [OmarchyInstallCandidate] {
        var byID: [String: OmarchyInstallEntry] = [:]
        for entry in entries { byID[entry.id] = entry }
        var result: [OmarchyInstallCandidate] = []
        var seen = Set<OmarchyInstallCandidate>()
        func add(_ name: String, _ entry: OmarchyInstallEntry) {
            let spaced = normalized(name)
            guard !spaced.isEmpty else { return }
            let candidate = OmarchyInstallCandidate(
                entryID: entry.id, spaced: spaced, joined: spaced.filter { $0 != " " }
            )
            if seen.insert(candidate).inserted { result.append(candidate) }
        }
        for entry in entries {
            var names = [entry.label]
            if entry.id.hasPrefix("install.") {
                let suffix = String(entry.id.dropFirst("install.".count))
                names.append(suffix)
                if let leaf = suffix.split(separator: ".").last.map(String.init) { names.append(leaf) }
            }
            names.append(contentsOf: entry.aliases)
            names.append(contentsOf: entry.searchTerms)
            names.append(contentsOf: entry.packageNames)
            for name in names { add(name, entry) }
        }
        for (alias, id) in spokenAliases {
            guard let entry = byID[id] else { continue }
            add(alias, entry)
        }
        return result
    }

    /// Exact names first, then names that begin with what was said. A prefix
    /// shared by two rows is a question for the person, never a guess.
    fileprivate static func match(
        _ query: String, candidates: [OmarchyInstallCandidate], byID: [String: OmarchyInstallEntry]
    ) -> OmarchyInstallMatch {
        let variants = queryVariants(query)
        guard !variants.isEmpty else { return .none }
        func entries(matching test: (OmarchyInstallCandidate, String, String) -> Bool) -> [OmarchyInstallEntry] {
            var ids: [String] = []
            var seen = Set<String>()
            for candidate in candidates {
                for (spaced, joined) in variants where test(candidate, spaced, joined) {
                    if seen.insert(candidate.entryID).inserted { ids.append(candidate.entryID) }
                }
            }
            return ids.compactMap { byID[$0] }
        }
        func result(_ entries: [OmarchyInstallEntry]) -> OmarchyInstallMatch {
            switch entries.count {
            case 0: return .none
            case 1: return .entry(entries[0])
            default: return .ambiguous(entries)
            }
        }
        let exact = entries { candidate, spaced, joined in
            candidate.spaced == spaced || candidate.joined == joined
        }
        if !exact.isEmpty { return result(exact) }
        let prefix = entries { candidate, spaced, joined in
            (spaced.count >= 2 && candidate.spaced.hasPrefix(spaced))
                || (joined.count >= 2 && candidate.joined.hasPrefix(joined))
        }
        return result(prefix)
    }

    fileprivate static func queryVariants(_ query: String) -> [(String, String)] {
        let base = normalized(query)
        guard !base.isEmpty else { return [] }
        var result = [(base, base.filter { $0 != " " })]
        if base.count > 3, base.hasSuffix("s") {
            let singular = String(base.dropLast()).trimmingCharacters(in: .whitespaces)
            if !singular.isEmpty {
                let pair = (singular, singular.filter { $0 != " " })
                if pair != result[0] { result.append(pair) }
            }
        }
        return result
    }

    // MARK: Package names and checks

    private static let packagePattern = #"^[a-z0-9][a-z0-9+._@-]*$"#

    /// Arch package names: lowercase letters and digits, and `@ . _ + -` after
    /// the first character. Nothing a shell could read as syntax passes.
    public static func isValidPackageName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 128,
            let regex = try? NSRegularExpression(pattern: packagePattern)
        else { return false }
        return regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    public static func packageInstalled(_ name: String) -> Bool {
        guard isValidPackageName(name) else { return false }
        return HostCommand.run(["pacman", "-Q", "--", name], timeoutMs: 1500) != nil
    }

    public static func packageInRepo(_ name: String) -> Bool {
        guard isValidPackageName(name) else { return false }
        return HostCommand.run(["pacman", "-Si", "--", name], timeoutMs: 3000) != nil
    }

    /// Evaluate only the row that was matched: `when` hides a row that does not
    /// apply to this machine, `disabled` marks software already installed.
    public static func status(of entry: OmarchyInstallEntry) -> OmarchyInstallStatus {
        if let condition = entry.when, !shellSucceeds(condition) { return .unavailable }
        if let condition = entry.disabled, shellSucceeds(condition) { return .alreadyInstalled }
        return .available
    }

    private static func shellSucceeds(_ script: String) -> Bool {
        HostCommand.run(["/bin/bash", "-c", script], timeoutMs: 3000) != nil
    }

    /// Package names an installer row names, in its action or its installed check.
    static func packageNames(action: String?, disabled: String?) -> [String] {
        var names: [String] = []
        func add(_ value: String) {
            for piece in value.split(whereSeparator: \.isWhitespace) {
                let name = piece.trimmingCharacters(in: CharacterSet(charactersIn: "'\"{}()[];,&|"))
                guard isValidPackageName(name), !names.contains(name) else { continue }
                names.append(name)
            }
        }
        if let disabled {
            let regex = try? NSRegularExpression(pattern: #"omarchy-pkg-present\s+([^|&;(){}]+)"#)
            let text = disabled as NSString
            for match in regex?.matches(in: disabled, range: NSRange(location: 0, length: text.length)) ?? [] {
                add(text.substring(with: match.range(at: 1)))
            }
        }
        if let action {
            let tokens = shellTokens(action)
            let operators: Set<String> = [";", "&", "|", "&&", "||"]
            for (index, token) in tokens.enumerated() {
                let command = token.split(separator: "/").last.map(String.init) ?? token
                switch command {
                case "omarchy-install-and-launch", "omarchy-install-app", "omarchy-install-font":
                    if index + 2 < tokens.count { add(tokens[index + 2]) }
                case "omarchy-pkg-add-curated", "omarchy-pkg-add", "omarchy-pkg-aur-add":
                    var cursor = index + 1
                    while cursor < tokens.count, !operators.contains(tokens[cursor]) {
                        add(tokens[cursor])
                        cursor += 1
                    }
                default:
                    break
                }
            }
        }
        return names
    }

    private static func shellTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false
        func finish() {
            if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        for character in text {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }
            if character == "\\", quote != "'" {
                escaped = true
                continue
            }
            if let open = quote {
                if character == open {
                    quote = nil
                } else {
                    current.append(character)
                }
                continue
            }
            if character == "'" || character == "\"" {
                quote = character
                continue
            }
            if character.isWhitespace {
                finish()
                continue
            }
            if character == ";" || character == "&" || character == "|" {
                finish()
                tokens.append(String(character))
                continue
            }
            current.append(character)
        }
        finish()
        return tokens
    }

    // MARK: Links

    public static func curatedLink(for entry: OmarchyInstallEntry, force: Bool = false) -> String? {
        guard let action = entry.action, !action.isEmpty else { return nil }
        var query = [("id", entry.id)]
        if force { query.append(("force", "1")) }
        return makeLink(path: "curated", query: query)
    }

    public static func packageLink(name: String, aur: Bool) -> String? {
        guard isValidPackageName(name) else { return nil }
        return makeLink(path: "pkg", query: [("name", name), ("aur", aur ? "1" : "0")])
    }

    public static func pickerLink(_ picker: OmarchyInstallPicker) -> String? {
        makeLink(path: "picker", query: [("kind", picker.rawValue)])
    }

    private static func makeLink(path: String, query: [(String, String)]) -> String? {
        var components = URLComponents()
        components.scheme = scheme
        components.path = path
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components.string
    }

    /// A link is only a request: the catalog row and its own action are looked
    /// up again here. Anything the link itself carries beyond an id, a valid
    /// package name, a flag or a picker key is refused.
    public static func parseLink(
        _ link: String, catalog: OmarchyInstallCatalog = OmarchyInstall.live()
    ) -> OmarchyInstallCommand? {
        guard link.hasPrefix(scheme + ":"),
            let components = URLComponents(string: link),
            components.scheme?.lowercased() == scheme,
            components.host == nil
        else { return nil }
        let path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !path.isEmpty, !path.contains("/") else { return nil }
        let items = components.queryItems ?? []
        let names = items.map(\.name)
        guard Set(names).count == names.count else { return nil }
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value
        }
        func flag(_ name: String) -> Bool? {
            guard let raw = value(name) else { return false }
            if raw == "1" || raw == "true" { return true }
            if raw == "0" || raw == "false" { return false }
            return nil
        }
        switch path {
        case "curated":
            guard Set(names).isSubset(of: ["id", "force"]),
                let id = value("id"), id.hasPrefix("install."),
                let force = flag("force"),
                let entry = catalog.entry(id: id), let action = entry.action, !action.isEmpty
            else { return nil }
            return .curated(entry, force: force)
        case "pkg":
            guard Set(names).isSubset(of: ["name", "aur"]),
                let name = value("name"), isValidPackageName(name),
                let aur = flag("aur")
            else { return nil }
            return .package(name: name, aur: aur)
        case "picker":
            guard Set(names) == ["kind"], let kind = value("kind"),
                let picker = OmarchyInstallPicker(rawValue: kind)
            else { return nil }
            return .picker(picker)
        default:
            return nil
        }
    }

    // MARK: Doing it

    /// Open an install link. Only a catalog action, a package name that passed
    /// the Arch rule, or a fixed picker key can reach a command from here.
    @discardableResult
    public static func open(_ link: String) -> Bool {
        guard let command = parseLink(link) else { return false }
        switch command {
        case .curated(let entry, _):
            // The menu runs the action exactly as written; installers that need
            // a terminal already launch their own presentation terminal.
            guard let action = entry.action else { return false }
            return HostCommand.start(["/bin/bash", "-c", action])
        case .package(let name, let aur):
            return runPackage(name: name, aur: aur)
        case .picker(let picker):
            return runPicker(picker)
        }
    }

    public static func runPackage(name: String, aur: Bool) -> Bool {
        guard isValidPackageName(name) else { return false }
        let helper = aur ? "omarchy-pkg-aur-add" : "omarchy-pkg-add"
        // pacman and yay ask for a password and show progress in the terminal.
        return HostCommand.start(["omarchy-launch-floating-terminal-with-presentation", helper, name])
    }

    public static func runPicker(_ picker: OmarchyInstallPicker) -> Bool {
        let program = picker == .packages ? "omarchy-pkg-install" : "omarchy-pkg-aur-install"
        if HostCommand.isInstalled("xdg-terminal-exec") {
            return HostCommand.start(["xdg-terminal-exec", "--app-id=org.omarchy.terminal", program])
        }
        return HostCommand.start(["omarchy-launch-floating-terminal-with-presentation", program])
    }
}

fileprivate struct OmarchyInstallCandidate: Hashable, Sendable {
    let entryID: String
    let spaced: String
    let joined: String
}

/// The rows of an install catalog, and matching spoken names to them.
public struct OmarchyInstallCatalog: Sendable {
    public let entries: [OmarchyInstallEntry]
    private let byID: [String: OmarchyInstallEntry]
    private let candidates: [OmarchyInstallCandidate]

    public init(entries: [OmarchyInstallEntry]) {
        var byID: [String: OmarchyInstallEntry] = [:]
        for entry in entries { byID[entry.id] = entry }
        let ordered = entries.sorted { $0.id < $1.id }
        self.byID = byID
        self.entries = ordered
        self.candidates = OmarchyInstall.candidates(for: ordered)
    }

    public func entry(id: String) -> OmarchyInstallEntry? { byID[id] }

    public func match(_ query: String) -> OmarchyInstallMatch {
        OmarchyInstall.match(query, candidates: candidates, byID: byID)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
