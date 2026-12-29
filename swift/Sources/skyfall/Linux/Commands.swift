#if os(Linux)
import ArgumentParser
import Foundation
import LinuxDesktop
import SkyfallCore
import SkyfallSession

/// The commands of the Mac, and those that stand for its application here.
let linuxConfiguration = CommandConfiguration(
    commandName: "skyfall",
    abstract: "Works your desktop when you ask, with a model that runs on this computer",
    subcommands: [
        Ask.self, Stop.self, Models.self, Serve.self, Quit.self, Mcp.self, AxDump.self, Act.self, Bench.self,
    ],
    defaultSubcommand: nil
)

struct Serve: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "serve", abstract: "Run in the background and wait for requests (the panel starts this itself)"
    )

    func run() async throws {
        guard Hyprland.isRunning else { throw SkyfallError("Skyfall needs a running Hyprland session") }
        // Not an error: the service would try again for ever.
        if DeskLine.isRunning { return print("Skyfall is already running.") }
        let (ends, end) = AsyncStream<Void>.makeStream()
        let desk = try Desk(quit: { end.yield() })
        try await desk.start()
        // Before the first request: a browser asks for this when it starts,
        // and never again.
        Thread.detachNewThread { A11y.hold() }
        // Ending with the session must not look like a crash.
        Thread.detachNewThread {
            HostCommand.waitForEnd()
            end.yield()
        }
        for await _ in ends { break }
        desk.stop()
        // The last answer is still on its way.
        try? await Task.sleep(for: .milliseconds(50))
        Foundation.exit(0)
    }
}

struct Ask: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ask", abstract: "Have something done: skyfall ask \"open the downloads folder\""
    )

    @Argument(help: "What to do.")
    var request: [String]

    @Flag(name: .long, help: "Only show where it is; press nothing.")
    var show = false

    func run() throws {
        try Service.start()
        if let problem = try DeskLine.send("ask", text: request.joined(separator: " "), show: show) {
            throw SkyfallError(problem)
        }
        // A step is news when it happens, also for a script that reads them;
        // print() would hold them back until the end.
        func say(_ line: String) { FileHandle.standardOutput.write(Data((line + "\n").utf8)) }
        var said = ""
        var failed = false
        try DeskLine.watch { news in
            // The panel is where a yes is given: see ControlLink.
            let line: String? = switch news.phase {
            case "permission", "confirm": "Waiting for you in the panel: \(news.text ?? news.action ?? "may Skyfall go on?")"
            case "paused": "Paused: \(news.text ?? "you took over")"
            case "working": news.step
            default: news.text
            }
            if let line, line != said {
                say(line)
                said = line
            }
            failed = ["failed", "stopped", "declined"].contains(news.phase)
            if news.isOver, news.text == nil { say(news.phase == "done" ? "Done." : news.phase.capitalized + ".") }
            return !news.isOver
        }
        if failed { throw ExitCode.failure }
    }
}

struct Stop: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "stop", abstract: "Stop what Skyfall is doing, at once")
    func run() throws {
        guard DeskLine.isRunning else { return }
        try DeskLine.send("stop")
    }
}

struct Quit: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "quit", abstract: "End the background program and free the model's memory"
    )
    func run() throws {
        guard DeskLine.isRunning else { return }
        try DeskLine.send("quit")
    }
}

struct Mcp: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp", abstract: "Let a coding agent use Skyfall: claude mcp add skyfall -- skyfall mcp"
    )
    func run() { AgentRelay.run() }
}

/// The background program, as a user service when there is one.
enum Service {
    static let unit = "skyfall.service"

    static func start() throws {
        guard !DeskLine.isRunning else { return }
        if HostCommand.run(["systemctl", "--user", "cat", unit]) != nil {
            _ = HostCommand.run(["systemctl", "--user", "start", unit])
        } else {
            let own = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")) ?? "skyfall"
            // A session of its own: closing the terminal does not end it.
            guard HostCommand.start(["setsid", "--fork", own, "serve"]) else { throw SkyfallError("could not start Skyfall") }
        }
        for _ in 0..<100 where !DeskLine.isRunning { Thread.sleep(forTimeInterval: 0.05) }
        guard DeskLine.isRunning else {
            throw SkyfallError("Skyfall did not start; run `skyfall serve` to see why")
        }
    }
}
#endif
