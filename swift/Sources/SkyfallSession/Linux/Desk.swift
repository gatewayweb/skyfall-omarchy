#if os(Linux)
import Foundation
import LinuxDesktop
import SkyfallCore

// ---------------------------------------------------------------------------
// Desk: Skyfall without a window of its own
//
// Does what the Mac's application does around a session: it takes requests
// from the panel and the command line, keeps what there is to show, and
// answers coding agents. Everything is drawn by the panel.
// ---------------------------------------------------------------------------

public final class Desk: @unchecked Sendable {
    private let driver: RealSession
    private let session: SkyfallSession
    private let lock = NSLock()
    private var snapshot = SessionSnapshot()
    private var agents = AgentSettings.load()
    private var agentServer: AgentServer?
    private var control: ControlServer?
    private let modelName: String
    /// The request whose place on the screen the pointer was already sent to.
    private var pointedFor: String?
    private let quit: @Sendable () -> Void

    /// Longer than anything said in one go; a pasted page is a mistake.
    private static let longestRequest = 4000

    public init(quit: @escaping @Sendable () -> Void) throws {
        let choice = try ModelChoice.current()
        modelName = try choice.plannerOption().name
        driver = RealSession(micEnabled: false)
        session = SkyfallSession(driver: driver)
        self.quit = quit
        snapshot.policy = driver.actingPolicy
    }

    /// Throws when another one runs already.
    public func start() async throws {
        let control = ControlServer { [weak self] call in
            guard let self else { return "Skyfall is ending." }
            return await self.handle(call)
        }
        try control.start()
        self.control = control
        let events = session.events
        Task { [weak self] in
            for await event in events { self?.apply(event) }
        }
        await session.start()
        listenForAgents()
        show()
    }

    public func stop() {
        driver.globalStop()
        agentServer?.stop()
        control?.stop()
    }

    // MARK: What there is to show

    private func apply(_ event: SessionEvent) {
        let place = lock.withLock { () -> CGPoint? in
            snapshot.apply(event)
            // The Mac draws a pointer of its own at a place it only shows.
            // Here the person's own goes there; nothing is pressed.
            // It goes there, too, before a yes to a place found by eye.
            guard let action = snapshot.proposedAction, let point = action.point, let id = snapshot.request?.id
            else { return nil }
            var isOver = false
            if case .responseDone(.completed) = event { isOver = true }
            let shows = isOver && (snapshot.shownOnly || action.kind == .point || action.kind == .highlight)
            let asks = snapshot.confirming && action.stage == .vision
            guard shows || asks, pointedFor != "\(id) \(shows)" else { return nil }
            pointedFor = "\(id) \(shows)"
            return point
        }
        if let place {
            InputWatch.shared.posting {
                Hyprland.moveCursor(to: place)
                VirtualPointer.nudge()
            }
        }
        show()
    }

    private var shown: ControlState?

    private func show() {
        let yesNo = driver.awaitsYesOrNo
        let state = lock.withLock {
            var state = ControlState(snapshot, agents: agents, model: modelName)
            state.yesNo = state.phase == .question && yesNo
            // The session clears its status line once a request has ended. Why
            // it ended stays with it until there is another one.
            if state.text == nil, let shown, shown.id == state.id, shown.phase == state.phase { state.text = shown.text }
            shown = state
            return state
        }
        control?.show(state)
    }

    // MARK: What was asked

    private func handle(_ call: ControlCall) async -> String? {
        // Foundation writes settings to the disk only when it is told to here.
        defer { UserDefaults.standard.synchronize() }
        switch call.act {
        case .ask:
            let text = (call.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return "There was nothing to do." }
            guard text.count <= Self.longestRequest else { return "That is too long for one request." }
            guard !isBusy else { return "Skyfall is still at work. Stop it first." }
            driver.submitRequest(text, previewOnly: call.show ?? false)
        case .stop:
            driver.globalStop()
            Keyboard.stopTyping()
        case .resume: driver.resumeLiveRequest()
        case .undo: return driver.undoLastAction() ? nil : "There is nothing to undo."
        case .warm: driver.warmModel()
        case .confirm:
            guard isAbout(call.request) else { return "That was about another request." }
            proveClick()
            return driver.confirmPendingRequest() ? nil : "There is nothing to confirm."
        case .allow:
            guard isAbout(call.request) else { return "That was about another request." }
            let answers: [String: PermissionAnswer] = ["once": .once, "always": .always, "show": .showOnly]
            guard let answer = answers[call.value ?? ""] else { return "Allow it once, always, or only show?" }
            if call.value != "show" { proveClick() }
            return driver.answerPermission(answer) ? nil : "There is nothing to allow."
        case .answer:
            return driver.answerQuestion(yes: call.value == "yes") ? nil : "There is no question."
        case .policy:
            guard let policy = ActingPolicy(rawValue: call.value ?? "") else { return "There is no such setting." }
            session.setActingPolicy(policy)
        case .agents: return setAgents(call.value ?? "")
        case .reload: await driver.reloadModel().value
        case .quit: quit()
        case .watch, .card: break
        }
        return nil
    }

