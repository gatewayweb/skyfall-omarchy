#if os(Linux)
import Foundation
import LinuxDesktop

// ---------------------------------------------------------------------------
// Installing software the Omarchy way
//
// "install t3 code" names a row of Omarchy's install menu; "install jq" names
// an Arch package, which is in the repositories or the AUR. "install apps"
// opens the menu's install page and "install packages" opens its picker. The
// catalog and package checks decide here, before any model is asked.
// ---------------------------------------------------------------------------

private let omarchyAppInstallPhrases: Set<String> = [
    "app", "apps", "application", "applications", "software", "program", "programs",
    "desktop app", "desktop apps", "new app", "new apps", "more app", "more apps",
    "all app", "all apps", "some app", "some apps", "any app", "any apps",
    "a new app", "an app", "the app", "a new application", "an application", "the application",
    "something", "anything", "stuff",
]

private let omarchyPackageWords: Set<String> = ["package", "packages", "pkg", "pkgs"]
private let omarchyAURWords: Set<String> = ["aur", "yay"]
private let omarchyRepoWords: Set<String> = ["repo", "repos", "repository", "repositories"]
private let omarchyInstallFillers: Set<String> = [
    "the", "a", "an", "some", "new", "more", "my", "any", "all", "available", "please",
    "from", "with", "using", "via", "in", "on", "of", "for", "me", "something", "anything",
    "stuff", "named", "called", "to", "arch", "official",
]

/// A request to install or reinstall, with the words that name the software.
private func omarchyInstallRequest(_ task: String) -> (verb: String, tokens: [String])? {
    let cleaned = withoutPoliteEnding(withoutPoliteOpening(task))
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty else { return nil }
    let parts = cleaned.split(whereSeparator: \.isWhitespace)
    guard let first = parts.first else { return nil }
    let verb = first.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",.:;!?"))
    guard verb == "install" || verb == "reinstall" else { return nil }
    let edges = CharacterSet(charactersIn: "\"'“”‘’.,;:!? \t")
    let tokens = parts.dropFirst().map { part in
        String(part).lowercased().trimmingCharacters(in: edges)
    }.filter { !$0.isEmpty }
    return (verb, tokens)
}

/// Resolve an install request. Closures exist so tests can supply a catalog
/// and package state without touching this machine.
func omarchyInstallPlan(
    _ task: String,
    catalog suppliedCatalog: OmarchyInstallCatalog? = nil,
    status: (OmarchyInstallEntry) -> OmarchyInstallStatus = { OmarchyInstall.status(of: $0) },
    packageInstalled: (String) -> Bool = { OmarchyInstall.packageInstalled($0) },
    packageInRepo: (String) -> Bool = { OmarchyInstall.packageInRepo($0) }
) -> InstantPlan? {
    guard let request = omarchyInstallRequest(task) else { return nil }
    // The menu is read only for an install request, not on every task.
    let catalog = suppliedCatalog ?? OmarchyInstall.live()
    let force = request.verb == "reinstall"
    let tokens = request.tokens
    guard !tokens.isEmpty else { return omarchyInstallMenuPlan(note: "omarchy install menu") }
    let phrase = tokens.joined(separator: " ")
    if omarchyAppInstallPhrases.contains(phrase) {
        return omarchyInstallMenuPlan(note: "omarchy install menu")
    }

    var aur = false
    var explicit = false
    var packageKeyword = false
    var repoKeyword = false
    var remaining: [String] = []
    if tokens == ["yay"] {
        // "install yay" names the AUR helper itself, not its picker.
        aur = true
        explicit = true
        remaining = ["yay"]
    } else {
        for token in tokens {
            if omarchyPackageWords.contains(token) {
                packageKeyword = true
                explicit = true
            } else if omarchyAURWords.contains(token) {
                aur = true
                explicit = true
            } else if omarchyRepoWords.contains(token) {
                repoKeyword = true
                explicit = true
            } else if !omarchyInstallFillers.contains(token) {
                remaining.append(token)
            }
        }
    }

    if !explicit, remaining.count == 1, omarchyAppInstallPhrases.contains(remaining[0]) {
        return omarchyInstallMenuPlan(note: "omarchy install menu")
    }
    if remaining.isEmpty {
        if aur { return omarchyPickerPlan(.aur) }
        if packageKeyword || repoKeyword { return omarchyPickerPlan(.packages) }
        return omarchyInstallMenuPlan(note: "omarchy install menu")
    }

    if explicit {
        guard remaining.count == 1 else {
            return omarchyInstallDecline(
                "I don't know a package called \(remaining.joined(separator: " "))."
            )
        }
        let name = remaining[0]
        guard OmarchyInstall.isValidPackageName(name) else {
            return omarchyInstallDecline("\(name) is not a valid package name.")
        }
        return omarchyPackagePlan(
            name: name, aur: aur, force: force, installed: packageInstalled(name),
            inRepo: packageInRepo(name)
        )
    }

    // A single token that is a real package is a package first: "install git"
    // and "install code" are packages, even though Omarchy also has rows whose
    // names begin with those letters.
    if remaining.count == 1, OmarchyInstall.isValidPackageName(remaining[0]) {
        let name = remaining[0]
        if packageInstalled(name) {
            if force {
                return omarchyInstallDecline(
                    "\(name) is already installed. Omarchy installs with add; remove it first to reinstall."
                )
            }
            return InstantPlan(
                steps: [.answer(text: "\(name) is already installed.")],
                continues: false, note: "omarchy package already installed"
            )
        }
        if packageInRepo(name) {
            return omarchyPackagePlan(name: name, aur: false, force: force, installed: false, inRepo: true)
        }
    }

    // A single package name with package-only punctuation (`g++`, `python@3`)
    // is not looked up in the menu: dropping the punctuation would turn it
    // into a different name there.
    let catalogEligible = remaining.count != 1 || remaining[0].allSatisfy {
        $0.isLetter || $0.isNumber || $0 == "-" || $0 == "."
    }
    if catalogEligible {
        switch catalog.match(phrase) {
        case .entry(let entry):
            return omarchyCuratedPlan(entry, force: force, status: status(entry))
        case .ambiguous(let entries):
            return omarchyAmbiguousPlan(entries)
        case .none:
            break
        }
    }

    if remaining.count == 1, OmarchyInstall.isValidPackageName(remaining[0]) {
        // Not installed and not in the repositories: Omarchy's AUR path.
        return omarchyPackagePlan(
            name: remaining[0], aur: false, force: force, installed: false, inRepo: false
        )
    }
    if remaining.count == 1 {
        return omarchyInstallDecline("\(remaining[0]) is not a valid package name.")
    }
    return omarchyInstallDecline("I don't know an Omarchy installer or package called \(phrase).")
}

