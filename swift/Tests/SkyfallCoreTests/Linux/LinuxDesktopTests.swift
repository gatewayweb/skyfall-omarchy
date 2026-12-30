#if os(Linux)
import CoreGraphics
import Foundation
import Testing
@testable import ApplicationServices
@testable import LinuxDesktop
@testable import SkyfallCore

@Suite struct DesktopOrderTests {
    @Test("Requests to the desktop itself", arguments: [
        ("switch to workspace 3", "workspace.3"), ("go to workspace ten", "workspace.10"), ("workspace 1", "workspace.1"),
        ("move this window to workspace 4", "window-to.4"), ("next workspace", "workspace.next"),
        ("turn the volume up", "volume.raise"), ("mute", "volume.mute-toggle"), ("dim the screen", "brightness.5%-"),
        ("take a screenshot.", "run.screenshot"), ("lock my computer", "run.lock"),
        ("click the wifi icon in the bar", "panel.omarchy.network"),
        ("click on the battery icon in the top bar", "panel.omarchy.power"),
        ("open the calendar panel", "panel.omarchy.clock"), ("open bluetooth", "panel.omarchy.bluetooth"),
        ("show me the volume panel", "panel.omarchy.audio"), ("turn off the night light", "nightlight.off"),
    ])
    func found(request: String, key: String) {
        let order = DesktopOrder.find(request)
        #expect(order?.key == key)
        // Whatever is found is found again by its link.
        #expect(order.flatMap { DesktopOrder.named($0.link) } == order)
    }

    @Test("What an application means stays with it", arguments: [
        "click the wifi icon", "click the settings icon in the toolbar", "open calendar", "open the layers panel",
        "click the power button", "switch to workspace 11", "switch to workspace 3 and open the terminal",
        "open volume", "mute this tab", "click the save button in the address bar", "open the network settings",
        "type next workspace", "play", "",
    ])
    func notFound(request: String) {
        #expect(DesktopOrder.find(request) == nil)
    }

    @Test("A link that was made up does nothing", arguments: [
        "omarchy-do:run.rm", "omarchy-do:panel.evil.plugin", "omarchy-do:workspace.99", "omarchy-do:workspace.1 })", "x",
    ])
    func madeUp(link: String) {
        #expect(DesktopOrder.named(link) == nil)
        #expect(!DesktopOrder.run(String(link.dropFirst("omarchy-do:".count))))
    }
}

@Suite struct LinuxAppsTests {
    @Test("Where passwords are kept", arguments: ["1password", "1Password", "bitwarden", "org.keepassxc.KeePassXC"])
    func secrets(id: String) {
        #expect(keepsSecrets(name: nil, bundleId: id))
    }

    @Test("Closing a window is not closing a tab")
    func closing() {
        let closeTab = KeyCombo(machine: "cmd+w")!, quit = KeyCombo(machine: "cmd+q")!
        #expect(!closesWindow(closeTab, bundleId: "google-chrome"))
        #expect(closesWindow(closeTab, bundleId: "omacalc"))
        #expect(closesWindow(quit, bundleId: "google-chrome"))
    }

    @Test("The desktop's own orders are told from applications")
    func desktop() {
        #expect(LinuxApps.isDesktop("omarchy.do.volume.raise"))
        #expect(LinuxApps.isDesktop("omarchy.menu.setup"))
        #expect(LinuxApps.isDesktop("omarchy.install.curated.ai.desktop.t3-code"))
        #expect(LinuxApps.isDesktop("omarchy.install.pkg.jq"))
        #expect(LinuxApps.isDesktop("omarchy.install.picker.packages"))
        #expect(LinuxApps.isInstallOrder("omarchy.install.curated.ai.desktop.t3-code"))
        #expect(LinuxApps.isInstallOrder("omarchy.install.pkg.jq"))
        #expect(!LinuxApps.isInstallOrder("omarchy.install.picker.packages"))
        #expect(!LinuxApps.isInstallOrder("omarchy.menu.install"))
        #expect(!LinuxApps.isInstallOrder(nil))
        #expect(!LinuxApps.isDesktop("org.omarchy.btop"))
        #expect(!LinuxApps.isDesktop(nil))
    }

    @Test("Only the main group of a desktop entry counts")
    func entry() {
        let values = DesktopApps.entry("""
            # a comment
            [Desktop Entry]
            Name = Plain
            Exec=plain %F
            Comment=a=b
            [Desktop Action new]
            Name=New window
            """)
        #expect(values == ["Name": "Plain", "Exec": "plain %F", "Comment": "a=b"])
    }
}

@Suite struct LinuxInputTests {
    @Test("Letters are whole, and a terminal gets no commands")
    func characters() {
        // An A with a ring above that comes as two characters is typed as one.
        #expect(Keyboard.characters("A\u{30A}s") == [0xC5, 0x73])
        #expect(Keyboard.characters("a\r\nb\tc\u{1B}[2J\u{7F}\u{9B}") == Array("a\nb\tc[2J".unicodeScalars).map(\.value))
        #expect(Keyboard.characters("日本€") == [0x65E5, 0x672C, 0x20AC])
    }

