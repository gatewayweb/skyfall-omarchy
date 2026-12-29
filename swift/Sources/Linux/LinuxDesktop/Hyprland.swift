import CLinuxDesktop
import Foundation

#if canImport(Glibc)
import Glibc
#endif

// ---------------------------------------------------------------------------
// Hyprland: windows, the pointer and the outputs, over its own socket
//
// The socket answers in a fraction of a millisecond; `hyprctl` would be a
// process for each question.
// ---------------------------------------------------------------------------

/// One window, in the layout's logical coordinates.
public struct DesktopWindow: Sendable, Equatable {
    public var address: String
    public var appClass: String
    public var title: String
    public var pid: Int32
    public var frame: CGRect
    public var workspace: Int
    /// 0 is the window used last.
    public var focusOrder: Int
    public var floating: Bool
    public var hidden: Bool
    /// The name that other programs know the window by, such as grim.
    public var identifier: String? = nil
}

public struct DesktopOutput: Sendable, Equatable {
    public var id: Int
    public var name: String
    public var frame: CGRect
    public var scale: Double
    public var focused: Bool
    public var workspace: Int
}

/// A layer surface: the bar, a menu, a lock screen.
public struct DesktopLayer: Sendable, Equatable {
    public var namespace: String
    /// 0 background to 3 overlay.
    public var level: Int
    public var frame: CGRect
    public var pid: Int32
}

public enum Hyprland {
    private static var directory: String? {
        let environment = ProcessInfo.processInfo.environment
        guard let runtime = environment["XDG_RUNTIME_DIR"] else { return nil }
        if let signature = environment["HYPRLAND_INSTANCE_SIGNATURE"], !signature.isEmpty {
            return "\(runtime)/hypr/\(signature)"
        }
        // Started outside the session: the one instance there is.
        let instances = (try? FileManager.default.contentsOfDirectory(atPath: "\(runtime)/hypr")) ?? []
        return instances.count == 1 ? "\(runtime)/hypr/\(instances[0])" : nil
    }

    public static var isRunning: Bool { directory != nil }

    /// Ask Hyprland; nil when it does not answer.
    public static func request(_ command: String, timeoutMs: Int32 = 1000) -> String? {
        guard let directory else { return nil }
        guard let descriptor = UnixSocket.connect(path: "\(directory)/.socket.sock", timeoutMs: timeoutMs) else {
            return nil
        }
        defer { close(descriptor) }
        guard UnixSocket.write(descriptor, Data(command.utf8)) else { return nil }
        return UnixSocket.readAll(descriptor).map { String(decoding: $0, as: UTF8.self) }
    }

    static func json(_ command: String) -> Any? {
        request("j/" + command).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
    }

    /// Run a dispatcher; `old` is its spelling from before the Lua config.
    @discardableResult
    public static func dispatch(_ lua: String, old: String? = nil) -> Bool {
        let answer = request("dispatch \(lua)")?.trimmingCharacters(in: .whitespacesAndNewlines)
        if answer == "ok" { return true }
        return old.map { request("dispatch \($0)")?.trimmingCharacters(in: .whitespacesAndNewlines) == "ok" } ?? false
    }

    // MARK: Windows

    private static func number(_ value: Any?) -> Double { (value as? NSNumber)?.doubleValue ?? 0 }

    private static func window(_ value: Any) -> DesktopWindow? {
        guard let entry = value as? [String: Any], let address = entry["address"] as? String,
            let at = entry["at"] as? [Any], let size = entry["size"] as? [Any], at.count == 2, size.count == 2
        else { return nil }
        return DesktopWindow(
            address: address, appClass: entry["class"] as? String ?? "", title: entry["title"] as? String ?? "",
            pid: Int32(number(entry["pid"])),
            frame: CGRect(x: number(at[0]), y: number(at[1]), width: number(size[0]), height: number(size[1])),
            workspace: Int(number((entry["workspace"] as? [String: Any])?["id"])),
            focusOrder: Int(number(entry["focusHistoryID"])), floating: entry["floating"] as? Bool ?? false,
            hidden: entry["hidden"] as? Bool ?? false, identifier: entry["stableId"] as? String
        )
    }

    /// Every window, the one used last first.
    public static func windows() -> [DesktopWindow] {
        (json("clients") as? [Any] ?? []).compactMap(window).sorted { $0.focusOrder < $1.focusOrder }
    }

    public static func activeWindow() -> DesktopWindow? { json("activewindow").flatMap(window) }

    /// Windows on a workspace that is shown on some output.
    public static func visibleWindows() -> [DesktopWindow] {
        let shown = Set(outputs().map(\.workspace))
        return windows().filter { shown.contains($0.workspace) && !$0.hidden }
    }

    @discardableResult
    public static func focus(_ window: DesktopWindow) -> Bool {
        dispatch("hl.dsp.focus({ window = \"address:\(window.address)\" })", old: "focuswindow address:\(window.address)")
    }

    // MARK: Outputs and layers

