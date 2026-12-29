@_exported import ApplicationServices
@_exported import CoreGraphics
@_exported import Foundation
import LinuxDesktop

// ---------------------------------------------------------------------------
// AppKit on Linux: which applications run and which is in front, from the
// windows Hyprland has. There is no user interface in here.
// ---------------------------------------------------------------------------

/// A process with a window. What it is called comes from its desktop entry.
public final class NSRunningApplication: @unchecked Sendable {
    public enum ActivationPolicy: Sendable { case regular, accessory, prohibited }
    public struct ActivationOptions: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let activateAllWindows = ActivationOptions(rawValue: 1)
    }

    public let window: DesktopWindow
    private let app: DesktopApp?

    init(_ window: DesktopWindow) {
        self.window = window
        app = DesktopApps.app(windowClass: window.appClass)
    }

    /// One process can have windows of several applications, as Chromium does
    /// with web apps: the one used last counts.
    public convenience init?(processIdentifier pid: pid_t) {
        guard pid > 0, let window = Hyprland.windows().first(where: { $0.pid == pid }) else { return nil }
        self.init(window)
    }

    public static func runningApplications(withBundleIdentifier id: String) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == id }
    }

    public var processIdentifier: pid_t { window.pid }
    public var bundleIdentifier: String? { app?.id ?? (window.appClass.isEmpty ? nil : window.appClass) }
    public var localizedName: String? {
        app?.name ?? (window.appClass.isEmpty ? window.title : window.appClass.split(separator: ".").last.map(String.init))
    }
    public var bundleURL: URL? { app.map { URL(fileURLWithPath: $0.path) } }
    public var activationPolicy: ActivationPolicy { .regular }
    public var isTerminated: Bool { kill(window.pid, 0) != 0 && errno == ESRCH }
    public var isHidden: Bool { window.hidden }
    public var isActive: Bool { NSWorkspace.shared.frontmostApplication?.window.address == window.address }
    public var icon: NSImage? { nil }
    public var launchDate: Date? {
        (try? FileManager.default.attributesOfItem(atPath: "/proc/\(window.pid)"))?[.creationDate] as? Date
    }

    /// From a special workspace; `activate` brings that one up too.
    public func unhide() {}

    @discardableResult
    public func activate(options: ActivationOptions = []) -> Bool { Hyprland.focus(window) }
}

public final class NSWorkspace: @unchecked Sendable {
    public static let shared = NSWorkspace()
    public static let didLaunchApplicationNotification = Notification.Name("NSWorkspaceDidLaunchApplication")
    public static let didTerminateApplicationNotification = Notification.Name("NSWorkspaceDidTerminateApplication")
    public static let didActivateApplicationNotification = Notification.Name("NSWorkspaceDidActivateApplication")
    public static let applicationUserInfoKey = "NSWorkspaceApplicationKey"

    public final class OpenConfiguration: @unchecked Sendable {
        public var activates = true
        public init() {}
    }

    public let notificationCenter = NotificationCenter()
    private let lock = NSLock()
    private var isWatching = false

    /// Turn Hyprland's events into the notifications of a workspace.
    public func startWatching() {
        lock.lock()
        defer { lock.unlock() }
        guard !isWatching else { return }
        isWatching = true
        Hyprland.watch { event, _ in
            switch event {
            case "openwindow": NSWorkspace.shared.post(NSWorkspace.didLaunchApplicationNotification)
            case "closewindow": NSWorkspace.shared.post(NSWorkspace.didTerminateApplicationNotification)
            case "activewindowv2": NSWorkspace.shared.post(NSWorkspace.didActivateApplicationNotification)
            default: break
            }
        }
    }

    private func post(_ name: Notification.Name) {
        let front = name == Self.didActivateApplicationNotification ? frontmostApplication : nil
        notificationCenter.post(
            name: name, object: self, userInfo: front.map { [Self.applicationUserInfoKey: $0] }
        )
    }

    /// While a panel or a menu has the keyboard no window is active; the one
    /// used last is still the one a request is about.
    public var frontmostApplication: NSRunningApplication? {
        if let window = Hyprland.activeWindow(), window.pid > 0 { return NSRunningApplication(window) }
        return Hyprland.visibleWindows().first.map(NSRunningApplication.init)
    }

    public var runningApplications: [NSRunningApplication] {
        var seen = Set<String>()
        return Hyprland.windows().map(NSRunningApplication.init)
            .filter { seen.insert("\($0.processIdentifier) \($0.bundleIdentifier ?? "")").inserted }
    }

    public func urlForApplication(withBundleIdentifier id: String) -> URL? {
        DesktopApps.installed().first { $0.id == id }.map { URL(fileURLWithPath: $0.path) }
    }

    /// The id and the name of an application, from its desktop entry.
    public func application(at url: URL) -> (id: String, name: String)? {
        DesktopApps.read(url).map { ($0.id, $0.name) }
    }

    /// Only for web links, the one kind Skyfall asks about.
    public func urlForApplication(toOpen link: URL) -> URL? {
        DesktopApps.defaultBrowser().flatMap(urlForApplication(withBundleIdentifier:))
    }

    @discardableResult
    public func open(_ url: URL) -> Bool {
        url.pathExtension == "desktop" && url.isFileURL
            ? DesktopApps.launch(id: url.deletingPathExtension().lastPathComponent)
            : DesktopApps.open(url.absoluteString)
    }

    /// Opens an application, or its window when it has one, and waits for it
    /// to be there.
    @discardableResult
    public func openApplication(at url: URL, configuration: OpenConfiguration) async throws -> NSRunningApplication {
        let id = url.deletingPathExtension().lastPathComponent
        if let running = runningApplications.first(where: { $0.bundleIdentifier == id }) {
            running.activate()
            return running
        }
        let before = Set(Hyprland.windows().map(\.address))
        guard DesktopApps.launch(id: id) else { throw CocoaError(.fileNoSuchFile) }
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(100))
            let windows = Hyprland.windows().filter { !before.contains($0.address) }.map(NSRunningApplication.init)
            if let opened = windows.first(where: { $0.bundleIdentifier == id }) ?? windows.first { return opened }
        }
        throw CocoaError(.executableLoad)
    }

    /// With another browser than the default one.
    @discardableResult
    public func open(
        _ urls: [URL], withApplicationAt app: URL, configuration: OpenConfiguration
    ) async throws -> NSRunningApplication? {
        let id = app.deletingPathExtension().lastPathComponent
        guard let entry = DesktopApps.installed().first(where: { $0.id == id }),
            let program = entry.exec.split(separator: " ").first.map(String.init),
            HostCommand.start([program] + urls.map(\.absoluteString))
        else { throw CocoaError(.fileNoSuchFile) }
        try await Task.sleep(for: .milliseconds(300))
        return frontmostApplication
    }
}

/// On a Mac a program needs one before it can draw. Nothing does here.
public final class NSApplication: Sendable {
    public static let shared = NSApplication()
}

public enum NSEvent {
    /// From the bottom left of the main display, as on a Mac.
    public static var mouseLocation: CGPoint {
        let point = Hyprland.cursor() ?? .zero
        return CGPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
    }
}

/// An encoded picture. Whoever shows it decodes it.
public final class NSImage: @unchecked Sendable {
    public let data: Data
    public let size: CGSize
    public init(data: Data = Data(), size: CGSize) {
        self.data = data
        self.size = size
    }
}
