#if os(Linux)
import Foundation

// ---------------------------------------------------------------------------
// LlamaModel: Skyfall's questions to a model, answered by llama.cpp
//
// The questions and their wording are those of FfiModel. Most have a fixed set
// of answers, so nothing is written: the model reads the question and what
// counts is how likely each answer would be as the next word. What stays the
// same between questions (the list of controls) is kept in a slot of its own.
// ---------------------------------------------------------------------------

public final class LlamaModel: Model {
    /// What each slot of the server keeps ready.
    private enum Slot: Int { case controls, shuffled, router, other }

    private let planner: LlamaServer
    private let pointer: LlamaServer?
    private let lock = NSRecursiveLock()
    private var loadMsValue = 0.0
    private var isLoaded = false
    private var calls = 0
    private var ready: [Slot: String] = [:]
    private var tokens: [String: Int] = [:]
    /// The list of controls the last decision was about.
    private var controls: String?
    private var routerText: (app: String?, summary: String) = (nil, "")
    private var usesLetters: Bool?

    public var name: String { "llama.cpp" }
    public var loadMs: Double { loadMsValue }
    public var recordedCallCount: Int { lock.withLock { calls } }
    public var needsSecondLook: Bool { true }
    public var pointsWell: Bool { (pointer ?? planner).option.pointing != .gemma }
    public func resetRecordedCallCount() { lock.withLock { calls = 0 } }

    public init(choice: ModelChoice, root: URL) throws {
        planner = try LlamaServer(
            option: choice.plannerOption(), root: root, slots: 4, idleSeconds: choice.idleSeconds ?? ModelChoice.usualIdleSeconds
        )
        pointer = try choice.pointerOption().map {
            try LlamaServer(option: $0, root: root, slots: 1, idleSeconds: choice.idleSeconds ?? ModelChoice.usualIdleSeconds)
        }
    }

    public func ensureReady() throws -> Double {
        lock.lock()
        defer { lock.unlock() }
        guard !isLoaded else { return loadMsValue }
        let started = DispatchTime.now()
        try planner.start()
        try pointer?.start()
        loadMsValue = Self.ms(since: started)
        isLoaded = true
        return loadMsValue
    }

    private static func ms(since started: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
    }

    // MARK: Turns

    /// The prompts are written with Gemma's marks. Another family gets its own.
    static func text(_ prompt: String, as format: TurnFormat) -> String {
        guard format != .gemma else { return prompt }
        var text = prompt
        // The router's question has no mark of its own before it; Gemma was
        // trained that way, others need one.
        text = text.replacingOccurrences(of: "<|turn>", with: "<|im_start|>")
            .replacingOccurrences(of: "<turn|>", with: "<|im_end|>")
            .replacingOccurrences(of: "<|im_start|>model\n", with: "<|im_start|>assistant\n")
        if format == .chatmlThinking, text.hasSuffix("<|im_start|>assistant\n") { text += "<think>\n\n</think>\n\n" }
        return text
    }

    private var format: TurnFormat { planner.option.turns }

    // MARK: Scoring

    /// The first token of `word` as an answer.
    private func token(_ word: String) throws -> (id: Int, isWhole: Bool) {
        if let known = tokens[word] { return (abs(known), known > 0) }
        let reply = try planner.post("/tokenize", .object([("content", .string(word)), ("add_special", .bool(false))]))
        guard let ids = reply.get("tokens")?.arrayValue?.compactMap({ $0.doubleValue.map(Int.init) }), let first = ids.first
        else { throw SkyfallError("llama-server cannot read \"\(word)\"") }
        tokens[word] = ids.count == 1 ? first : -first
        return (first, ids.count == 1)
    }

    /// Read `prefix` into its slot, so that a question after it is quick.
    private func keep(_ prefix: String, in slot: Slot) throws -> Double {
        guard ready[slot] != prefix else { return 0 }
        let started = DispatchTime.now()
        _ = try planner.post("/completion", .object([
            ("prompt", .string(Self.text(prefix, as: format))), ("n_predict", .int(0)), ("cache_prompt", .bool(true)),
            ("id_slot", .int(slot.rawValue)),
        ]))
        ready[slot] = prefix
        return Self.ms(since: started)
    }