private func omarchyInstallMenuPlan(note: String) -> InstantPlan {
    let app = AppRef(
        bundleId: "omarchy.menu.install", name: "Install apps",
        url: DesktopApps.menuScheme + ":install"
    )
    return InstantPlan(steps: [.open(app: app)], continues: false, note: note, confirmation: false)
}

private func omarchyPickerPlan(_ picker: OmarchyInstallPicker) -> InstantPlan? {
    guard let link = OmarchyInstall.pickerLink(picker) else { return nil }
    let name = picker == .packages ? "Package picker" : "AUR package picker"
    let app = AppRef(bundleId: "omarchy.install.picker.\(picker.rawValue)", name: name, url: link)
    return InstantPlan(
        steps: [.open(app: app)], continues: false,
        note: "omarchy \(picker.rawValue) picker", confirmation: false
    )
}

private func omarchyCuratedPlan(
    _ entry: OmarchyInstallEntry, force: Bool, status: OmarchyInstallStatus
) -> InstantPlan? {
    guard entry.isAction else {
        // A submenu such as Browser or Font: open that page of the menu.
        let app = AppRef(
            bundleId: "omarchy.menu." + entry.id, name: "Install \(entry.label)",
            url: DesktopApps.menuScheme + ":" + entry.id
        )
        return InstantPlan(
            steps: [.open(app: app)], continues: false,
            note: "omarchy install menu \(entry.id)", confirmation: false
        )
    }
    switch status {
    case .unavailable:
        return omarchyInstallDecline("\(entry.label) is not available on this machine.")
    case .alreadyInstalled where !force:
        return InstantPlan(
            steps: [.answer(text: "\(entry.label) is already installed.")],
            continues: false, note: "omarchy install already installed"
        )
    case .available, .alreadyInstalled:
        break
    }
    guard let link = OmarchyInstall.curatedLink(for: entry, force: force) else { return nil }
    let suffix = entry.id.hasPrefix("install.")
        ? String(entry.id.dropFirst("install.".count)) : entry.id
    let app = AppRef(bundleId: "omarchy.install.curated." + suffix, name: entry.label, url: link)
    return InstantPlan(
        steps: [.open(app: app)], continues: false,
        note: "omarchy install \(entry.id)", confirmation: true
    )
}

private func omarchyPackagePlan(
    name: String, aur: Bool, force: Bool, installed: Bool, inRepo: Bool
) -> InstantPlan? {
    if installed {
        if force {
            return omarchyInstallDecline(
                "\(name) is already installed. Omarchy installs with add; remove it first to reinstall."
            )
        }
        return InstantPlan(
            steps: [.answer(text: "\(name) is already installed.")],
            continues: false, note: "omarchy package already installed"
        )
    }
    // An explicit AUR request goes to the AUR even when a repository has the
    // name. Otherwise the repository wins, and the AUR is the fallback.
    let useAUR = aur || !inRepo
    guard let link = OmarchyInstall.packageLink(name: name, aur: useAUR) else { return nil }
    let app = AppRef(bundleId: "omarchy.install.pkg." + name, name: name, url: link)
    return InstantPlan(
        steps: [.open(app: app)], continues: false,
        note: "omarchy package \(name) \(useAUR ? "aur" : "repo")", confirmation: true
    )
}

private func omarchyInstallDecline(_ reason: String) -> InstantPlan {
    InstantPlan(steps: [.decline(reason: reason)], continues: false, note: "omarchy install declined")
}

private func omarchyAmbiguousPlan(_ entries: [OmarchyInstallEntry]) -> InstantPlan {
    let counts = Dictionary(grouping: entries, by: { $0.label.lowercased() }).mapValues(\.count)
    let sorted = entries.sorted {
        let order = $0.label.localizedCaseInsensitiveCompare($1.label)
        return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
    }
    let names = sorted.map { entry -> String in
        guard counts[entry.label.lowercased(), default: 0] > 1 else { return entry.label }
        let suffix = entry.id.hasPrefix("install.")
            ? String(entry.id.dropFirst("install.".count)) : entry.id
        return "\(entry.label) (\(suffix))"
    }
    let question: String
    if names.count == 2 {
        question = "Which one did you mean: \(names[0]) or \(names[1])?"
    } else if let last = names.last {
        question = "Which one did you mean: \(names.dropLast().joined(separator: ", ")), or \(last)?"
    } else {
        question = "Which one did you mean?"
    }
    return InstantPlan(
        steps: [.ask(question: question)], continues: false,
        note: "omarchy install ambiguous"
    )
}
#endif
