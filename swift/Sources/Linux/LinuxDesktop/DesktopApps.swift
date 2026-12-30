import CLinuxDesktop
import Foundation

#if canImport(Glibc)
import Glibc
#endif

// ---------------------------------------------------------------------------
// Desktop entries: the applications of this machine, as the launcher has them
// ---------------------------------------------------------------------------

public struct DesktopApp: Sendable, Equatable {
    /// The name of the .desktop file without its ending: what an application
    /// is called by everything that must not mix two up.
    public var id: String
    public var name: String
    /// The name in other languages: "da" to "Regnemaskine".
    public var localNames: [String: String]
    public var windowClass: String?
    public var path: String
    public var exec: String
    public var isTerminal: Bool
}

public enum DesktopApps {
    /// Where desktop entries are, the person's own first: they replace the
    /// system's of the same name.
    public static var directories: [URL] {
        let environment = ProcessInfo.processInfo.environment
        let home = environment["XDG_DATA_HOME"] ?? NSHomeDirectory() + "/.local/share"
        let system = environment["XDG_DATA_DIRS"] ?? "/usr/local/share:/usr/share"
        var seen = Set<String>()
        return ([home] + system.split(separator: ":").map(String.init))
            .map { ($0 as NSString).appendingPathComponent("applications") }
            .filter { seen.insert($0).inserted }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// The keys of `[Desktop Entry]`; actions and other groups are left out.
    static func entry(_ text: String) -> [String: String] {
        var values: [String: String] = [:]
        var inEntry = false
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inEntry = line == "[Desktop Entry]"
                continue
            }
            guard inEntry, !line.hasPrefix("#"), let mark = line.firstIndex(of: "=") else { continue }
            let key = line[..<mark].trimmingCharacters(in: .whitespaces)
            values[key] = line[line.index(after: mark)...].trimmingCharacters(in: .whitespaces)
        }
        return values
    }

    /// nil for an entry no launcher shows.
    public static func read(_ url: URL) -> DesktopApp? {
        guard let data = try? Data(contentsOf: url), data.count < 1_000_000 else { return nil }
        let values = entry(String(decoding: data, as: UTF8.self))
        guard values["Type"] ?? "Application" == "Application", let name = values["Name"], !name.isEmpty,
            values["NoDisplay"]?.lowercased() != "true", values["Hidden"]?.lowercased() != "true",
            let exec = values["Exec"], !exec.isEmpty
        else { return nil }
        var localNames: [String: String] = [:]
        for (key, value) in values where key.hasPrefix("Name[") && key.hasSuffix("]") {
            localNames[String(key.dropFirst(5).dropLast())] = value
        }
        return DesktopApp(
            id: url.deletingPathExtension().lastPathComponent, name: name, localNames: localNames,
            windowClass: values["StartupWMClass"], path: url.path, exec: exec,
            isTerminal: values["Terminal"]?.lowercased() == "true"
        )
    }

    public static func scan(_ directories: [URL] = directories) -> [DesktopApp] {
        var found: [String: DesktopApp] = [:]
        // An entry the person hides also hides the system's.
        var taken = Set<String>()
        for directory in directories {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "desktop" {
                let id = file.deletingPathExtension().lastPathComponent
                guard taken.insert(id).inserted, let app = read(file) else { continue }
                found[id] = app
            }
        }
        return found.values.sorted { $0.id < $1.id }
    }

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var apps: [DesktopApp]?
        var readAt = Date.distantPast
    }

    private static let cache = Cache()

    /// The installed applications, read again when that is a minute ago.
    public static func installed() -> [DesktopApp] {
        cache.lock.lock()
        defer { cache.lock.unlock() }
        if let apps = cache.apps, Date().timeIntervalSince(cache.readAt) < 60 { return apps }
        let apps = scan()
        cache.apps = apps
        cache.readAt = Date()
        return apps
    }

    /// The application a window belongs to, by its class. Chromium's web apps
    /// have classes such as "chrome-mail.google.com__-Default".
    public static func app(windowClass: String, in apps: [DesktopApp] = installed()) -> DesktopApp? {
        guard !windowClass.isEmpty else { return nil }
        let wanted = windowClass.lowercased()
        return apps.first { $0.windowClass?.lowercased() == wanted }
            ?? apps.first { $0.id.lowercased() == wanted }
            ?? apps.first { $0.id.lowercased().split(separator: ".").last.map(String.init) == wanted }
            ?? webApp(wanted, in: apps)
    }

    private static func webApp(_ windowClass: String, in apps: [DesktopApp]) -> DesktopApp? {
        guard windowClass.hasPrefix("chrome-"), let end = windowClass.range(of: "__") else { return nil }
        let host = windowClass[windowClass.index(windowClass.startIndex, offsetBy: 7)..<end.lowerBound]
        return apps.first { $0.exec.lowercased().contains("//\(host)") }
    }

    /// The application that opens web links. Omarchy sets an entry of its own
    /// for them, which starts the browser the person chose.
    public static func defaultBrowser() -> String? {
        if let output = HostCommand.run(["omarchy-cmd-default-browser"], timeoutMs: 1500), let id = id(in: output) { return id }
        let output = HostCommand.run(["xdg-settings", "get", "default-web-browser"], timeoutMs: 1500)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return output.hasSuffix(".desktop") ? String(output.dropLast(8)) : nil
    }

    /// The id in an answer such as "folio.desktop" or "foot.desktop:new-window".
    public static func id(in answer: String) -> String? {
        guard let end = answer.range(of: ".desktop") else { return nil }
        let id = answer[..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }

    /// The id of the application that `command` starts: "nvim", "zeditor".
    public static func id(command: String) -> String? {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return nil }
        let apps = installed()
        return (apps.first { $0.id == command } ?? apps.first {
            $0.exec.split(separator: " ").first?.split(separator: "/").last.map(String.init) == command
        })?.id
    }

    /// "omarchy-menu:setup" is a page of Omarchy's menu.
    public static let menuScheme = "omarchy-menu"

    /// Start an application by its id, the way the launcher does: in a scope
    /// of its own, so that it does not end with Skyfall.
    @discardableResult
    public static func launch(id: String) -> Bool {
        HostCommand.isInstalled("uwsm-app")
            ? HostCommand.start(["uwsm-app", "--", id + ".desktop"])
            : HostCommand.start(["gtk-launch", id])
    }

    @discardableResult
    public static func open(_ link: String) -> Bool {
        if link.hasPrefix(OmarchyInstall.scheme + ":") {
            return OmarchyInstall.open(link)
        }
        if link.hasPrefix(menuScheme + ":") {
            return HostCommand.start(["omarchy-menu", "summon", String(link.dropFirst(menuScheme.count + 1))])
        }
        if link.hasPrefix(DesktopOrder.scheme + ":") {
            return DesktopOrder.run(String(link.dropFirst(DesktopOrder.scheme.count + 1)))
        }
        return HostCommand.start(["xdg-open", link])
    }
}