    /// How likely each of `answers` is as the next word, as logarithms.
    private func scores(_ prompt: String, _ answers: [String], in slot: Slot) throws -> [Double] {
        let wanted = try answers.map { try token($0).id }
        let reply = try planner.post("/completion", .object([
            ("prompt", .string(Self.text(prompt, as: format))), ("n_predict", .int(1)), ("temperature", .int(0)),
            ("n_probs", .int(400)), ("cache_prompt", .bool(true)), ("id_slot", .int(slot.rawValue)),
        ]))
        let first = reply.get("completion_probabilities")?[0]
        let listed = first?.get("top_logprobs")?.arrayValue ?? []
        var found: [Int: Double] = [:]
        var least = 0.0
        for entry in listed {
            guard let id = entry.get("id")?.doubleValue, let value = entry.get("logprob")?.doubleValue else { continue }
            found[Int(id)] = value
            least = min(least, value)
        }
        guard !found.isEmpty else { throw SkyfallError("llama-server gave no probabilities") }
        // One that is not even among the first 400 is below them all.
        return wanted.map { found[$0] ?? least - 2 }
    }

    // MARK: Picking a control

    public func prepare(_ elements: [ModelElement]) throws -> Double {
        lock.lock()
        defer { lock.unlock() }
        _ = try ensureReady()
        let prefix = prefixText(preparedSelection(elements, task: "", shortlist: nil).lines)
        controls = prefix
        return try keep(prefix, in: .controls)
    }

    public func prepareShuffled(_ elements: [ModelElement]) throws -> Double {
        lock.lock()
        defer { lock.unlock() }
        _ = try ensureReady()
        return try keep(
            prefixText(preparedSelection(shuffledModelElements(elements), task: "", shortlist: nil).lines), in: .shuffled
        )
    }

    private func decide(
        _ elements: [ModelElement], task: String, shortlist: Int?, in slot: Slot
    ) throws -> (ModelDecision, prefix: String) {
        lock.lock()
        defer { lock.unlock() }
        _ = try ensureReady()
        calls += 1
        let prepared = preparedSelection(elements, task: task, shortlist: shortlist)
        let prefix = prefixText(prepared.lines)
        let started = DispatchTime.now()
        let scores = try scores(prefix + suffixText(task), prepared.candidates.map(\.id) + ["none"], in: slot)
        ready[slot] = prefix
        let (best, p) = softmaxBest(scores)
        let index = best + 1 == scores.count ? nil : prepared.indices[best]
        return (ModelDecision(index: index, p: p, decideMs: Self.ms(since: started)), prefix)
    }

    public func decide(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        let (decision, prefix) = try decide(elements, task: task, shortlist: shortlist, in: .controls)
        Trace.note(
            "pick for \(task): \(decision.index.map { "\(elements[$0].role) \(elements[$0].label)" } ?? "none") \(decision.p) of "
                + elements.map { "\($0.role.dropFirst(2)):\($0.label)" }.joined(separator: " | "))
        lock.withLock { controls = prefix }
        return decision
    }

    public func decideShortcuts(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        try decide(elements, task: task, shortlist: shortlist, in: .other).0
    }

    public func decideShuffled(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        let permutation = shufflePermutation(elements)
        var decision = try decide(permutation.map { elements[$0] }, task: task, shortlist: shortlist, in: .shuffled).0
        decision.index = decision.index.map { permutation[$0] }
        return decision
    }

    public func verify(label: String, role: String, task: String) throws -> VerifyResult {
        lock.lock()
        defer { lock.unlock() }
        _ = try ensureReady()
        guard let controls else { throw SkyfallError("nothing was decided yet") }
        calls += 1
        let started = DispatchTime.now()
        let scores = try scores(
            controls + verifySuffixText(task: task, label: label, role: role), ["yes", "no"], in: .controls
        )
        let (best, p) = softmaxBest(scores)
        let ms = Self.ms(since: started)
        Trace.note("is \(role) \(label) right for \(task): \(best == 0 ? "yes" : "no") \(p)")
        return VerifyResult(
            text: best == 0 ? "yes" : "no", pYes: best == 0 ? p : 1 - p, firstTokenMs: ms, totalMs: ms
        )
    }

