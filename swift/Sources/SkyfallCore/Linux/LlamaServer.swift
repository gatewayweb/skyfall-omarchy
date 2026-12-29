#if os(Linux)
import Foundation
import Glibc
import LinuxDesktop

// ---------------------------------------------------------------------------
// LlamaServer: llama.cpp's server as a child process
//
// It listens on a socket file in a folder only this person can open. There is
// no network port: no other machine, no other person and no web page can reach
// it, and Skyfall has no way to send a prompt anywhere else.
// ---------------------------------------------------------------------------

final class LlamaServer: @unchecked Sendable {
    let option: ModelOption
    private let root: URL
    private let idleSeconds: Int?
    private let slots: Int
    private let socket: String
    private let log: URL
    private var process: Process?

    static let program = "llama-server"

    init(option: ModelOption, root: URL, slots: Int, idleSeconds: Int?) throws {
        guard HostCommand.isInstalled(Self.program) else {
            throw SkyfallError("llama-server is not installed: omarchy pkg add llama-cpp ggml-vulkan")
        }
        guard option.isInstalled(in: root) else {
            throw SkyfallError("\(option.name) is not downloaded: skyfall models get \(option.id)")
        }
        self.option = option
        self.root = root
        self.slots = slots
        self.idleSeconds = idleSeconds
        let environment = ProcessInfo.processInfo.environment
        let runtime = URL(fileURLWithPath: environment["XDG_RUNTIME_DIR"] ?? "/run/user/\(getuid())")
            .appendingPathComponent("skyfall")
        try FileManager.default.createDirectory(
            at: runtime, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        guard chmod(runtime.path, 0o700) == 0 else { throw SkyfallError("\(runtime.path) belongs to someone else") }
        let name = "llama-\(getpid())-\(option.id)"
        // A socket's path has at most 107 bytes.
        socket = runtime.appendingPathComponent(name.prefix(50) + ".sock").path
        log = runtime.appendingPathComponent(name.prefix(50) + ".log")
    }

    private func arguments() -> [String] {
        func path(_ file: ModelFile) -> String { root.appendingPathComponent(file.name).path }
        var arguments = [
            Self.program, "--host", socket, "--model", path(option.weights), "--no-ui", "--offline",
            "--parallel", String(slots), "--kv-unified", "--ctx-size", "16384", "--gpu-layers", "999",
            // Prefixes are kept in their slots; copies in memory would only take room.
            "--cache-ram", "0", "--swa-full", "--checkpoint-min-step", "0",
            // Fits a prompt with a picture into one step.
            "--batch-size", "2048", "--ubatch-size", "1024",
        ]
        if let eyes = option.eyes { arguments += ["--mmproj", path(eyes)] }
        if let tokens = option.imageTokens {
            arguments += ["--image-min-tokens", String(tokens), "--image-max-tokens", String(tokens)]
        }
        if let adapter = option.adapter, FileManager.default.fileExists(atPath: path(adapter)) {
            arguments += ["--lora", path(adapter)]
        }
        if let idleSeconds, idleSeconds > 0 { arguments += ["--sleep-idle-seconds", String(idleSeconds)] }
        // For trying things out, as in "--threads 4".
        arguments += (ProcessInfo.processInfo.environment["SKYFALL_LLAMA_ARGS"] ?? "").split(separator: " ").map(String.init)
        // Ends with Skyfall, however that ends. TERM would let it first finish
        // what it computes, for nobody, with all of the processor.
        return HostCommand.isInstalled("setpriv") ? ["setpriv", "--pdeathsig", "KILL"] + arguments : arguments
    }

    var isRunning: Bool { process?.isRunning ?? false }

    /// The files of servers whose Skyfall was killed: "llama-<pid>-<model>".
    private func removeLeftovers() {
        let folder = log.deletingLastPathComponent()
        for file in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let parts = file.split(separator: "-")
            guard parts.count > 2, parts[0] == "llama", let pid = Int32(parts[1]), kill(pid, 0) != 0, errno == ESRCH
            else { continue }
            let path = folder.appendingPathComponent(file).path
            // Killed in the moment between starting it and tying it to itself.
            if file.hasSuffix(".sock") { _ = HostCommand.run(["pkill", "-KILL", "-u", String(getuid()), "-f", "--host \(path)"]) }
            unlink(path)
        }
    }

