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
#endif