    // MARK: Other questions with fixed answers

    /// The words themselves when each is one token, or letters that stand for them.
    private func routesUseLetters() throws -> Bool {
        if let usesLetters { return usesLetters }
        let words = routerTargets(useLetters: false)
        let split = try words.contains { try !token($0).isWhole }
        usesLetters = split
        return split
    }

    private func routerPrefix() throws -> String {
        let prefix = routerPrefixText(
            appName: routerText.app, summary: routerText.summary, useLetters: try routesUseLetters()
        )
        return format == .gemma ? prefix : prefix + "<|turn>user\n"
    }

    public func prepareRouter(appName: String?, summary: String) throws -> Double {
        lock.lock()
        defer { lock.unlock() }
        _ = try ensureReady()
        routerText = (appName, summary)
        return try keep(routerPrefix(), in: .router)
    }

    public func route(_ task: String) throws -> RouteDecision {
        lock.lock()
        defer { lock.unlock() }
        _ = try ensureReady()
        calls += 1
        let started = DispatchTime.now()
        let letters = try routesUseLetters()
        let targets = routerTargets(useLetters: letters)
        let prefix = try routerPrefix()
        let (best, p) = softmaxBest(try scores(prefix + suffixText(task), targets, in: .router))
        ready[.router] = prefix
        Trace.note("route for \(task): \(routeFromTarget(targets[best], useLetters: letters).map { "\($0)" } ?? "none") \(p)")
        return RouteDecision(
            route: routeFromTarget(targets[best], useLetters: letters), p: p, prefillMs: 0, routeMs: Self.ms(since: started)
        )
    }

    public func judge(instructions: String, question: String, answers: [String]) throws -> [Double] {
        lock.lock()
        defer { lock.unlock() }
        _ = try ensureReady()
        calls += 1
        ready[.other] = nil
        let scores = try scores(
            "<|turn>system\n\(instructions)<turn|>\n<|turn>user\n\(question)<turn|>\n<|turn>model\n", answers, in: .other
        )
        let peak = scores.max() ?? 0
        let weights = scores.map { exp($0 - peak) }
        let total = weights.reduce(0, +)
        return weights.map { $0 / total }
    }

    // MARK: Writing and looking

    private func converse(
        _ server: LlamaServer, text: String, image: URL? = nil, maxTokens: Int, slot: Slot? = nil, progress: ReplyProgress? = nil
    ) throws -> AnswerResult {
        lock.lock()
        defer { lock.unlock() }
        _ = try ensureReady()
        calls += 1
        var parts: [JSONValue] = []
        if let image {
            let data = try Data(contentsOf: image)
            let type = data.starts(with: [0x89, 0x50]) ? "png" : "jpeg"
            parts.append(.object([
                ("type", .string("image_url")),
                ("image_url", .object([("url", .string("data:image/\(type);base64,\(data.base64EncodedString())"))])),
            ]))
        }
        parts.append(.object([("type", .string("text")), ("text", .string(text))]))
        var request: [(String, JSONValue)] = [
            ("messages", .array([.object([("role", .string("user")), ("content", .array(parts))])])),
            ("max_tokens", .int(maxTokens)), ("temperature", .int(0)), ("cache_prompt", .bool(true)),
            ("stream", .bool(true)), ("chat_template_kwargs", .object([("enable_thinking", .bool(false))])),
        ]
        if let slot {
            request.append(("id_slot", .int(slot.rawValue)))
            ready[slot] = nil
        }
        let started = DispatchTime.now()
        var firstMs: Double?
        var buffer = StreamingTrimBuffer()
        _ = try server.post("/v1/chat/completions", .object(request)) { event in
            guard let piece = event.get("choices")?[0]?.get("delta")?.get("content")?.stringValue,
                let text = buffer.append(piece)
            else { return }
            if firstMs == nil { firstMs = Self.ms(since: started) }
            progress?(text)
        }
        return AnswerResult(text: buffer.text, firstTokenMs: firstMs ?? 0, totalMs: Self.ms(since: started))
    }

    public func generate(_ prompt: String, maxTokens: Int) throws -> String {
        try generate(prompt, maxTokens: maxTokens, progress: nil)
    }

