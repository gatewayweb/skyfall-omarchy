#if os(Linux)
import ArgumentParser
import Foundation
import LinuxDesktop
import SkyfallCore
import SkyfallSession

// ---------------------------------------------------------------------------
// skyfall models: which model answers, and fetching it
// ---------------------------------------------------------------------------

struct Models: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "models",
        abstract: "List, download, choose and remove the models",
        subcommands: [ModelsList.self, ModelsGet.self, ModelsUse.self, ModelsRemove.self],
        defaultSubcommand: ModelsList.self
    )
}

private func gigabytes(_ bytes: Int64) -> String { String(format: "%.1f GB", Double(bytes) / 1e9) }

private func padded(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}

struct ModelsList: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "Show the models and the chosen ones")

    @Flag(name: .long, help: "Print JSON.")
    var json = false

    func run() throws {
        let choice = try ModelChoice.current()
        let root = modelRoot()
        let options = ModelCatalog.all + (choice.own ?? [])
        if json {
            print(JSON.stringify(.array(options.map { option in
                .object([
                    ("id", .string(option.id)), ("name", .string(option.name)), ("note", .string(option.note)),
                    ("license", .string(option.license)), ("bytes", .number(Double(option.bytes))),
                    ("installed", .bool(option.isInstalled(in: root))), ("plans", .bool(option.canPlan)),
                    ("points", .bool(option.eyes != nil)),
                    ("planner", .bool(option.id == choice.planner)),
                    ("pointer", .bool(option.id == (choice.pointer ?? choice.planner))),
                ])
            })))
            return
        }
        for option in options {
            let uses = [option.id == choice.planner ? "plans" : nil,
                        option.id == (choice.pointer ?? choice.planner) ? "points" : nil].compactMap { $0 }
            let state = !uses.isEmpty ? "* " + uses.joined(separator: " and ")
                : option.isInstalled(in: root) ? "  downloaded" : ""
            print(padded(option.id, 18) + padded(gigabytes(option.bytes), 9) + padded(state, 21) + option.note
                + (option.canPlan ? "" : " (cannot plan)"))
            if !uses.isEmpty, !option.isInstalled(in: root) {
                print("                  not downloaded: skyfall models get \(option.id)")
            }
        }
    }
}

struct ModelsGet: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "get", abstract: "Download a model and check it")

    @Argument(help: "The model's id, from `skyfall models`.")
    var id: String

    func run() throws {
        let option = try ModelChoice.current().option(id)
        let root = modelRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for file in option.files { try Self.fetch(file, to: root) }
        print("\(option.name) is ready.")
    }

    /// The file appears under its name only once its contents are right.
    static func fetch(_ file: ModelFile, to root: URL) throws {
        let place = root.appendingPathComponent(file.name)
        func size(_ url: URL) -> Int64? {
            (try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path))?[.size] as? Int64
        }
        if size(place) == file.bytes { return }
        guard file.url.hasPrefix("https://"), !file.name.contains("/") else {
            throw SkyfallError("\(file.name) has no safe address")
        }
        let part = root.appendingPathComponent(file.name + ".part")
        print("Downloading \(file.name) (\(gigabytes(file.bytes)))")
        guard let curl = HostCommand.process([
            "curl", "--fail", "--location", "--proto-redir", "=https", "--continue-at", "-", "--retry", "3", "--progress-bar",
            "--output", part.path, file.url,
        ]) else { throw SkyfallError("curl is not installed") }
        if size(part) != file.bytes {
            curl.standardError = FileHandle.standardError
            try curl.run()
            curl.waitUntilExit()
            guard curl.terminationStatus == 0 else {
                throw SkyfallError("the download stopped; run the same command to go on with it")
            }
        }
        let sum = HostCommand.run(["sha256sum", "--", part.path], timeoutMs: 600_000)?.prefix(64)
        guard sum.map(String.init) == file.sha256 else {
            try? FileManager.default.removeItem(at: part)
            throw SkyfallError("\(file.name) is not the file it should be, so it was deleted")
        }
        _ = try? FileManager.default.removeItem(at: place)
        try FileManager.default.moveItem(at: part, to: place)
    }
}

struct ModelsUse: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "use", abstract: "Choose the model that plans, and one that points if it is another"
    )

    @Argument(help: "The model that plans.")
    var planner: String

    @Option(name: .long, help: "A model only for finding things on the screen.")
    var pointer: String?

    @Option(name: .long, help: "Give the memory back after this many seconds without a request; 0 keeps it.")
    var idle: Int?

    func run() throws {
        var choice = try ModelChoice.current()
        choice.planner = planner
        choice.pointer = pointer == planner ? nil : pointer
        if let idle { choice.idleSeconds = max(0, idle) }
        let used = [try choice.plannerOption(), try choice.pointerOption()].compactMap { $0 }
        try choice.save()
        for option in used where !option.isInstalled(in: modelRoot()) {
            print("\(option.name) is not downloaded yet: skyfall models get \(option.id)")
        }
        if choice.pointer == nil, used[0].eyes == nil {
            print("\(used[0].name) cannot see; choose one that points with --pointer")
        }
        if DeskLine.isRunning {
            try DeskLine.send("quit")
            print("Skyfall uses it from the next request on.")
        }
    }
}

struct ModelsRemove: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "remove", abstract: "Delete a downloaded model")

    @Argument(help: "The model's id, from `skyfall models`.")
    var id: String

    func run() throws {
        let choice = try ModelChoice.current()
        let option = try choice.option(id)
        guard ![choice.planner, choice.pointer].contains(option.id) else {
            throw SkyfallError("\(option.name) is in use; choose another one first: skyfall models use")
        }
        let root = modelRoot()
        var freed: Int64 = 0
        for file in option.files where !file.name.contains("/") {
            for place in [root.appendingPathComponent(file.name), root.appendingPathComponent(file.name + ".part")]
            where (try? FileManager.default.removeItem(at: place)) != nil { freed = option.bytes }
        }
        print(freed > 0 ? "\(option.name) is deleted (\(gigabytes(freed)))." : "\(option.name) was not downloaded.")
    }
}
#endif
