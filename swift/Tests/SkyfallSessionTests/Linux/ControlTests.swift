#if os(Linux)
import Foundation
import LinuxDesktop
import SkyfallCore
import Testing
@testable import SkyfallSession

@Suite(.serialized) struct ControlTests {
    /// One end of a conversation with the acting program.
    private final class Line {
        let descriptor: Int32
        private var rest = Data()

        init(_ url: URL) throws {
            descriptor = try #require(UnixSocket.connect(path: url.path, timeoutMs: 15000))
        }
        deinit { close(descriptor) }

        func send(_ text: String) { #expect(UnixSocket.write(descriptor, Data((text + "\n").utf8))) }

        func next() throws -> [String: Any] {
            while true {
                if let end = rest.firstIndex(of: 0x0A) {
                    let line = Data(rest[..<end])
                    rest = Data(rest[rest.index(after: end)...])
                    return try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
                }
                rest += try #require(UnixSocket.readSome(descriptor))
            }
        }
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [ControlCall] = []
        var all: [ControlCall] { lock.withLock { list } }
        func add(_ call: ControlCall) { lock.withLock { list.append(call) } }
    }

    private func serve(isPanel: Bool) throws -> (server: ControlServer, url: URL, calls: Calls) {
        let url = URL(fileURLWithPath: "/tmp/skyfall-test-\(UUID().uuidString.prefix(8))/control.sock")
        let calls = Calls()
        let server = ControlServer(url: url, isPanel: { _ in isPanel }) { call in
            calls.add(call)
            return call.text == "no" ? "No." : nil
        }
        try server.start()
        return (server, url, calls)
    }

    private func end(_ server: ControlServer, _ url: URL) {
        server.stop()
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @Test("Keys are called what they are called here")
    func keys() {
        #expect(ControlState.keysAsHere("Press \u{2318}W") == "Press Ctrl+W")
        #expect(ControlState.keysAsHere("press \u{21E7}\u{2318}T") == "press Ctrl+Shift+T")
        #expect(ControlState.keysAsHere("Save draft") == "Save draft")
    }

    @Test("What only the panel may say", arguments: [
        #"{"act":"confirm"}"#, #"{"act":"allow","value":"once"}"#, #"{"act":"allow","value":"always"}"#,
        #"{"act":"policy","value":"always"}"#, #"{"act":"policy","value":"neverAsk"}"#, #"{"act":"agents","value":"act"}"#,
        #"{"act":"card","value":"open"}"#,
    ])
    func panelOnly(call: String) throws {
        let (server, url, calls) = try serve(isPanel: false)
        defer { end(server, url) }
        let line = try Line(url)
        line.send(call)
        #expect((try line.next()["error"] as? String)?.contains("Only the panel") == true)
        #expect(calls.all.isEmpty)
    }

    @Test("What everyone may say", arguments: [
        #"{"act":"stop"}"#, #"{"act":"allow","value":"show"}"#, #"{"act":"policy","value":"showOnly"}"#,
        #"{"act":"agents","value":"off"}"#, #"{"act":"ask","text":"scroll down"}"#,
    ])
    func everyone(call: String) throws {
        let (server, url, calls) = try serve(isPanel: false)
        defer { end(server, url) }
        let line = try Line(url)
        line.send(call)
        #expect(try line.next().isEmpty)
        #expect(calls.all.count == 1)
    }

    @Test("Nonsense gets an answer, and the next line still works")
    func nonsense() throws {
        let (server, url, _) = try serve(isPanel: true)
        defer { end(server, url) }
        let line = try Line(url)
        for bad in ["hello", "{}", #"{"act":"erase"}"#] {
            line.send(bad)
            #expect(try line.next()["error"] != nil)
        }
        line.send(#"{"act":"ask","text":"no"}"#)
        #expect(try line.next()["error"] as? String == "No.")
    }

    @Test("Who watches gets the state at once and then what is new")
    func watching() throws {
        let (server, url, _) = try serve(isPanel: true)
        defer { end(server, url) }
        let line = try Line(url)
        line.send(#"{"act":"watch"}"#)
        #expect(try line.next()["phase"] as? String == "idle")
        var state = ControlState()
        state.phase = .working
        state.text = "<img src=x>\nsecond line"
        server.show(state)
        server.show(state)
        state.phase = .done
        server.show(state)
        #expect(try line.next()["text"] as? String == "<img src=x>\nsecond line")
        #expect(try line.next()["phase"] as? String == "done")
    }

    @Test("Others on this computer cannot reach it")
    func isPrivate() throws {
        let (server, url, _) = try serve(isPanel: true)
        defer { end(server, url) }
        func mode(_ path: String) throws -> Int {
            try #require(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber).intValue & 0o777
        }
        #expect(try mode(url.path) == 0o600)
        #expect(try mode(url.deletingLastPathComponent().path) == 0o700)
    }
}

/// Never where passwords are kept, whatever the person allows elsewhere.
@Suite struct HandSignsTests {
    private func answers(_ times: [Double]) -> [Bool] {
        var signs = HandSigns()
        return times.map { signs.isHand(atMs: $0) }
    }

    @Test func aKeyGoesDownAndComesUp() {
        #expect(answers([1000, 1090]) == [false, true])
    }

    @Test func aPageThatPutsTheCursorInAFieldIsNoHand() {
        #expect(answers([1000, 3000, 4500]) == [false, false, false])
    }
}

@Suite(.serialized) struct SecretsTests {
    private func makeHarness() throws -> LiveHarness {
        let url = SkyfallCore.repoRoot().appendingPathComponent("tests/fixtures/skyfall_fixture_tree.txt")
        return LiveHarness(tree: url, elements: try parseTreeFile(url), appName: "Skyfall Fixture")
    }

    @Test("Password managers are left alone", arguments: ["1password", "bitwarden", "org.keepassxc.KeePassXC"], [
        ActingPolicy.ask, .always, .neverAsk,
    ])
    func passwordManager(id: String, policy: ActingPolicy) async throws {
        let harness = try makeHarness()
        harness.driver.appIdentifierProvider = { _ in id }
        harness.session.setActingPolicy(policy)
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(!harness.postedAnything())
        #expect(!harness.collector.all.contains { if case .permissionRequest = $0 { true } else { false } })
        #expect(harness.collector.all.contains {
            if case .statusText(let text) = $0 { text.contains("where passwords are kept") } else { false }
        })
    }

    @Test("Nothing is typed into a password field, and the same words go into another one", arguments: [true, false])
    func passwordField(secure: Bool) async throws {
        let original = SkyfallCore.repoRoot().appendingPathComponent("tests/fixtures/skyfall_fixture_tree.txt")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("skyfall-tree-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        let role = secure ? SECURE_TEXT_ROLE : "AXTextField"
        try String(contentsOf: original, encoding: .utf8)
            .replacingOccurrences(of: "AXTextField|Name Field", with: "\(role)|Name Field")
            .write(to: url, atomically: true, encoding: .utf8)
        let harness = LiveHarness(tree: url, elements: try parseTreeFile(url), appName: "Skyfall Fixture")
        harness.driver.focusedFieldProvider = { FocusedField(role: role, label: "Name Field", secure: secure) }
        harness.enableLive()
        harness.driver.submitRequest("type hunter2")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.postedAnything() != secure)
        #expect(harness.collector.all.contains {
            if case .statusText(let text) = $0 { text.contains("Type passwords yourself") } else { false }
        } == secure)
    }
}
#endif