    public func generate(_ prompt: String, maxTokens: Int, progress: ReplyProgress?) throws -> String {
        try converse(planner, text: prompt, maxTokens: maxTokens, slot: .other, progress: progress).text
    }

    public func answer(image: URL, question: String) throws -> AnswerResult {
        try answer(image: image, question: question, progress: nil)
    }

    public func answer(image: URL, question: String, progress: ReplyProgress?) throws -> AnswerResult {
        guard planner.option.eyes != nil else { throw SkyfallError("\(planner.option.name) cannot see") }
        return try converse(
            planner, text: question, image: image, maxTokens: Int(ANSWER_MAX_OUTPUT_TOKENS), slot: .other, progress: progress
        )
    }

    public func ground(image: URL, target: String) throws -> GroundPoint {
        let server = pointer ?? planner
        guard server.option.eyes != nil else { throw SkyfallError("\(server.option.name) cannot see") }
        let style = server.option.pointing
        let raw = try converse(
            server, text: style.question(target), image: image, maxTokens: 96, slot: pointer == nil ? .other : nil
        ).text
        Trace.note("where is \(target): \(raw)")
        guard let point = style.point(raw) else { throw SkyfallError("unparseable ground output: \(raw.prefix(200))") }
        return GroundPoint(y: point.y, x: point.x, raw: raw)
    }
}

extension PointingStyle {
    /// The wording each family was trained with, from its model card.
    func question(_ target: String) -> String {
        switch self {
        case .gemma:
            // Upstream's own model answers "Point to the …"; the published one
            // was taught to draw boxes, and answers that with prose.
            return """
                Find the UI element for "\(target)" in this screenshot. \
                Answer only with JSON: [{"box_2d": [ymin, xmin, ymax, xmax], "label": "..."}]
                """
        case .holo:
            return """
                Localize an element on the GUI image according to the provided target and output a click position.
                 * You must output a valid JSON following the format: {"type": "object", "properties": {"x": {"type": "integer", "minimum": 0, "maximum": 1000}, "y": {"type": "integer", "minimum": 0, "maximum": 1000}}, "required": ["x", "y"]}
                Your target is:
                \(target)
                """
        case .qwen:
            return """
                Locate the UI element described below in the screenshot. Coordinates run from 0 to 1000 in both directions.
                Reply only with JSON: {"coordinate": [x, y]}
                Element: \(target)
                """
        }
    }

    /// The point in an answer, y first, on the 0–1000 grid. A box counts as
    /// its middle.
    func point(_ raw: String) -> (y: Int64, x: Int64)? {
        if self == .holo {
            func value(_ key: String) -> Int64? {
                guard let mark = raw.range(of: "\"\(key)\"") else { return nil }
                let digits = raw[mark.upperBound...].drop { !$0.isNumber && $0 != "-" }.prefix { $0.isNumber }
                return Int64(digits)
            }
            if let x = value("x"), let y = value("y") { return onGrid(y: y, x: x) }
        }
        // The key of a box has a number of its own.
        let answer = raw.range(of: "\"box_2d\"").map { raw[$0.upperBound...] } ?? raw[...]
        guard let start = answer.firstIndex(where: \.isNumber) else { return nil }
        // From the first list of numbers: "[[812, 40]]", "(40, 812)", "40, 812".
        let numbers = answer[start...].prefix { $0.isNumber || " ,.".contains($0) }.split { $0 == "," || $0 == " " }
            .compactMap { Double($0).map { Int64($0) } }
        switch numbers.count {
        case 2, 3: return self == .gemma ? onGrid(y: numbers[0], x: numbers[1]) : onGrid(y: numbers[1], x: numbers[0])
        case 4...:
            let (a, b) = ((numbers[0] + numbers[2]) / 2, (numbers[1] + numbers[3]) / 2)
            return self == .gemma ? onGrid(y: a, x: b) : onGrid(y: b, x: a)
        default: return nil
        }
    }

    private func onGrid(y: Int64, x: Int64) -> (y: Int64, x: Int64)? {
        (0...1000).contains(x) && (0...1000).contains(y) ? (y, x) : nil
    }
}
#endif
