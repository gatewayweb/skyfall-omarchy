#if os(Linux)
import Foundation
import Glibc
import LinuxDesktop
import SkyfallCore

// ---------------------------------------------------------------------------
// ControlLink: how the panel in Omarchy's bar and the command line reach the
// program that acts
//
// One line of JSON for each thing asked. After "watch" a line comes back each
// time something changed. The socket is a file only this person can open.
//
// A yes to a question ("Allow", "Confirm") and anything that asks less often
// is taken only from the process that draws Omarchy's bar. That keeps a coding
// agent, which can run any command, from answering its own questions by
// accident or on a whim. It is no wall against a program that means harm: one
// that runs as this person can do all that this person can.
// ---------------------------------------------------------------------------

struct ControlCall: Codable, Equatable, Sendable {
    enum Deed: String, Codable, Sendable {
        /// Do `text`, or with `show` only point at it.
        case ask
        case stop, undo, resume
        /// Get the model ready: the person is about to ask.
        case warm
        /// Answers: to a risky step, to "may Skyfall use this app?", to a question.
        case confirm, allow, answer
        /// Settings: `value` is the new one.
        case policy, agents
        case reload, quit, watch
        /// The panel's card came up ("open") or is gone: it must not be in a
        /// picture that Skyfall takes.
        case card
    }

    var act: Deed
    var text: String?
    var show: Bool?
    var value: String?
    /// The request a yes is about, so that a late click cannot meet the next one.
    var request: String?

    /// Only the panel may do these.
    var needsPanel: Bool {
        switch act {
        case .confirm, .card: true
        case .allow: value != "show"
        case .policy: value != ActingPolicy.showOnly.rawValue
        case .agents: value != "off"
        case .ask, .stop, .undo, .resume, .warm, .answer, .reload, .quit, .watch: false
        }
    }
}

/// What the panel shows, whole each time: whoever starts to watch late or
/// misses a line is right again with the next one.
struct ControlState: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case idle, working, paused
        /// Waiting for the person: for an app, for a risky step, for words.
        case permission, confirm, question
        case answer, declined, shown, done, stopped, failed
    }

    struct Line: Codable, Equatable, Sendable {
        var title: String
        var detail: String?
        /// done, now or next
        var state: String
    }

    var phase: Phase = .idle
    var id: String?
    var request: String?
    /// The coding agent that asked, when it was not the person.
    var by: String?
    var steps: [Line] = []
    /// One line: what goes on, an answer, a question, or what went wrong.
    var text: String?
    /// The step that waits for a yes, and why when no rule asked for it.
    var action: String?
    var doubt: String?
    var app: String?
    /// A yes or a no answers the question.
    var yesNo = false
    /// The place was found by eye, and the pointer was put on it.
    var isPointedAt = false
    /// The app can be allowed for good: it has a lasting name.
    var canAlways = false
    var undo: String?
    var policy = ActingPolicy.ask.rawValue
    var agents = "off"
    var model = ""

    init() {}

    /// "⌘W" as it is called here, where Skyfall presses Ctrl for Command.
    static func keysAsHere(_ text: String) -> String {
        guard text.contains(where: "\u{2318}\u{21E7}\u{2325}\u{2303}".contains) else { return text }
        return [("\u{21E7}\u{2318}", "Ctrl+Shift+"), ("\u{2325}\u{2318}", "Ctrl+Alt+"), ("\u{2318}", "Ctrl+"), ("\u{2303}", "Ctrl+"), ("\u{2325}", "Alt+"), ("\u{21E7}", "Shift+")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    init(_ snapshot: SessionSnapshot, agents: AgentSettings, model: String) {
        self.init(asIs: snapshot, agents: agents, model: model)
        text = text.map(Self.keysAsHere)
        action = action.map(Self.keysAsHere)
        steps = steps.map { Line(title: Self.keysAsHere($0.title), detail: $0.detail, state: $0.state) }
    }

    private init(asIs snapshot: SessionSnapshot, agents: AgentSettings, model: String) {
        policy = snapshot.policy.rawValue
        self.agents = agents.isOn ? agents.access.rawValue : "off"
        self.model = model
        undo = snapshot.undoOffer.map { _ in snapshot.performing?.label ?? "" }
        text = snapshot.statusText
        guard let request = snapshot.request else {
            if snapshot.statusIsError { phase = .failed }
            return
        }
        id = request.id
        self.request = request.text
        by = snapshot.requestedBy
        steps = snapshot.steps.map {
            Line(title: $0.title, detail: $0.detail, state: $0.status == .completed ? "done" : $0.status == .current ? "now" : "next")
        }
        if snapshot.paused {
            phase = .paused
            text = snapshot.pausedReason ?? text
        } else if snapshot.confirming {
            let details = snapshot.confirmDetails
            app = snapshot.permission?.name ?? details?.app
            action = details.map { $0.target.isEmpty ? $0.action : "\($0.action) \($0.target)" }
            doubt = details?.doubt
            isPointedAt = snapshot.proposedAction?.stage == .vision && snapshot.proposedAction?.point != nil
            if let permission = snapshot.permission {
                phase = .permission
                text = permission.question
                canAlways = permission.bundleId != nil
            } else {
                phase = .confirm
            }
        } else if let response = snapshot.response {
            finished(snapshot, response)
        } else {
            phase = .working
            if let partial = snapshot.partialAnswer { text = partial }
        }
    }

    private mutating func finished(_ snapshot: SessionSnapshot, _ response: ResponseStatus) {
        let action = snapshot.proposedAction
        switch response {
        case .cancelled: phase = .stopped
        case .failed: phase = .failed
        case .completed:
            if snapshot.statusIsError {
                phase = .failed
            } else if snapshot.shownOnly {
                phase = .shown
                text = action?.label ?? text
            } else {
                switch action?.kind {
                case .answer: (phase, text) = (.answer, action?.text ?? text)
                case .ask: (phase, text) = (.question, action?.question ?? text)
                case .decline: (phase, text) = (.declined, action?.text ?? text)
                case .point, .highlight: (phase, text) = (.shown, action?.label ?? text)
                default: phase = .done
                }
            }
        }
    }
}

enum ControlSocket {
    static let lineLimit = 1 << 16

    static func url() -> URL {
        AgentSocket.defaultURL().deletingLastPathComponent().appendingPathComponent("control.sock")
    }

    static func line<Value: Encodable>(_ value: Value) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { $0 + [0x0A] }
    }

    /// The process at the other end, as the kernel knows it.
    static func peer(_ descriptor: Int32) -> (pid: pid_t, uid: uid_t)? {
        UnixSocket.peer(descriptor)
    }

    /// True for the process whose window Omarchy's bar is.
    static func drawsTheBar(_ pid: pid_t) -> Bool {
        Hyprland.layers().contains { $0.namespace == "omarchy-bar" && $0.pid == pid }
    }
}

