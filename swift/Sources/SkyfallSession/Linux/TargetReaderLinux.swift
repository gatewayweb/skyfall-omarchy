#if os(Linux)
import AppKit
import Foundation
import LinuxDesktop
import SkyfallCore

/// The target chip: which window a request is about. A panel is no window
/// here, so the one in front never is Skyfall's own.
public enum TargetReader {
    public static func read(excludePid: Int32? = nil) async -> TargetInfo {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != excludePid else {
            return TargetInfo(appName: "unknown", pid: 0)
        }
        return TargetInfo(
            appName: app.localizedName ?? "unknown", pid: app.processIdentifier,
            location: windowTitle(pid: app.processIdentifier)
        )
    }

    static func windowTitle(pid: Int32) -> String? {
        let title = Hyprland.windows().first { $0.pid == pid }?.title.trimmingCharacters(in: .whitespaces)
        return title?.isEmpty == false ? title : nil
    }

    static func thumbnail(pid: Int32, maxWidth: CGFloat = 320) async -> NSImage? {
        guard let data = await windowPicture(pid: pid, maxWidth: maxWidth) else { return nil }
        return NSImage(data: data, size: CGSize(width: maxWidth, height: maxWidth))
    }
}
#endif
