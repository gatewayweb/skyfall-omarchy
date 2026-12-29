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
