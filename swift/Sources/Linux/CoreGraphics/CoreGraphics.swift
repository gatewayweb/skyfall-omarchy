@_exported import Foundation
import LinuxDesktop

// ---------------------------------------------------------------------------
// CoreGraphics on Linux: displays, the window list and the names of events,
// answered by Hyprland
// ---------------------------------------------------------------------------

public typealias CFTypeRef = Any
public typealias CFString = String
public typealias CFDictionary = NSDictionary
public typealias CGDirectDisplayID = UInt32
public typealias CGWindowID = UInt32
public typealias CGKeyCode = UInt16

// MARK: Displays

/// Several questions about the displays come together; one answer serves them.
private final class Outputs: @unchecked Sendable {
    static let shared = Outputs()
    private let lock = NSLock()
    private var known: [DesktopOutput] = []
    private var readAt = Date.distantPast

    func current() -> [DesktopOutput] {
        lock.lock()
        defer { lock.unlock() }
        if Date().timeIntervalSince(readAt) > 1 {
            known = Hyprland.outputs().sorted { $0.id < $1.id }
            readAt = Date()
        }
        return known
    }
}

public func CGMainDisplayID() -> CGDirectDisplayID { Outputs.shared.current().first.map { UInt32($0.id) } ?? 0 }

@discardableResult
public func CGGetActiveDisplayList(
    _ capacity: UInt32, _ ids: UnsafeMutablePointer<CGDirectDisplayID>?, _ count: UnsafeMutablePointer<UInt32>
) -> Int32 {
    let outputs = Outputs.shared.current()
    if let ids {
        for (index, output) in outputs.prefix(Int(capacity)).enumerated() { ids[index] = UInt32(output.id) }
    }
    count.pointee = UInt32(outputs.count)
    return 0
}

public func CGDisplayBounds(_ id: CGDirectDisplayID) -> CGRect {
    Outputs.shared.current().first { $0.id == Int(id) }?.frame ?? .zero
}

/// Pixels for each logical one, the most of any display.
public func largestDisplayScale() -> Double { Outputs.shared.current().map(\.scale).max() ?? 1 }

/// Any client may take pictures on Hyprland, unless it is told otherwise.
public func CGPreflightScreenCaptureAccess() -> Bool { Hyprland.isRunning }

// MARK: The window list

public struct CGWindowListOption: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let optionOnScreenOnly = CGWindowListOption(rawValue: 1)
    public static let excludeDesktopElements = CGWindowListOption(rawValue: 16)
}

public let kCGNullWindowID: CGWindowID = 0
public let kCGWindowOwnerPID = "kCGWindowOwnerPID"
public let kCGWindowOwnerName = "kCGWindowOwnerName"
public let kCGWindowLayer = "kCGWindowLayer"
public let kCGWindowBounds = "kCGWindowBounds"
public let kCGWindowAlpha = "kCGWindowAlpha"
public let kCGWindowNumber = "kCGWindowNumber"

/// Windows front to back, with the surfaces over them (menus, a password
/// prompt, the lock screen) first, on a layer above 0.
public func CGWindowListCopyWindowInfo(_ options: CGWindowListOption, _ relativeTo: CGWindowID) -> Any? {
    func bounds(_ frame: CGRect) -> NSDictionary {
        let values: [String: Double] = ["X": frame.minX, "Y": frame.minY, "Width": frame.width, "Height": frame.height]
        return NSDictionary(dictionary: values)
    }
    let surfaces = Hyprland.layers().filter { $0.level >= 2 }.sorted { $0.level > $1.level }.map { layer -> [String: Any] in
        [
            kCGWindowOwnerPID: pid_t(0), kCGWindowOwnerName: layer.namespace, kCGWindowLayer: layer.level * 100,
            kCGWindowBounds: bounds(layer.frame), kCGWindowAlpha: 1.0,
        ]
    }
    // A floating window is over every tiled one, whichever was used last.
    let windows = Hyprland.visibleWindows()
    let ordered = windows.filter(\.floating) + windows.filter { !$0.floating }
    return surfaces + ordered.map { window -> [String: Any] in
        [
            kCGWindowOwnerPID: window.pid, kCGWindowOwnerName: window.appClass, kCGWindowLayer: 0,
            kCGWindowBounds: bounds(window.frame), kCGWindowAlpha: 1.0,
        ]
    }
}

extension CGRect {
    public init?(dictionaryRepresentation dictionary: CFDictionary) {
        func value(_ key: String) -> Double? { (dictionary[key] as? NSNumber)?.doubleValue ?? dictionary[key] as? Double }
        guard let x = value("X"), let y = value("Y"), let width = value("Width"), let height = value("Height")
        else { return nil }
        self.init(x: x, y: y, width: width, height: height)
    }
}

// MARK: Events

public enum CGEventType: UInt32, Sendable {
    case null = 0
    case leftMouseDown = 1, leftMouseUp = 2, rightMouseDown = 3, rightMouseUp = 4, mouseMoved = 5
    case leftMouseDragged = 6, rightMouseDragged = 7, keyDown = 10, keyUp = 11, flagsChanged = 12
    case scrollWheel = 22, tabletPointer = 23, tabletProximity = 24
    case otherMouseDown = 25, otherMouseUp = 26, otherMouseDragged = 27
}

public struct CGEventFlags: OptionSet, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let maskShift = CGEventFlags(rawValue: 0x20000)
    public static let maskControl = CGEventFlags(rawValue: 0x40000)
    public static let maskAlternate = CGEventFlags(rawValue: 0x80000)
    public static let maskCommand = CGEventFlags(rawValue: 0x100000)
}

public enum CGMouseButton: UInt32, Sendable { case left, right, center }

public enum CGEventSourceStateID: Int32, Sendable {
    case privateState = -1, combinedSessionState = 0, hidSystemState = 1
}

public final class CGEventSource {
    /// Wayland tells no client which buttons are down.
    public static func buttonState(_ state: CGEventSourceStateID, button: CGMouseButton) -> Bool { false }
}

/// Only the way to ask where the pointer is.
public final class CGEvent {
    public let location: CGPoint
    public init?(source: CGEventSource?) {
        guard let location = Hyprland.cursor() else { return nil }
        self.location = location
    }
}