    /// Start it and wait until the model is loaded.
    func start() throws {
        guard !isRunning else { return }
        removeLeftovers()
        unlink(socket)
        _ = FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let output = try FileHandle(forWritingTo: log)
        guard let process = HostCommand.process(arguments()) else { throw SkyfallError("could not start llama-server") }
        process.standardOutput = output
        process.standardError = output
        // The kernel ties the child to the thread that started it, so that
        // thread stays for as long as the child does.
        let started = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var failure: Error?
        let owner = Thread {
            do {
                try process.run()
                started.signal()
                process.waitUntilExit()
            } catch {
                failure = error
                started.signal()
            }
        }
        owner.name = "skyfall-llama"
        owner.start()
        started.wait()
        if let failure { throw SkyfallError("could not start llama-server: \(failure)") }
        self.process = process
        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline {
            guard process.isRunning else { throw SkyfallError("llama-server stopped: \(lastWords())") }
            if let response = try? LocalHTTP.request(socket: socket, method: "GET", path: "/health", timeoutMs: 2000),
                response.status == 200 { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        stop()
        throw SkyfallError("llama-server did not load \(option.name) in time: \(lastWords())")
    }

    func stop() {
        if let process, process.isRunning {
            process.terminate()
            for _ in 0..<40 where process.isRunning { Thread.sleep(forTimeInterval: 0.05) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        process = nil
        unlink(socket)
        unlink(log.path)
    }

    /// The last lines that say what went wrong.
    private func lastWords() -> String {
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        let lines = text.split(separator: "\n").filter { $0.contains("error") || $0.contains("failed") }
        return lines.suffix(3).joined(separator: " / ")
    }

    /// One request, started again once when the server is gone.
    func post(_ path: String, _ body: JSONValue, onEvent: ((JSONValue) -> Void)? = nil) throws -> JSONValue {
        try start()
        let data = Data(JSON.stringify(body).utf8)
        var pending = Data()
        let response = try LocalHTTP.request(
            socket: socket, method: "POST", path: path, body: data, timeoutMs: 120_000,
            onChunk: onEvent.map { onEvent in
                { chunk in
                    // Server-sent events: one JSON object after each "data: ".
                    pending.append(chunk)
                    while let end = pending.firstIndex(of: 0x0a) {
                        let line = String(decoding: pending[pending.startIndex..<end], as: UTF8.self)
                        pending = Data(pending[pending.index(after: end)...])
                        if line.hasPrefix("data: "), let value = serverJSON(String(line.dropFirst(6))) { onEvent(value) }
                    }
                }
            }
        )
        guard response.status == 200 else {
            let message = serverJSON(String(decoding: response.body, as: UTF8.self))?
                .get("error")?.get("message")?.stringValue
            throw SkyfallError("llama-server: \(message ?? "status \(response.status)")")
        }
        if onEvent != nil { return .null }
        guard let reply = serverJSON(String(decoding: response.body, as: UTF8.self)) else {
            throw SkyfallError("llama-server gave an answer that is no JSON")
        }
        return reply
    }

    deinit { stop() }
}

/// Just enough HTTP for one server on a socket file.
enum LocalHTTP {
    struct Response { var status: Int; var body: Data }

    /// With `onChunk` the body is handed over as it arrives instead.
    static func request(
        socket: String, method: String, path: String, body: Data = Data(), timeoutMs: Int,
        onChunk: ((Data) -> Void)? = nil
    ) throws -> Response {
        guard let descriptor = UnixSocket.connect(path: socket, timeoutMs: Int32(timeoutMs)) else {
            throw SkyfallError("llama-server does not answer")
        }
        defer { close(descriptor) }
        let head = "\(method) \(path) HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        guard UnixSocket.write(descriptor, Data(head.utf8) + body) else { throw SkyfallError("llama-server hung up") }

        var buffer = Data()
        var parsed: (status: Int, chunked: Bool, length: Int?)?
        while parsed == nil {
            guard let more = UnixSocket.readSome(descriptor) else { throw SkyfallError("llama-server gave no answer") }
            buffer.append(more)
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { continue }
            parsed = header(String(decoding: buffer[..<end.lowerBound], as: UTF8.self))
            buffer = Data(buffer[end.upperBound...])
        }
        let (status, chunked, length) = parsed!
        var whole = Data()
        let passOn = status == 200 ? onChunk : nil
        func take(_ data: Data) { if let passOn { passOn(data) } else { whole.append(data) } }

        if !chunked {
            take(buffer)
            var received = buffer.count
            while length.map({ received < $0 }) ?? true, let more = UnixSocket.readSome(descriptor) {
                take(more)
                received += more.count
            }
            if let length, received < length { throw SkyfallError("llama-server stopped in the middle of an answer") }
            return Response(status: status, body: whole)
        }
        while true {
            // "<length in hex>\r\n<bytes>\r\n", and a length of 0 at the end.
            while let line = buffer.range(of: Data("\r\n".utf8)) {
                let size = String(decoding: buffer[..<line.lowerBound], as: UTF8.self).split(separator: ";").first
                guard let size, let count = Int(size.trimmingCharacters(in: .whitespaces), radix: 16) else {
                    throw SkyfallError("llama-server's answer cannot be read")
                }
                if count == 0 { return Response(status: status, body: whole) }
                guard buffer.endIndex - line.upperBound >= count + 2 else { break }
                take(Data(buffer[line.upperBound..<line.upperBound + count]))
                buffer = Data(buffer[(line.upperBound + count + 2)...])
            }
            guard let more = UnixSocket.readSome(descriptor) else {
                throw SkyfallError("llama-server stopped in the middle of an answer")
            }
            buffer.append(more)
        }
    }

    static func header(_ text: String) -> (status: Int, chunked: Bool, length: Int?) {
        let lines = text.components(separatedBy: "\r\n")
        let status = lines[0].split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
        var chunked = false
        var length: Int?
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard parts.count == 2 else { continue }
            if parts[0] == "transfer-encoding" { chunked = parts[1].contains("chunked") }
            if parts[0] == "content-length" { length = Int(parts[1]) }
        }
        return (status, chunked, length)
    }
}

/// A reply of the server. Tokens can begin with an accent that belongs to the
/// letter before it, and `JSON` reads letters, not bytes: it would take the
/// quotation mark and the accent for one of its own.
func serverJSON(_ text: String) -> JSONValue? {
    func value(_ any: Any) -> JSONValue {
        if type(of: any) == Bool.self, let flag = any as? Bool { return .bool(flag) }
        switch any {
        case let text as String: return .string(text)
        case let number as NSNumber: return .number(number.doubleValue)
        case let list as [Any]: return .array(list.map(value))
        case let object as [String: Any]: return .object(object.map { ($0.key, value($0.value)) })
        default: return .null
        }
    }
    return (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)).map(value)
}
#endif
