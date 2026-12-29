import Foundation
import LinuxDesktop

// ---------------------------------------------------------------------------
// Observers: hearing that an application changed
//
// While someone listens, every application reports every change. So Skyfall
// listens only around a request, and stops a minute after the last look at the
// screen.
// ---------------------------------------------------------------------------

public typealias AXObserverCallback = (AXObserver, AXUIElement, CFString, UnsafeMutableRawPointer?) -> Void

public final class AXObserver: @unchecked Sendable {
    let pid: pid_t
    let callback: AXObserverCallback
    fileprivate let lock = NSLock()
    fileprivate var context: UnsafeMutableRawPointer?
    fileprivate var isInstalled = false

    init(pid: pid_t, callback: @escaping AXObserverCallback) {
        self.pid = pid
        self.callback = callback
    }

    fileprivate func tell(_ notification: String) {
        lock.lock()
        let (context, isInstalled) = (context, isInstalled)
        lock.unlock()
        if isInstalled { callback(self, AXUIElement(pid: pid), notification, context) }
    }
}

public func AXObserverCreate(
    _ pid: pid_t, _ callback: @escaping AXObserverCallback, _ observer: UnsafeMutablePointer<AXObserver?>
) -> AXError {
    observer.pointee = AXObserver(pid: pid, callback: callback)
    return .success
}

/// Everything is heard once there is an observer; its name says no more.
@discardableResult
public func AXObserverAddNotification(
    _ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ context: UnsafeMutableRawPointer?
) -> AXError {
    observer.lock.lock()
    observer.context = context
    observer.lock.unlock()
    return .success
}

// The Mac delivers through a run loop. Here an observer is told on the thread
// that listens; adding its "source" is what turns it on.
public struct CFRunLoop: Sendable {}
public struct CFRunLoopMode: Sendable { public static let commonModes = CFRunLoopMode() }
public struct CFRunLoopSource: Sendable { let observer: AXObserver }

public func CFRunLoopGetMain() -> CFRunLoop { CFRunLoop() }
public func AXObserverGetRunLoopSource(_ observer: AXObserver) -> CFRunLoopSource { CFRunLoopSource(observer: observer) }
public func CFRunLoopAddSource(_ loop: CFRunLoop, _ source: CFRunLoopSource, _ mode: CFRunLoopMode) {
    ChangeWatch.shared.add(source.observer)
}
public func CFRunLoopRemoveSource(_ loop: CFRunLoop, _ source: CFRunLoopSource, _ mode: CFRunLoopMode) {
    ChangeWatch.shared.remove(source.observer)
}

final class ChangeWatch: @unchecked Sendable {
    static let shared = ChangeWatch()
    private static let idleSeconds = 60.0

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "skyfall.changes")
    private var observers: [AXObserver] = []
    private var isListening = false
    private var watchesWindows = false
    private var lastLook = Date.distantPast

    /// Changes that happen all the time without anything being different: a
    /// blinking caret, a progress bar's value.
    private static let ignored: Set<String> = ["TextCaretMoved", "BoundsChanged", "VisibleDataChanged"]

    func add(_ observer: AXObserver) {
        observer.lock.lock()
        observer.isInstalled = true
        observer.lock.unlock()
        lock.lock()
        observers.append(observer)
        lock.unlock()
        keepAwake()
    }

    func remove(_ observer: AXObserver) {
        observer.lock.lock()
        observer.isInstalled = false
        observer.lock.unlock()
        lock.lock()
        observers.removeAll { $0 === observer }
        lock.unlock()
    }

    /// The screen was looked at: listen, or go on listening.
    func keepAwake() {
        queue.async { [self] in
            lock.lock()
            lastLook = Date()
            let start = !isListening && !observers.isEmpty
            if start { isListening = true }
            let startWindows = start && !watchesWindows
            if startWindows { watchesWindows = true }
            lock.unlock()
            guard start else { return }
            A11y.watch { [weak self] bus, event, detail in
                guard !Self.ignored.contains(event) else { return }
                self?.changed(bus: bus, event: event, detail: detail)
            }
            // A terminal has no tree; its title and windows still change.
            if startWindows {
                Hyprland.watch { [weak self] event, _ in
                    if ["activewindowv2", "openwindow", "closewindow", "windowtitlev2"].contains(event) {
                        self?.windowsChanged(focus: event == "activewindowv2")
                    }
                }
            }
            sleepLater()
        }
    }

    private func sleepLater() {
        queue.asyncAfter(deadline: .now() + Self.idleSeconds) { [self] in
            lock.lock()
            let idle = Date().timeIntervalSince(lastLook) >= Self.idleSeconds
            if idle { isListening = false }
            lock.unlock()
            if idle { A11y.unwatch() } else { sleepLater() }
        }
    }

    private func current() -> [AXObserver] {
        lock.lock()
        defer { lock.unlock() }
        return observers
    }

    private func changed(bus: String, event: String, detail: String) {
        for observer in current() where Applications.bus(pid: observer.pid) == bus {
            observer.tell(event == "Activate" ? "AXFocusedWindowChanged" : "AXLayoutChanged")
        }
    }

    private func windowsChanged(focus: Bool) {
        for observer in current() { observer.tell(focus ? "AXFocusedWindowChanged" : "AXTitleChanged") }
    }
}