    private func node(_ parent: Int, _ role: UInt32, _ frame: CGRect) -> A11yNode {
        A11yNode(
            parent: parent, bus: "", path: "", role: role, states: [], name: "", description: "", value: nil,
            placeholder: nil, frame: frame, hasAction: false, hasEditableText: false
        )
    }

    @Test("A page in the screen's own pixels is brought back to the window's")
    func scaledPage() {
        // Chromium at scale 2: the toolbar in logical pixels, the page not.
        let nodes = [
            node(-1, 23, CGRect(x: 0, y: 0, width: 1000, height: 700)),
            node(0, 43, CGRect(x: 10, y: 10, width: 30, height: 20)),
            node(0, 39, CGRect(x: 0, y: 100, width: 1000, height: 600)),
            node(2, 82, CGRect(x: 0, y: 200, width: 2000, height: 1200)),
            node(3, 43, CGRect(x: 400, y: 300, width: 100, height: 40)),
        ]
        let result = Applications.logical(nodes, scale: 2, window: CGSize(width: 1000, height: 700))
        #expect(result[1].frame == nodes[1].frame)
        #expect(result[4].frame == CGRect(x: 200, y: 150, width: 50, height: 20))
        #expect(Applications.logical(nodes, scale: 1, window: CGSize(width: 1000, height: 700)).map(\.frame) == nodes.map(\.frame))
    }

    @Test("A paragraph is a text only when it has words itself")
    func paragraph() {
        var said = node(0, 73, .zero), part = node(1, 116, .zero)
        said.value = "\u{FFFC}"
        part.name = "Green tea is steeped for two minutes."
        func role(_ nodes: [A11yNode]) -> String? {
            AXUIElement(.init(pid: 1, nodes: nodes, origin: .zero, isPartial: false), 1).attribute("AXRole") as? String
        }
        #expect(role([node(-1, 23, .zero), said, part]) == "AXGroup")
        #expect(role([node(-1, 23, .zero), said]) == "AXStaticText")
        said.value = "Green tea"
        #expect(role([node(-1, 23, .zero), said, part]) == "AXStaticText")
    }

    @Test("A program that is started inherits no open file")
    func launch() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("skyfall-launch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let list = folder.appendingPathComponent("files"), held = folder.appendingPathComponent("held")
        #expect(FileManager.default.createFile(atPath: held.path, contents: Data()))
        // Without O_CLOEXEC, as a library may open it.
        let file = open(held.path, O_RDONLY)
        #expect(file > 2)
        defer { close(file) }
        #expect(HostCommand.start(["sh", "-c", "ls -l /proc/$$/fd > \"$0.new\"; mv \"$0.new\" \"$0\"", list.path]))
        var files = ""
        for _ in 0..<100 where files.isEmpty {
            usleep(20_000)
            files = (try? String(contentsOf: list, encoding: .utf8)) ?? ""
        }
        #expect(files.contains("/dev/null"))
        #expect(!files.contains("held"))
    }
}

@Suite struct LinuxModelTests {
    @Test("A token that begins with an accent is read whole")
    func accentToken() {
        #expect(serverJSON("{\"content\":\"\u{301}a\"}")?.get("content")?.stringValue == "\u{301}a")
        #expect(serverJSON("nothing") == nil)
    }

    @Test("Choosing a value covers the whole request", arguments: [
        ("set the country to Norway", ["clicked Country", "clicked Norway"]),
        ("choose Sweden as the country", ["clicked Country", "clicked Sweden"]),
    ])
    func setting(goal: String, done: [String]) {
        #expect(uncoveredWords(goal: goal, done: done, appName: nil).isEmpty)
    }

    @Test("A timer that is not set is still to do")
    func timer() {
        #expect(!uncoveredWords(goal: "set a timer for ten minutes", done: ["opened Clock"], appName: "Clock").isEmpty)
    }