/// The acting program's end of the socket.
final class ControlServer: @unchecked Sendable {
    /// nil when done; otherwise what to tell the one who asked.
    typealias Handler = @Sendable (ControlCall) async -> String?

    private let url: URL
    private let handler: Handler
    private let isPanel: @Sendable (pid_t) -> Bool
    private let lock = NSLock()
    private var listener: Int32?
    private var watchers: Set<Int32> = []
    private var state = ControlState()
    /// News and answers come from different threads; a line stays whole.
    private let writing = NSLock()

    init(
        url: URL = ControlSocket.url(), isPanel: @escaping @Sendable (pid_t) -> Bool = ControlSocket.drawsTheBar,
        handler: @escaping Handler
    ) {
        self.url = url
        self.isPanel = isPanel
        self.handler = handler
    }

    func start() throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        guard let descriptor = UnixSocket.listen(path: url.path) else { throw SkyfallError("cannot open \(url.path)") }
        chmod(url.path, 0o600)
        lock.withLock { listener = descriptor }
        Thread.detachNewThread { [weak self] in
            while true {
                let peer = accept(descriptor, nil, nil)
                if peer < 0 {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    return
                }
                guard let self else {
                    close(peer)
                    return
                }
                Thread.detachNewThread { self.serve(peer) }
            }
        }
    }

    func stop() {
        lock.withLock {
            guard let descriptor = listener else { return }
            listener = nil
            unlink(url.path)
            shutdown(descriptor, Int32(SHUT_RDWR))
            close(descriptor)
        }
    }

    /// Tell everyone who watches, when it is news.
    func show(_ new: ControlState) {
        let (line, receivers) = lock.withLock { () -> (Data?, Set<Int32>) in
            guard new != state else { return (nil, []) }
            state = new
            return (ControlSocket.line(new), watchers)
        }
        guard let line else { return }
        for watcher in receivers where !write(watcher, line) {
            lock.withLock { _ = watchers.remove(watcher) }
        }
    }

    private struct Reply: Codable { var error: String? }

    private func serve(_ descriptor: Int32) {
        defer {
            lock.withLock { _ = watchers.remove(descriptor) }
            Capture.noteCard(open: false, from: descriptor)
            close(descriptor)
        }
        guard let peer = ControlSocket.peer(descriptor), peer.uid == getuid() else { return }
        var rest = Data()
        while let data = UnixSocket.readSome(descriptor) {
            rest += data
            while let end = rest.firstIndex(of: 0x0A) {
                let line = rest[..<end]
                rest = Data(rest[rest.index(after: end)...])
                guard take(line, from: peer.pid, on: descriptor) else { return }
            }
            guard rest.count < ControlSocket.lineLimit else { return }
        }
    }

    /// False when the connection makes no sense any more.
    private func take(_ line: Data, from pid: pid_t, on descriptor: Int32) -> Bool {
        guard let call = try? JSONDecoder().decode(ControlCall.self, from: line) else {
            return answer("That is nothing Skyfall understands.", on: descriptor)
        }
        if call.act == .watch {
            let now = lock.withLock { () -> ControlState in
                watchers.insert(descriptor)
                return state
            }
            return ControlSocket.line(now).map { write(descriptor, $0) } ?? false
        }
        if call.needsPanel, !isPanel(pid) {
            return answer("Only the panel in Omarchy's bar can do that.", on: descriptor)
        }
        if call.act == .card {
            Capture.noteCard(open: call.value == "open", from: descriptor)
            return true
        }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var problem: String?
        Task {
            problem = await handler(call)
            done.signal()
        }
        done.wait()
        return answer(problem, on: descriptor)
    }

    private func answer(_ problem: String?, on descriptor: Int32) -> Bool {
        ControlSocket.line(Reply(error: problem)).map { write(descriptor, $0) } ?? false
    }

    private func write(_ descriptor: Int32, _ line: Data) -> Bool {
        writing.withLock { UnixSocket.write(descriptor, line) }
    }
}
#endif
