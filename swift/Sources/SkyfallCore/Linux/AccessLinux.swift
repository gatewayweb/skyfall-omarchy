#if os(Linux)
import AppKit
import ApplicationServices
import Foundation

// ---------------------------------------------------------------------------
// AccessibilityAccess.swift and WebAccessibility.swift for Linux
// ---------------------------------------------------------------------------

/// The accessibility bus is open to every program of the person who is logged
/// in. There is nothing to grant.
public enum AccessibilityAccess {
    public static var isSplit: Bool { false }
    public static var paneName: String { "Accessibility" }
    public static func isGrantedForAllApps() -> Bool { AXIsProcessTrusted() }
    public static func requestForAllApps() {}
}

/// Chromium and Electron build the tree of a page once someone reads the
/// window, and the first reading comes too early to have it.
public final class WebAccessibility: @unchecked Sendable {
    public static let shared = WebAccessibility()

    /// How long after the first reading a page may take to appear.
    static let buildLimitMs: Double = 3000

    private let lock = NSLock()
    private var woken: [pid_t: Double] = [:]

    /// Chromium's own files lie beside its program, whatever it is called.
    static func isChromium(program: String) -> Bool {
        let directory = URL(fileURLWithPath: program).deletingLastPathComponent()
        return ["chrome_100_percent.pak", "v8_context_snapshot.bin"].contains {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
    }

    /// Until when (uptime ms) the page of an app that shows none may still
    /// come; nil when there is none to wait for.
    func wake(pid: pid_t) -> Double? {
        guard pid > 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let known = woken[pid] { return known > Self.nowMs() ? known : nil }
        let program = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe")
        guard let program, Self.isChromium(program: program) else {
            woken[pid] = 0
            return nil
        }
        let deadline = Self.nowMs() + Self.buildLimitMs
        woken[pid] = deadline
        return deadline
    }

    static func nowMs() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 }

    /// Repeat `walk` until the page is there and has stopped growing.
    static func waitForPage<Tree>(
        until deadlineMs: Double, pauseMs: Double = 100,
        walk: () -> Tree, size: (Tree) -> (count: Int, hasPage: Bool)
    ) -> Tree {
        var tree = walk()
        var before = size(tree)
        while nowMs() < deadlineMs {
            Thread.sleep(forTimeInterval: pauseMs / 1000)
            tree = walk()
            let now = size(tree)
            if now.hasPage, now.count == before.count { break }
            before = now
        }
        return tree
    }
}
#endif