    @Test("Where a model points is read in the form each family answers in", arguments: [
        (PointingStyle.gemma, #"```json [ {"box_2d": [403, 183, 622, 313], "label": "store 7"} ] ```"#, 512, 248),
        (.gemma, "[812, 40]", 812, 40),
        (.holo, #"{"x": 40, "y": 812}"#, 812, 40),
        (.qwen, #"{"coordinate": [40, 812]}"#, 812, 40),
        (.qwen, "(40, 812)", 812, 40),
    ])
    func points(style: PointingStyle, answer: String, y: Int64, x: Int64) throws {
        let point = try #require(style.point(answer))
        #expect(point == (y, x))
    }

    @Test("Prose and points outside the picture are no answer", arguments: [
        "The store is on the left.", #"{"coordinate": [40, 1812]}"#, "",
    ])
    func noPoint(answer: String) {
        #expect(PointingStyle.qwen.point(answer) == nil)
        #expect(PointingStyle.gemma.point(answer) == nil)
    }
}

/// Outside the suite, whose own test is named the same.
private func wish(_ said: String) -> Setting? { setting(said) }

/// Picks the first thing it is offered and is sure of it, and says no when it
/// is asked whether that was right: what the published models do at worst.
private final class SureOfAnything: Model, @unchecked Sendable {
    var name: String { "sure" }
    var loadMs: Double { 0 }
    var needsSecondLook: Bool { true }
    func ensureReady() throws -> Double { 0 }
    func prepare(_ elements: [ModelElement]) throws -> Double { 0 }
    func decide(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision { ModelDecision(index: 0, p: 0.98) }
    func ground(image: URL, target: String) throws -> GroundPoint { GroundPoint(y: 500, x: 500) }
    func verify(label: String, role: String, task: String) throws -> VerifyResult {
        VerifyResult(text: "no", pYes: 0.2, firstTokenMs: 0, totalMs: 0)
    }
}

/// The sentences the published models get wrong, read by rule.
@Suite struct PlainWordsTests {
    @Test("Set, change and switch a named thing to a value", arguments: [
        ("set the language to French", "language", "French"), ("Change my phone number to 555 0134", "phone number", "555 0134"),
        ("set the quantity field to 3.", "quantity", "3"),
    ])
    func setting(said: String, name: String, value: String) {
        #expect(wish(said) == Setting(name: name, value: value))
    }

    @Test("A list is opened and its value clicked; a field gets the value in place of what it holds")
    func steps() throws {
        let list = Element(id: "A", role: "AXPopUpButton", label: "Language", x: 0, y: 0, width: 10, height: 10, enabled: true)
        let option = Element(id: "B", role: "AXMenuItem", label: "French", x: 0, y: 10, width: 10, height: 10, enabled: true)
        let field = Element(id: "C", role: "AXTextField", label: "Quantity", x: 0, y: 20, width: 10, height: 10, enabled: true)
        func step(_ said: String, _ elements: [Element], _ done: [String]) throws -> String {
            let wanted = try #require(wish(said))
            return settingStep(wanted, in: elements, done: done).map { "\($0)" } ?? "none"
        }
        #expect(try step("set the language to French", [list, field], []).contains("Language"))
        #expect(try step("set the language to French", [list, option, field], ["click Language"]).contains("French"))
        #expect(try step("set the language to Klingon", [list, option], ["click Language"]) == "none")
        #expect(try step("set the quantity to 3", [list, field], []).hasPrefix("click"))
        #expect(try step("set the quantity to 3", [list, field], ["click Quantity"]).hasPrefix("press"))
        #expect(try step("set the quantity to 3", [list, field], ["click Quantity", "press \u{2318}A"]).hasPrefix("type"))
        #expect(isSet(try #require(wish("set the quantity to 3")), done: [#"type "3" into Quantity"#]))
    }

    @Test("Text and the key after it are two things")
    func typeAndPress() {
        #expect(parseRequest("type 12*12 and press enter") == .compound([.type(text: "12*12"), .press(KeyCombo(machine: "enter")!)]))
        #expect(parseRequest("type how to press enter twice") == .single(.type(text: "how to press enter twice")))
    }

    @Test("To the end of a page, and only a step otherwise")
    func scrolling() {
        #expect(parseRequest("scroll to the bottom") == .single(.scroll(.down, amount: 60)))
        #expect(parseRequest("scroll all the way up") == .single(.scroll(.up, amount: 60)))
        #expect(parseRequest("scroll to the top of the page") == .single(.scroll(.up, amount: 60)))
        #expect(parseRequest("scroll down") == .single(.scroll(.down, amount: 1)))
    }

    @Test("Words that are to be typed do not point back at the last request")
    func typedWords() {
        #expect(!isFollowUpReference(withoutTypedText("type I will send it on Monday in the message field")))
        #expect(!isFollowUpReference(withoutTypedText("type one two three in the message field")))
        #expect(isFollowUpReference(withoutTypedText("type good morning to all in it")))
        #expect(isFollowUpReference(withoutTypedText("type it again")))
        #expect(isFollowUpReference(withoutTypedText("click that one")))
    }

    @Test("A word answered to by one click does not vouch for the next")
    func secondLook() throws {
        func next(_ goal: String, _ done: [String], _ labels: [(String, String)]) throws -> String {
            let elements = labels.enumerated().map { index, it in
                Element(id: "\(index)", role: it.0, label: it.1, x: 0, y: Double(index) * 20, width: 10, height: 10, enabled: true)
            }
            return "\(try planNextStep(goal: goal, done: done, elements: elements, appName: "Browser", model: SureOfAnything()).step)"
        }
        // "Map" was clicked for it; the tab of that name is not the star.
        #expect(try next("the star on the map", ["click Map"], [("AXRadioButton", "Map - Town library")]) == "stuck")
        #expect(try next("the star on the map", [], [("AXWebArea", "Map - Town library")]) == "stuck")
        #expect(try next("open the events and the poetry evening", ["click Events"], [("AXLink", "Poetry evening")]).contains("Poetry evening"))
        // Neither the right control nor said to be.
        #expect(try next("click the trash icon", [], [("AXButton", "Close")]) == "stuck")
        #expect(try next("click the trash icon", [], [("AXButton", "Shop")]) == "stuck")
    }

    @Test("What is pressed comes before what is only read")
    func controls() {
        let heading = Element(id: "A", role: "AXHeading", label: "Shop", x: 0, y: 0, width: 10, height: 10, enabled: true)
        let link = Element(id: "B", role: "AXLink", label: "Shop", x: 0, y: 20, width: 10, height: 10, enabled: true)
        #expect(namedControls("click on shop", phrase: "on shop", in: [heading, link]) == [1])
        #expect(namedControls("click on shop", phrase: "on shop", in: [link, link]).count == 2)
        #expect(sortedBy("sort the list by price") == "price")
    }

    @Test("Of a long page a question gets the lines about it, in their order")
    func lines() {
        let texts = ["The shop opens at ten.", "Rain is likely.", "The keeper was called Marten.", "It was late.", "The keeper had a dog."]
        #expect(linesFor("who is the keeper?", of: texts, limit: 1000) == texts)
        #expect(linesFor("what was the keeper called?", of: texts, limit: 55) == [texts[2], texts[4]])
        let prompt = treeAnswerPrompt([], question: "Who?", text: texts)
        #expect(prompt.contains("Text on the screen:\nThe shop opens at ten.\nRain"))
        #expect(!treeAnswerPrompt([], question: "Who?").contains("Text on the screen"))
    }
}
#endif

private let omarchyInstallFixture = #"""
{
  // Comments and trailing commas are part of the menu's JSONC.
  "install.package": {"label":"Package","action":"xdg-terminal-exec --app-id=org.omarchy.terminal omarchy-pkg-install"},
  "install.aur": {"label":"AUR","action":"xdg-terminal-exec --app-id=org.omarchy.terminal omarchy-pkg-aur-install"},
  "install.browser": {"label":"Browser"},
  "install.browser.chrome": {
    "label":"Chrome",
    "disabled":"omarchy-pkg-present google-chrome",
    "action":"omarchy-launch-floating-terminal-with-presentation 'omarchy-install-browser chrome'",
  },
  "install.browser.chromium": {
    "label":"Chromium",
    "disabled":"omarchy-pkg-present chromium",
    "action":"omarchy-launch-floating-terminal-with-presentation 'omarchy-install-browser chromium'",
  },
  "install.webapp": {"label":"Web App","action":"omarchy-launch-floating-terminal-with-presentation omarchy-webapp-install"},
  "install.style.theme": {"label":"Theme","action":"omarchy-launch-floating-terminal-with-presentation omarchy-theme-install"},
  "install.style.font": {"label":"Font"},
  "install.style.font.fira": {
    "label":"Fira Code",
    "action":"omarchy-install-font 'Fira Code' ttf-firacode-nerd 'FiraCode Nerd Font'",
  },
  "install.ai.desktop.t3-code": {
    "label":"T3 Code",
    "disabled":"[[ -f \"$HOME/.local/share/t3code/T3-Code.AppImage\" ]]",
    "action":"omarchy-launch-floating-terminal-with-presentation omarchy-install-ai-t3-code",
  },
  "install.ai.desktop.claude": {
    "label":"Claude Desktop",
    "when":"omarchy-region-global",
    "disabled":"omarchy-pkg-present claude-desktop",
    "action":"omarchy-launch-floating-terminal-with-presentation omarchy-install-ai-claude",
  },
  "install.ai.cli.claude": {
    "label":"Claude Code",
    "disabled":"omarchy-pkg-present claude-code",
    "action":"omarchy-launch-floating-terminal-with-presentation 'omarchy-install-ai-cli claude'",
  },
  "install.ai.desktop.chatgpt": {
    "label":"ChatGPT Desktop",
    "disabled":"omarchy-pkg-present openai-codex-desktop",
    "action":"omarchy-launch-floating-terminal-with-presentation omarchy-install-ai-chatgpt",
  },
  "install.ai.cli.codex": {
    "label":"Codex",
    "disabled":"omarchy-pkg-present openai-codex",
    "action":"omarchy-launch-floating-terminal-with-presentation 'omarchy-install-ai-cli codex'",
  },
  "install.editor.vscode": {
    "label":"VSCode",
    "disabled":"omarchy-pkg-present visual-studio-code-bin",
    "action":"omarchy-launch-floating-terminal-with-presentation omarchy-install-editor-vscode",
  },
  "install.cli.github": {
    "label":"GitHub",
    "disabled":"omarchy-pkg-present github-cli",
    "action":"omarchy-launch-floating-terminal-with-presentation omarchy-pkg-add-curated github-cli",
  },
  "install.ai.cli.copilot": {
    "label":"GitHub Copilot",
    "disabled":"omarchy-pkg-present github-copilot-cli",
    "action":"omarchy-launch-floating-terminal-with-presentation 'omarchy-install-ai-cli copilot'",
  },
  "install.service.bitwarden": {
    "label":"Bitwarden",
    "disabled":"omarchy-pkg-present bitwarden",
    "action":"omarchy-install-and-launch Bitwarden 'bitwarden bitwarden-cli' bitwarden",
  },
  "install.gaming.retro-launcher": {"label":"RetroArch Game Launcher","action":"omarchy-games-retro-install"},
  "install.windows": {
    "label":"Windows",
    "when":"omarchy-hw-x86",
    "disabled":"[[ -f $HOME/.local/share/applications/windows-vm.desktop ]]",
    "action":"omarchy-launch-floating-terminal-with-presentation 'omarchy-windows-vm install'",
  },
  "install.development.go": {
    "label":"Go",
    "disabled":"[[ -d $HOME/.local/share/mise/installs/go ]]",
    "action":"omarchy-launch-floating-terminal-with-presentation 'omarchy-install-dev-env go'",
  },
}
"""#

private func omarchyFixture() throws -> OmarchyInstallCatalog {
    try #require(OmarchyInstall.parse(jsonc: omarchyInstallFixture))
}

@Suite struct OmarchyInstallCatalogTests {
    private func matchedID(_ query: String, in catalog: OmarchyInstallCatalog) -> String? {
        guard case .entry(let entry) = catalog.match(query) else { return nil }
        return entry.id
    }

    @Test("The menu's JSONC is read, and installer rows carry their package names")
    func parsing() throws {
        let catalog = try omarchyFixture()
        let t3 = try #require(catalog.entry(id: "install.ai.desktop.t3-code"))
        #expect(t3.label == "T3 Code")
        #expect(t3.action == "omarchy-launch-floating-terminal-with-presentation omarchy-install-ai-t3-code")
        #expect(t3.disabled == "[[ -f \"$HOME/.local/share/t3code/T3-Code.AppImage\" ]]")
        let fira = try #require(catalog.entry(id: "install.style.font.fira"))
        #expect(fira.packageNames == ["ttf-firacode-nerd"])
        let bitwarden = try #require(catalog.entry(id: "install.service.bitwarden"))
        #expect(Set(bitwarden.packageNames) == ["bitwarden", "bitwarden-cli"])
        let chrome = try #require(catalog.entry(id: "install.browser.chrome"))
        #expect(chrome.packageNames == ["google-chrome"])
        #expect(catalog.entry(id: "install.gaming.retro-launcher")?.packageNames == [])
        // A row without an action is a submenu, not something to run.
        #expect(catalog.entry(id: "install.browser")?.isAction == false)
    }

    @Test("Spoken names find their Omarchy installer row", arguments: [
        ("t3 code", "install.ai.desktop.t3-code"),
        ("t3", "install.ai.desktop.t3-code"),
        ("t3code", "install.ai.desktop.t3-code"),
        ("google chrome", "install.browser.chrome"),
        ("chrome", "install.browser.chrome"),
        ("vs code", "install.editor.vscode"),
        ("visual studio code", "install.editor.vscode"),
        ("chat gpt", "install.ai.desktop.chatgpt"),
        ("claude code", "install.ai.cli.claude"),
        ("claude desktop", "install.ai.desktop.claude"),
        ("github", "install.cli.github"),
        ("github cli", "install.cli.github"),
        ("fira code", "install.style.font.fira"),
        ("fonts", "install.style.font"),
        ("web apps", "install.webapp"),
        ("themes", "install.style.theme"),
    ])
    func matching(query: String, id: String) throws {
        let catalog = try omarchyFixture()
        #expect(matchedID(query, in: catalog) == id)
    }

    @Test("A shared prefix is a question, not a guess")
    func ambiguous() throws {
        let catalog = try omarchyFixture()
        guard case .ambiguous(let claude) = catalog.match("claude") else {
            Issue.record("claude should be ambiguous")
            return
        }
        #expect(Set(claude.map(\.id)) == ["install.ai.cli.claude", "install.ai.desktop.claude"])
        guard case .ambiguous(let chrom) = catalog.match("chrom") else {
            Issue.record("chrom should be ambiguous between Chrome and Chromium")
            return
        }
        #expect(Set(chrom.map(\.id)) == ["install.browser.chrome", "install.browser.chromium"])
        guard case .ambiguous(let git) = catalog.match("git") else {
            Issue.record("git should begin two GitHub rows")
            return
        }
        #expect(Set(git.map(\.id)) == ["install.cli.github", "install.ai.cli.copilot"])
    }

    @Test("Unknown names are not guessed", arguments: ["flux capacitor", "quantum compiler", ""])
    func unknown(query: String) throws {
        #expect(try omarchyFixture().match(query) == .none)
    }

    @Test("A user extension overrides fields and adds installers")
    func extensionMerge() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("skyfall-install-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shipped = folder.appendingPathComponent("menu.jsonc")
        let user = folder.appendingPathComponent("user.jsonc")
        try omarchyInstallFixture.write(to: shipped, atomically: true, encoding: .utf8)
        try #"""
        {
          "install.ai.desktop.t3-code": {"label": "T3 Code Nightly"},
          "install.personal.notes": {"label": "Notes", "action": "omarchy-launch-editor ~/notes"},
        }
        """#.write(to: user, atomically: true, encoding: .utf8)
        let catalog = OmarchyInstall.load(paths: [shipped.path, user.path])
        let t3 = try #require(catalog.entry(id: "install.ai.desktop.t3-code"))
        #expect(t3.label == "T3 Code Nightly")
        #expect(t3.action == "omarchy-launch-floating-terminal-with-presentation omarchy-install-ai-t3-code")
        #expect(catalog.entry(id: "install.personal.notes")?.action == "omarchy-launch-editor ~/notes")
    }
}

@Suite struct OmarchyInstallLinkTests {
    @Test("A curated link names a row, never a command")
    func curated() throws {
        let catalog = try omarchyFixture()
        let entry = try #require(catalog.entry(id: "install.ai.desktop.t3-code"))
        let link = try #require(OmarchyInstall.curatedLink(for: entry))
        #expect(OmarchyInstall.parseLink(link, catalog: catalog) == .curated(entry, force: false))
        let forced = try #require(OmarchyInstall.curatedLink(for: entry, force: true))
        #expect(OmarchyInstall.parseLink(forced, catalog: catalog) == .curated(entry, force: true))
        // A submenu has no action to run.
        let submenu = try #require(catalog.entry(id: "install.browser"))
        #expect(OmarchyInstall.curatedLink(for: submenu) == nil)
    }

    @Test("Package links carry one valid Arch package name")
    func packages() throws {
        let catalog = try omarchyFixture()
        let link = try #require(OmarchyInstall.packageLink(name: "g++", aur: true))
        #expect(OmarchyInstall.parseLink(link, catalog: catalog) == .package(name: "g++", aur: true))
        let repo = try #require(OmarchyInstall.packageLink(name: "jq", aur: false))
        #expect(OmarchyInstall.parseLink(repo, catalog: catalog) == .package(name: "jq", aur: false))
        #expect(OmarchyInstall.packageLink(name: "--evil", aur: false) == nil)
        #expect(OmarchyInstall.packageLink(name: "jq;rm", aur: false) == nil)
    }

    @Test("Picker links carry only the two fixed keys")
    func pickers() throws {
        let catalog = try omarchyFixture()
        let packages = try #require(OmarchyInstall.pickerLink(.packages))
        let aur = try #require(OmarchyInstall.pickerLink(.aur))
        #expect(OmarchyInstall.parseLink(packages, catalog: catalog) == .picker(.packages))
        #expect(OmarchyInstall.parseLink(aur, catalog: catalog) == .picker(.aur))
    }

    @Test("Links that carry anything else do nothing", arguments: [
        "omarchy-install:curated?id=install.evil",
        "omarchy-install:curated?id=install.browser",
        "omarchy-install:curated?id=install.ai.desktop.t3-code&action=rm+-rf+%2F",
        "omarchy-install:curated?id=install.ai.desktop.t3-code&force=maybe",
        "omarchy-install:curated?id=install.ai.desktop.t3-code&id=install.browser.chrome",
        "omarchy-install:pkg?name=--evil",
        "omarchy-install:pkg?name=jq%3Brm",
        "omarchy-install:pkg?name=JQ",
        "omarchy-install:pkg?name=jq&aur=maybe",
        "omarchy-install:pkg?name=jq&extra=1",
        "omarchy-install:picker?kind=evil",
        "omarchy-install:picker?kind=packages&x=1",
        "omarchy-install:other",
        "https://example.com",
        "omarchy-install:",
    ])
    func rejected(link: String) throws {
        let catalog = try omarchyFixture()
        #expect(OmarchyInstall.parseLink(link, catalog: catalog) == nil)
        #expect(!OmarchyInstall.open(link))
        #expect(!DesktopApps.open(link))
    }
}

@Suite struct OmarchyInstallPlanTests {
    private func plan(
        _ task: String, catalog: OmarchyInstallCatalog,
        status: @escaping (OmarchyInstallEntry) -> OmarchyInstallStatus = { _ in .available },
        installed: @escaping (String) -> Bool = { _ in false },
        repo: @escaping (String) -> Bool = { _ in false }
    ) -> InstantPlan? {
        omarchyInstallPlan(
            task, catalog: catalog, status: status, packageInstalled: installed, packageInRepo: repo
        )
    }

    private func openApp(_ plan: InstantPlan?) -> AppRef? {
        guard case .open(let app)? = plan?.steps.first else { return nil }
        return app
    }

    @Test("Install t3 code resolves to Omarchy's T3 Code installer")
    func t3Code() throws {
        let catalog = try omarchyFixture()
        let result = plan("install t3 code", catalog: catalog)
        #expect(result?.confirmation == true)
        let app = try #require(openApp(result))
        let entry = try #require(catalog.entry(id: "install.ai.desktop.t3-code"))
        #expect(app.bundleId == "omarchy.install.curated.ai.desktop.t3-code")
        #expect(app.name == "T3 Code")
        #expect(app.url == OmarchyInstall.curatedLink(for: entry))
        #expect(LinuxApps.isDesktop(app.bundleId))
        #expect(LinuxApps.isInstallOrder(app.bundleId))
    }

    @Test("Spoken aliases resolve to curated installers", arguments: [
        ("install google chrome", "install.browser.chrome", "Chrome"),
        ("install vs code", "install.editor.vscode", "VSCode"),
        ("install visual studio code", "install.editor.vscode", "VSCode"),
        ("install fira code", "install.style.font.fira", "Fira Code"),
        ("install bitwarden", "install.service.bitwarden", "Bitwarden"),
        ("please install t3 code", "install.ai.desktop.t3-code", "T3 Code"),
    ])
    func curated(task: String, id: String, name: String) throws {
        let catalog = try omarchyFixture()
        let app = try #require(openApp(plan(task, catalog: catalog)))
        #expect(app.bundleId == "omarchy.install.curated." + String(id.dropFirst("install.".count)))
        #expect(app.name == name)
    }

    @Test("A reinstall runs the installer even when the row says installed")
    func reinstall() throws {
        let catalog = try omarchyFixture()
        let entry = try #require(catalog.entry(id: "install.browser.chrome"))
        let result = plan("reinstall chrome", catalog: catalog, status: { _ in .alreadyInstalled })
        #expect(result?.confirmation == true)
        let app = try #require(openApp(result))
        let url = try #require(app.url)
        #expect(OmarchyInstall.parseLink(url, catalog: catalog) == .curated(entry, force: true))
    }

    @Test("A curated row already installed is an answer, and one that does not apply is declined")
    func curatedStatus() throws {
        let catalog = try omarchyFixture()
        guard case .answer(let text)? = plan(
            "install chrome", catalog: catalog, status: { _ in .alreadyInstalled }
        )?.steps.first else {
            Issue.record("installed Chrome should answer")
            return
        }
        #expect(text == "Chrome is already installed.")
        guard case .decline(let reason)? = plan(
            "install windows", catalog: catalog, status: { _ in .unavailable }
        )?.steps.first else {
            Issue.record("unavailable Windows should decline")
            return
        }
        #expect(reason == "Windows is not available on this machine.")
    }

    @Test("A shared installer prefix asks which one")
    func ambiguous() throws {
        let catalog = try omarchyFixture()
        guard case .ask(let question)? = plan("install claude", catalog: catalog)?.steps.first else {
            Issue.record("claude should ask")
            return
        }
        #expect(question.contains("Claude Code"))
        #expect(question.contains("Claude Desktop"))
    }

    @Test("Unknown multiword requests are declined; single names are packages")
    func unknown() throws {
        let catalog = try omarchyFixture()
        guard case .decline(let reason)? = plan("install flux capacitor", catalog: catalog)?.steps.first else {
            Issue.record("unknown multiword should decline")
            return
        }
        #expect(reason.contains("flux capacitor"))
        guard case .decline? = plan("install ../evil", catalog: catalog)?.steps.first else {
            Issue.record("invalid package should decline")
            return
        }
        #expect(plan("open t3 code", catalog: catalog) == nil)
        #expect(plan("installer t3 code", catalog: catalog) == nil)
    }

    @Test("Install apps opens the install page; pickers open the package pickers")
    func navigation() throws {
        let catalog = try omarchyFixture()
        let menu = plan("install apps", catalog: catalog)
        let menuApp = try #require(openApp(menu))
        #expect(menuApp.bundleId == "omarchy.menu.install")
        #expect(menuApp.url == "omarchy-menu:install")
        #expect(menu?.confirmation == false)
        #expect(LinuxApps.isDesktop(menuApp.bundleId))
        #expect(!LinuxApps.isInstallOrder(menuApp.bundleId))
        for task in ["install", "install something", "install software", "install desktop apps"] {
            #expect(openApp(plan(task, catalog: catalog))?.url == "omarchy-menu:install")
        }
        for (task, kind) in [("install packages", "packages"), ("install a package", "packages"),
                             ("install package", "packages"), ("install from the repos", "packages"),
                             ("install from the AUR", "aur"), ("install aur packages", "aur"),
                             ("install packages from the AUR", "aur"), ("install yay packages", "aur")] {
            let result = plan(task, catalog: catalog)
            let app = try #require(openApp(result))
            #expect(app.url == "omarchy-install:picker?kind=\(kind)")
            #expect(app.bundleId == "omarchy.install.picker.\(kind)")
            #expect(result?.confirmation == false)
            #expect(LinuxApps.isDesktop(app.bundleId))
            #expect(!LinuxApps.isInstallOrder(app.bundleId))
        }
        // A submenu row opens that page of the install menu.
        let browser = try #require(openApp(plan("install browser", catalog: catalog)))
        #expect(browser.url == "omarchy-menu:install.browser")
        #expect(browser.bundleId == "omarchy.menu.install.browser")
        let font = try #require(openApp(plan("install fonts", catalog: catalog)))
        #expect(font.url == "omarchy-menu:install.style.font")
    }

    @Test("A package that is installed is an answer")
    func packageInstalled() throws {
        let catalog = try omarchyFixture()
        guard case .answer(let text)? = plan(
            "install jq", catalog: catalog, installed: { $0 == "jq" }
        )?.steps.first else {
            Issue.record("installed jq should answer")
            return
        }
        #expect(text == "jq is already installed.")
        guard case .answer(let jq)? = plan(
            "install package jq", catalog: catalog, installed: { $0 == "jq" }
        )?.steps.first else {
            Issue.record("explicit package jq should answer")
            return
        }
        #expect(jq == "jq is already installed.")
        guard case .decline(let reason)? = plan(
            "reinstall jq", catalog: catalog, installed: { $0 == "jq" }
        )?.steps.first else {
            Issue.record("reinstalling an installed package should decline")
            return
        }
        #expect(reason.contains("remove it first"))
    }

    @Test("A repository package goes through omarchy pkg add, otherwise the AUR")
    func packages() throws {
        let catalog = try omarchyFixture()
        let repo = plan("install jq", catalog: catalog, repo: { $0 == "jq" })
        let repoApp = try #require(openApp(repo))
        #expect(repoApp.bundleId == "omarchy.install.pkg.jq")
        #expect(repoApp.name == "jq")
        #expect(OmarchyInstall.parseLink(try #require(repoApp.url), catalog: catalog) == .package(name: "jq", aur: false))
        #expect(repo?.confirmation == true)
        #expect(LinuxApps.isInstallOrder(repoApp.bundleId))
        let aur = plan("install some-aur-pkg", catalog: catalog)
        let aurApp = try #require(openApp(aur))
        #expect(OmarchyInstall.parseLink(try #require(aurApp.url), catalog: catalog)
            == .package(name: "some-aur-pkg", aur: true))
        // An explicit AUR request stays on the AUR path even when a repository has the name.
        let explicit = plan("install jq from the AUR", catalog: catalog, repo: { _ in true })
        let explicitApp = try #require(openApp(explicit))
        #expect(OmarchyInstall.parseLink(try #require(explicitApp.url), catalog: catalog)
            == .package(name: "jq", aur: true))
        let explicitPackage = plan("install package jq", catalog: catalog, repo: { _ in true })
        #expect(OmarchyInstall.parseLink(try #require(openApp(explicitPackage)?.url), catalog: catalog)
            == .package(name: "jq", aur: false))
        let yay = plan("install yay", catalog: catalog)
        #expect(OmarchyInstall.parseLink(try #require(openApp(yay)?.url), catalog: catalog)
            == .package(name: "yay", aur: true))
    }

    @Test("A real package name wins over a catalog prefix")
    func packageFirst() throws {
        let catalog = try omarchyFixture()
        // git begins GitHub and GitHub Copilot, but install git is the package.
        guard case .answer(let text)? = plan(
            "install git", catalog: catalog, installed: { $0 == "git" }, repo: { _ in true }
        )?.steps.first else {
            Issue.record("installed git should answer")
            return
        }
        #expect(text == "git is already installed.")
        let code = plan("install code", catalog: catalog, repo: { $0 == "code" })
        let app = try #require(openApp(code))
        #expect(OmarchyInstall.parseLink(try #require(app.url), catalog: catalog) == .package(name: "code", aur: false))
        // Not a package anywhere: the unique catalog prefix still resolves.
        let t3 = plan("install t3", catalog: catalog)
        #expect(openApp(t3)?.bundleId == "omarchy.install.curated.ai.desktop.t3-code")
    }

    @Test("Package-only punctuation keeps a single name a package")
    func packagePunctuation() throws {
        let catalog = try omarchyFixture()
        let gpp = plan("install g++", catalog: catalog)
        #expect(OmarchyInstall.parseLink(try #require(openApp(gpp)?.url), catalog: catalog)
            == .package(name: "g++", aur: true))
        let goEdge = plan("install go@edge", catalog: catalog)
        #expect(OmarchyInstall.parseLink(try #require(openApp(goEdge)?.url), catalog: catalog)
            == .package(name: "go@edge", aur: true))
    }
}