/// Other programs. Arguments are passed as they are: no shell reads them.
public enum HostCommand {
    public static func isInstalled(_ name: String) -> Bool { path(name) != nil }

    static func path(_ name: String) -> String? {
        if name.contains("/") { return access(name, X_OK) == 0 ? name : nil }
        return (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/local/bin:/usr/bin").split(separator: ":")
            .map { "\($0)/\(name)" }.first { access($0, X_OK) == 0 }
    }

    public static func process(_ arguments: [String]) -> Process? {
        guard let name = arguments.first, let path = path(name) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = Array(arguments.dropFirst())
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    /// Its output as bytes; nil when it failed, or took longer than `timeoutMs`.
    public static func data(_ arguments: [String], input: Data? = nil, timeoutMs: Int = 5000) -> Data? {
        guard let process = process(arguments) else { return nil }
        let output = Pipe()
        process.standardOutput = output
        let feed = input.map { _ in Pipe() }
        if let feed { process.standardInput = feed }
        guard (try? process.run()) != nil else { return nil }
        if let feed, let input {
            // On a thread of its own: it may write before it has read it all.
            DispatchQueue.global().async {
                _ = UnixSocket.writeAll(feed.fileHandleForWriting.fileDescriptor, input)
                try? feed.fileHandleForWriting.close()
            }
        }
        let limit = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(timeoutMs), execute: limit)
        // Read before waiting: a full pipe would keep it from ending.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        limit.cancel()
        return process.terminationReason == .exit && process.terminationStatus == 0 ? data : nil
    }

    public static func run(_ arguments: [String], input: Data? = nil, timeoutMs: Int = 5000) -> String? {
        data(arguments, input: input, timeoutMs: timeoutMs).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Start it and go on; false when it is not installed.
    @discardableResult
    public static func start(_ arguments: [String]) -> Bool {
        guard let program = arguments.first.flatMap(path) else { return false }
        let strings = arguments.map { strdup($0) } + [nil]
        defer { strings.forEach { free($0) } }
        return sf_launch(program, strings) == 0
    }

    /// Returns when this program is asked to end.
    public static func waitForEnd() { _ = sf_wait_for_end() }
}

/// Pictures of the screen, through grim.
public enum Capture {
    public enum Format: Sendable {
        case jpeg, png
        /// Not compressed at all: for a program that reads it right away.
        case ppm

        var arguments: [String] {
            switch self {
            case .jpeg: ["-t", "jpeg", "-q", "90"]
            case .png: ["-t", "png", "-l", "1"]
            case .ppm: ["-t", "ppm"]
            }
        }
    }

    /// Skyfall's own card in the bar. Hyprland does not list it among the
    /// surfaces, so the panel says when it is on the screen.
    private static let cardLock = NSLock()
    nonisolated(unsafe) private static var cards: Set<Int32> = []

    public static func noteCard(open: Bool, from connection: Int32) {
        cardLock.withLock { _ = open ? cards.insert(connection).inserted : cards.remove(connection) != nil }
    }

    /// Skyfall must not read its own words, or click behind its own panel.
    static func waitUntilUncovered(timeoutMs: Int = 500) {
        for _ in 0..<(timeoutMs / 20) {
            let covered = cardLock.withLock { !cards.isEmpty }
                || Hyprland.layers().contains { $0.namespace == "omarchy-keyboard-panel" }
            guard covered else { return }
            usleep(20_000)
        }
    }

    /// One window without what lies over it: nil when grim is too old for it.
    public static func window(_ window: DesktopWindow, scale: Double, format: Format = .jpeg) -> Data? {
        guard let identifier = window.identifier else { return nil }
        // When a frame of a window cannot be had, as of one that is closing,
        // grim 1.5 trips over its own error message. A limit of 1 is how the
        // kernel is told to make no crash report of that.
        return HostCommand.data(
            ["prlimit", "--core=1", "grim", "-T", identifier, "-s", String(format: "%.4f", scale)] + format.arguments + ["-"], timeoutMs: 4000
        )
    }

    /// A part of the layout; `scale` is pixels for each logical one. The
    /// pointer is left out.
    public static func image(_ area: CGRect, scale: Double, format: Format = .jpeg) -> Data? {
        waitUntilUncovered()
        let whole = area.integral
        let region = "\(Int(whole.minX)),\(Int(whole.minY)) \(max(1, Int(whole.width)))x\(max(1, Int(whole.height)))"
        return HostCommand.data(
            ["grim", "-g", region, "-s", String(format: "%.4f", scale)] + format.arguments + ["-"], timeoutMs: 4000
        )
    }
}