    private var isBusy: Bool { lock.withLock { snapshot.request != nil && snapshot.response == nil } }

    private func isAbout(_ request: String?) -> Bool { lock.withLock { request != nil && request == snapshot.request?.id } }

    /// The socket has checked that this yes comes from the panel, which only
    /// says it for a click or a key. The Mac sees the click itself.
    private func proveClick() {
        InputWatch.shared.ignoreForAMoment()
        driver.reportConfirmingClick(TapEvent(type: .leftMouseDown, location: Hyprland.cursor() ?? .zero))
    }

    // MARK: Coding agents

    private func setAgents(_ value: String) -> String? {
        let settings = lock.withLock { () -> AgentSettings? in
            switch value {
            case "off": agents.isOn = false
            case "look", "act":
                agents.isOn = true
                agents.access = value == "act" ? .act : .look
            default: return nil
            }
            return agents
        }
        guard let settings else { return "Agents can be off, look or act." }
        settings.save()
        driver.stopAgentTask(unlessAllowedBy: settings)
        listenForAgents()
        show()
        return nil
    }

    private func listenForAgents() {
        lock.withLock {
            guard agents.isOn else {
                agentServer?.stop()
                agentServer = nil
                return
            }
            guard agentServer == nil else { return }
            let server = AgentServer { [weak self] call in
                guard let self else { return AgentReply("Skyfall is ending.", isError: true) }
                let settings = self.lock.withLock { self.agents }
                return await self.driver.answer(call, settings: settings)
            }
            if server.start() { agentServer = server }
        }
    }
}

/// The other end, for the command line.
public enum DeskLine {
    public struct News: Sendable {
        public var phase: String
        public var text: String?
        public var step: String?
        public var action: String?
        public var id: String?
        public var isOver: Bool
        public var waits: Bool
    }

    /// What went wrong, or nil. Throws when Skyfall does not run.
    @discardableResult
    public static func send(_ act: String, text: String? = nil, show: Bool? = nil, value: String? = nil) throws -> String? {
        guard let deed = ControlCall.Deed(rawValue: act) else { throw SkyfallError("no such call: \(act)") }
        let descriptor = try connect()
        defer { close(descriptor) }
        guard let line = ControlSocket.line(ControlCall(act: deed, text: text, show: show, value: value)),
            UnixSocket.write(descriptor, line), let reply = nextLine(descriptor, rest: &emptyRest)
        else { return act == "quit" ? nil : "Skyfall hung up." }
        return (try? JSONDecoder().decode([String: String].self, from: reply))?["error"]
    }

    /// Calls `onNews` with every change until it answers false.
    public static func watch(_ onNews: (News) -> Bool) throws {
        let descriptor = try connect()
        defer { close(descriptor) }
        guard let line = ControlSocket.line(ControlCall(act: .watch)), UnixSocket.write(descriptor, line) else { return }
        var rest = Data()
        while let line = nextLine(descriptor, rest: &rest) {
            guard let state = try? JSONDecoder().decode(ControlState.self, from: line) else { continue }
            let phases: Set<ControlState.Phase> = [.answer, .declined, .shown, .done, .stopped, .failed, .question]
            let news = News(
                phase: state.phase.rawValue, text: state.text,
                step: state.steps.last { $0.state == "now" }?.title, action: state.action, id: state.id,
                isOver: phases.contains(state.phase), waits: [.permission, .confirm, .paused].contains(state.phase)
            )
            guard onNews(news) else { return }
        }
    }

    public static var isRunning: Bool {
        guard let descriptor = UnixSocket.connect(path: ControlSocket.url().path, timeoutMs: 300) else { return false }
        close(descriptor)
        return true
    }

    nonisolated(unsafe) private static var emptyRest = Data()

    private static func connect() throws -> Int32 {
        guard let descriptor = UnixSocket.connect(path: ControlSocket.url().path, timeoutMs: 0) else {
            throw SkyfallError("Skyfall is not running: skyfall serve")
        }
        return descriptor
    }

    private static func nextLine(_ descriptor: Int32, rest: inout Data) -> Data? {
        while true {
            if let end = rest.firstIndex(of: 0x0A) {
                let line = Data(rest[..<end])
                rest = Data(rest[rest.index(after: end)...])
                return line
            }
            guard let more = UnixSocket.readSome(descriptor) else { return nil }
            rest += more
        }
    }
}
#endif