    public static func outputs() -> [DesktopOutput] {
        (json("monitors") as? [[String: Any]] ?? []).map { entry in
            let scale = max(number(entry["scale"]), 0.1)
            var (width, height) = (number(entry["width"]) / scale, number(entry["height"]) / scale)
            if Int(number(entry["transform"])) % 2 == 1 { swap(&width, &height) }
            return DesktopOutput(
                id: Int(number(entry["id"])), name: entry["name"] as? String ?? "",
                frame: CGRect(x: number(entry["x"]), y: number(entry["y"]), width: width.rounded(), height: height.rounded()),
                scale: scale, focused: entry["focused"] as? Bool ?? false,
                workspace: Int(number((entry["activeWorkspace"] as? [String: Any])?["id"]))
            )
        }
    }

    public static func layers() -> [DesktopLayer] {
        var found: [DesktopLayer] = []
        for (_, output) in json("layers") as? [String: [String: Any]] ?? [:] {
            for (level, surfaces) in output["levels"] as? [String: [[String: Any]]] ?? [:] {
                for surface in surfaces {
                    found.append(DesktopLayer(
                        namespace: surface["namespace"] as? String ?? "", level: Int(level) ?? 0,
                        frame: CGRect(
                            x: number(surface["x"]), y: number(surface["y"]),
                            width: number(surface["w"]), height: number(surface["h"])
                        ),
                        pid: Int32(number(surface["pid"]))
                    ))
                }
            }
        }
        return found
    }

    // MARK: Pointer

    public static func cursor() -> CGPoint? {
        guard let entry = json("cursorpos") as? [String: Any] else { return nil }
        return CGPoint(x: number(entry["x"]), y: number(entry["y"]))
    }

    @discardableResult
    public static func moveCursor(to point: CGPoint) -> Bool {
        let (x, y) = (Int(point.x.rounded()), Int(point.y.rounded()))
        return dispatch("hl.dsp.cursor.move({ x = \(x), y = \(y) })", old: "movecursor \(x) \(y)")
    }

    /// Ask the window with the focus to close; it may still ask about unsaved work.
    @discardableResult
    public static func closeActiveWindow() -> Bool {
        dispatch("hl.dsp.window.close()", old: "killactive")
    }

    // MARK: Events

    /// Calls `handler` on a thread of its own with every event ("openwindow",
    /// "activewindowv2", …) and its data, until the socket closes.
    public static func watch(_ handler: @escaping @Sendable (String, String) -> Void) {
        guard let directory, let descriptor = UnixSocket.connect(path: "\(directory)/.socket2.sock", timeoutMs: 0)
        else { return }
        let thread = Thread {
            defer { close(descriptor) }
            var pending = Data()
            while let chunk = UnixSocket.readSome(descriptor) {
                pending.append(chunk)
                while let newline = pending.firstIndex(of: 0x0A) {
                    let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                    pending.removeSubrange(pending.startIndex...newline)
                    guard let mark = line.range(of: ">>") else { continue }
                    handler(String(line[..<mark.lowerBound]), String(line[mark.upperBound...]))
                }
            }
        }
        thread.name = "skyfall-hyprland"
        thread.start()
    }
}

/// Stream sockets by path, and nothing more.
public enum UnixSocket {
    private static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    /// `timeoutMs` 0 waits for ever.
    public static func connect(path: String, timeoutMs: Int32) -> Int32? {
        guard var address = address(path) else { return nil }
        let descriptor = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        guard descriptor >= 0 else { return nil }
        if timeoutMs > 0 {
            var limit = timeval(tv_sec: Int(timeoutMs / 1000), tv_usec: Int(timeoutMs % 1000) * 1000)
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Glibc.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    /// A socket only this user can reach. An old file of the same name, left
    /// by a process that is gone, is replaced.
    public static func listen(path: String) -> Int32? {
        guard var address = address(path) else { return nil }
        if let running = connect(path: path, timeoutMs: 200) {
            close(running)
            return nil
        }
        unlink(path)
        let descriptor = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        guard descriptor >= 0 else { return nil }
        let before = umask(0o177)
        defer { umask(before) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, Glibc.listen(descriptor, 8) == 0 else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    /// Who is at the other end.
    public static func peer(_ descriptor: Int32) -> (pid: pid_t, uid: uid_t)? {
        var pid: Int32 = 0
        var uid: UInt32 = 0
        return sf_peer(descriptor, &pid, &uid) == 0 ? (pid, uid) : nil
    }

    public static func write(_ descriptor: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = send(descriptor, bytes.baseAddress! + sent, bytes.count - sent, Int32(MSG_NOSIGNAL))
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                sent += count
            }
            return true
        }
    }

    /// The same for a pipe, which takes no flags. Whoever reads it may be gone.
    static func writeAll(_ descriptor: Int32, _ data: Data) -> Bool {
        signal(SIGPIPE, SIG_IGN)
        return data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = Glibc.write(descriptor, bytes.baseAddress! + sent, bytes.count - sent)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                sent += count
            }
            return true
        }
    }

    /// The next bytes; nil at the end, or when the timeout passed.
    public static func readSome(_ descriptor: Int32) -> Data? {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            return count > 0 ? Data(buffer[0..<count]) : nil
        }
    }

    public static func readAll(_ descriptor: Int32) -> Data? {
        var all = Data()
        while let chunk = readSome(descriptor) { all.append(chunk) }
        return all.isEmpty ? nil : all
    }
}
