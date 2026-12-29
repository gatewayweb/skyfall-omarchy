@_exported import CoreGraphics
@_exported import Foundation
import LinuxDesktop

// ---------------------------------------------------------------------------
// ApplicationServices on Linux: the Mac's accessibility API over AT-SPI
//
// Skyfall's reading of the screen is written against AXUIElement, and its
// model is trained on AX roles. Both stay as they are: this translates. A
// window is read once, as a whole; its elements answer from that reading, and
// only what changes while Skyfall works (text, focus) is asked for again.
// ---------------------------------------------------------------------------

public typealias CFArray = [Any]
public typealias CFTypeID = Int
public typealias CFHashCode = UInt
public typealias CFBoolean = NSNumber

private enum TypeID {
    static let string = 1, number = 2, array = 3, element = 4, value = 5, null = 6, other = 0
}

public func CFGetTypeID(_ value: CFTypeRef?) -> CFTypeID {
    switch value {
    case is String: return TypeID.string
    case is AXUIElement: return TypeID.element
    case is AXValue: return TypeID.value
    case is NSNumber: return TypeID.number
    case is NSNull: return TypeID.null
    case is [Any]: return TypeID.array
    default: return TypeID.other
    }
}

public func CFStringGetTypeID() -> CFTypeID { TypeID.string }
public func CFNumberGetTypeID() -> CFTypeID { TypeID.number }
/// On and off are numbers here too: 0 and 1.
public func CFBooleanGetTypeID() -> CFTypeID { TypeID.number }
public func CFArrayGetTypeID() -> CFTypeID { TypeID.array }
public func CFNullGetTypeID() -> CFTypeID { TypeID.null }
public func AXUIElementGetTypeID() -> CFTypeID { TypeID.element }
public func AXValueGetTypeID() -> CFTypeID { TypeID.value }
public func CFArrayGetCount(_ array: CFArray) -> Int { array.count }
public func CFArrayGetValueAtIndex(_ array: CFArray, _ index: Int) -> Any { array[index] }
public func CFEqual(_ a: CFTypeRef?, _ b: CFTypeRef?) -> Bool {
    guard let a = a as? AXUIElement, let b = b as? AXUIElement else { return false }
    return a == b
}
public func CFHash(_ value: CFTypeRef?) -> UInt { (value as? AXUIElement).map { UInt(bitPattern: $0.hashValue) } ?? 0 }
public func unsafeDowncast(_ value: Any, to type: AXUIElement.Type) -> AXUIElement { value as! AXUIElement }

nonisolated(unsafe) public let kCFBooleanTrue: CFTypeRef = NSNumber(value: true)
nonisolated(unsafe) public let kCFBooleanFalse: CFTypeRef = NSNumber(value: false)

public let kAXRoleAttribute = "AXRole"
public let kAXSubroleAttribute = "AXSubrole"
public let kAXTitleAttribute = "AXTitle"
public let kAXDescriptionAttribute = "AXDescription"
public let kAXPlaceholderValueAttribute = "AXPlaceholderValue"
public let kAXValueAttribute = "AXValue"
public let kAXParentAttribute = "AXParent"
public let kAXWindowAttribute = "AXWindow"
public let kAXWindowsAttribute = "AXWindows"
public let kAXMinimizedAttribute = "AXMinimized"
public let kAXFocusedAttribute = "AXFocused"
public let kAXFocusedUIElementAttribute = "AXFocusedUIElement"
public let kAXSelectedTextAttribute = "AXSelectedText"
public let kAXSelectedTextRangeAttribute = "AXSelectedTextRange"
public let kAXPressAction = "AXPress"
public let kAXScrollToVisibleAction = "AXScrollToVisible"

public enum AXError: Int32, Sendable {
    case success = 0, failure = -25200, illegalArgument = -25201, invalidUIElement = -25202
    case cannotComplete = -25204, attributeUnsupported = -25205, actionUnsupported = -25206
    case notImplemented = -25208, notificationUnsupported = -25207, noValue = -25212
}

public struct CFRange: Sendable, Equatable {
    public var location: Int
    public var length: Int
    public init(location: Int = 0, length: Int = 0) { (self.location, self.length) = (location, length) }
}

public enum AXValueType: Sendable { case illegal, cgPoint, cgSize, cgRect, cfRange, axError }

public final class AXValue: Sendable {
    enum Content: Sendable { case point(CGPoint), size(CGSize), range(CFRange) }
    let content: Content
    init(_ content: Content) { self.content = content }
}

public func AXValueCreate(_ type: AXValueType, _ pointer: UnsafeRawPointer) -> AXValue? {
    switch type {
    case .cgPoint: return AXValue(.point(pointer.load(as: CGPoint.self)))
    case .cgSize: return AXValue(.size(pointer.load(as: CGSize.self)))
    case .cfRange: return AXValue(.range(pointer.load(as: CFRange.self)))
    default: return nil
    }
}

public func AXValueGetType(_ value: AXValue) -> AXValueType {
    switch value.content {
    case .point: return .cgPoint
    case .size: return .cgSize
    case .range: return .cfRange
    }
}

public func AXValueGetValue(_ value: AXValue, _ type: AXValueType, _ out: UnsafeMutableRawPointer) -> Bool {
    switch (value.content, type) {
    case (.point(let point), .cgPoint): out.storeBytes(of: point, as: CGPoint.self)
    case (.size(let size), .cgSize): out.storeBytes(of: size, as: CGSize.self)
    case (.range(let range), .cfRange): out.storeBytes(of: range, as: CFRange.self)
    default: return false
    }
    return true
}

// MARK: - A window, read once

/// A window with everything in it, in the coordinates of the screen.
final class WindowReading: @unchecked Sendable {
    let pid: pid_t
    let nodes: [A11yNode]
    let children: [[Int]]
    let origin: CGPoint
    let isPartial: Bool
    let readAtMs: Double

    init(pid: pid_t, nodes: [A11yNode], origin: CGPoint, isPartial: Bool) {
        self.pid = pid
        self.nodes = nodes
        self.origin = origin
        self.isPartial = isPartial
        var children = [[Int]](repeating: [], count: nodes.count)
        for (index, node) in nodes.enumerated() where node.parent >= 0 { children[node.parent].append(index) }
        self.children = children
        readAtMs = Self.nowMs()
    }

    static func nowMs() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 }

    func frame(_ index: Int) -> CGRect? { nodes[index].frame?.offsetBy(dx: origin.x, dy: origin.y) }

    func isInPage(_ index: Int) -> Bool {
        var next = index
        while next >= 0 {
            if AXRoles.isPage(nodes[next].role) { return true }
            next = nodes[next].parent
        }
        return false
    }

    /// What a dropdown is set to: the chosen one of its options.
    func choice(_ index: Int) -> String? {
        var next = children[index]
        while let first = next.popLast() {
            if nodes[first].states.contains(.selected), !nodes[first].name.isEmpty { return nodes[first].name }
            next += children[first]
        }
        return nil
    }

    /// The smallest thing shown at `point`.
    func hit(_ point: CGPoint) -> Int? {
        var best: (index: Int, area: Double)?
        for index in nodes.indices where nodes[index].states.contains(.showing) {
            guard let frame = frame(index), frame.contains(point) else { continue }
            let area = Double(frame.width * frame.height)
            // A child comes after its parent, and wins when it is as large.
            if best == nil || area <= best!.area { best = (index, area) }
        }
        return best?.index
    }
}

/// Finds an application on the accessibility bus and reads its windows.
enum Applications {
    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var buses: [pid_t: String] = [:]
        var latest: [pid_t: WindowReading] = [:]
    }

    private static let cache = Cache()

    /// A reading this recent serves the questions that follow it: focus, the
    /// dialog in front, what is under the pointer.
    private static let freshMs: Double = 150

    /// The bus name of a process. A sandboxed application's pid on the bus can
    /// be that of a helper, so a parent counts too.
    static func bus(pid: pid_t) -> String? {
        cache.lock.lock()
        let known = cache.buses[pid]
        cache.lock.unlock()
        if let known { return known }
        A11y.hold()
        let apps = A11y.apps()
        guard let app = apps.first(where: { $0.pid == pid }) ?? apps.first(where: { parent(of: $0.pid) == pid })
        else { return nil }
        cache.lock.lock()
        cache.buses[pid] = app.bus
        cache.lock.unlock()
        return app.bus
    }

    private static func parent(of pid: pid_t) -> pid_t {
        guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
            let end = stat.lastIndex(of: ")")
        else { return 0 }
        let fields = stat[stat.index(after: end)...].split(separator: " ")
        return fields.count > 1 ? pid_t(fields[1]) ?? 0 : 0
    }

    private static func forget(_ pid: pid_t) {
        cache.lock.lock()
        cache.buses[pid] = nil
        cache.latest[pid] = nil
        cache.lock.unlock()
    }

    /// The window of `pid` that was used last, read now unless that was just
    /// done and `fresh` does not ask for more.
    static func window(pid: pid_t, fresh: Bool = false) -> WindowReading? {
        if !fresh {
            cache.lock.lock()
            let latest = cache.latest[pid]
            cache.lock.unlock()
            if let latest, WindowReading.nowMs() - latest.readAtMs < freshMs { return latest }
        }
        guard let window = Hyprland.windows().first(where: { $0.pid == pid }), let bus = bus(pid: pid) else { return nil }
        guard let top = A11y.tree(bus: bus, path: A11y.rootPath, maxNodes: 64, maxDepth: 1, budgetMs: 700, hidden: true)
        else {
            forget(pid)
            return nil
        }
        guard let root = pick(top.nodes.filter { $0.parent == 0 }, for: window),
            let read = A11y.tree(bus: root.bus, path: root.path)
        else { return nil }
        ChangeWatch.shared.keepAwake()
        let middle = CGPoint(x: window.frame.midX, y: window.frame.midY)
        let scale = Hyprland.outputs().first { $0.frame.contains(middle) }?.scale ?? 1
        let nodes = withoutDoubles(logical(read.nodes, scale: scale, window: window.frame.size))
        let reading = WindowReading(
            pid: pid, nodes: nodes, origin: origin(of: nodes[0].frame, in: window), isPartial: read.isPartial
        )
        cache.lock.lock()
        cache.latest[pid] = reading
        cache.lock.unlock()
        return reading
    }

    /// Which of an application's windows Hyprland means: the active one, or
    /// the one with its title and size.
    private static func pick(_ windows: [A11yNode], for window: DesktopWindow) -> A11yNode? {
        func score(_ node: A11yNode) -> Double {
            var score = 0.0
            if node.states.contains(.active) { score += 4 }
            if !node.name.isEmpty, node.name == window.title { score += 8 }
            else if !node.name.isEmpty, window.title.hasPrefix(node.name) || node.name.hasPrefix(window.title) { score += 5 }
            if node.states.contains(.showing) { score += 2 }
            if let frame = node.frame, abs(frame.width - window.frame.width) <= 2,
                abs(frame.height - window.frame.height) <= 2 { score += 3 }
            return score
        }
        return windows.max { score($0) < score($1) }
    }

    /// A cell of a table takes its name from what is in it. When that is one
    /// button or link of the same name, the cell is only a box around it:
    /// "Price" would be there twice, and nobody could say which was meant.
    static func withoutDoubles(_ nodes: [A11yNode]) -> [A11yNode] {
        var result = nodes
        for index in nodes.indices where AXRoles.isControl(nodes[index].role) && !nodes[index].name.isEmpty {
            var around = nodes[index].parent
            for _ in 0..<3 where around > 0 {
                if AXRoles.isCell(nodes[around].role), nodes[around].name == nodes[index].name {
                    result[around].role = AXRoles.section
                    result[around].name = ""
                }
                around = nodes[around].parent
            }
        }
        return result
    }

    /// Every frame in logical pixels. Chromium says where its toolbar is in
    /// those, and where things are on a page in the screen's own, so a page
    /// comes out as many times too large as the screen is scaled. An
    /// application that Hyprland does not scale does the same with its window.
    static func logical(_ nodes: [A11yNode], scale: Double, window: CGSize) -> [A11yNode] {
        guard abs(scale - 1) > 0.01, let root = nodes.first else { return nodes }
        func isScaled(_ size: CGSize?, against other: CGSize?) -> (width: Bool, height: Bool) {
            guard let size, let other, other.width > 0, other.height > 0 else { return (false, false) }
            func fits(_ a: Double, _ b: Double) -> Bool { abs(a - b * scale) <= max(3, b * scale * 0.02) }
            return (fits(size.width, other.width), fits(size.height, other.height))
        }
        let whole = isScaled(root.frame?.size, against: window)
        var isPhysical = [Bool](repeating: whole.width && whole.height, count: nodes.count)
        var result = nodes
        for index in nodes.indices {
            let node = nodes[index]
            if index > 0 { isPhysical[index] = isPhysical[node.parent] }
            if !isPhysical[index], AXRoles.isPage(node.role) {
                // The part of the window the page fills.
                var around = node.parent
                while around >= 0, (nodes[around].frame?.width ?? 0) <= 0 || (nodes[around].frame?.height ?? 0) <= 0 {
                    around = nodes[around].parent
                }
                let page = isScaled(node.frame?.size, against: around >= 0 ? nodes[around].frame?.size : window)
                isPhysical[index] = page.width || page.height
            }
            guard isPhysical[index], let frame = node.frame else { continue }
            result[index].frame = CGRect(
                x: frame.minX / scale, y: frame.minY / scale, width: frame.width / scale, height: frame.height / scale
            )
        }
        return result
    }

    /// Where the window's own coordinates begin on the screen. A toolkit that
    /// draws its shadow itself counts from the edge of the shadow.
    private static func origin(of root: CGRect?, in window: DesktopWindow) -> CGPoint {
        guard let root, root.width > 0 else { return window.frame.origin }
        let extraX = root.width - window.frame.width, extraY = root.height - window.frame.height
        guard extraX > 2 || extraY > 2 else {
            return CGPoint(x: window.frame.minX - root.minX, y: window.frame.minY - root.minY)
        }
        return CGPoint(
            x: window.frame.minX - root.minX - max(0, extraX) / 2, y: window.frame.minY - root.minY - max(0, extraY) / 2
        )
    }

    /// The menu bar with the items of its closed menus.
    static func menuBar(pid: pid_t) -> [AXUIElement]? {
        guard let window = window(pid: pid),
            let index = window.nodes.firstIndex(where: { $0.role == AXRoles.menuBar }),
            let read = A11y.tree(
                bus: window.nodes[index].bus, path: window.nodes[index].path, maxNodes: 1500, budgetMs: 400, hidden: true
            ), !read.isPartial
        else { return nil }
        let bar = WindowReading(pid: pid, nodes: read.nodes, origin: window.origin, isPartial: false)
        // The Mac's first menu is the system's and is skipped by whoever reads
        // this; here none is.
        return [AXUIElement(pid: 0)] + bar.children[0].map { AXUIElement(bar, $0) }
    }
}

// MARK: - Elements

public final class AXUIElement: Hashable, @unchecked Sendable {
    enum Kind {
        case everything
        case application(pid_t)
        case object(WindowReading, Int)
        /// An application's menu bar, which is no object of its own here.
        case menuBar(pid_t, [AXUIElement])
    }

    let kind: Kind

    init(_ kind: Kind) { self.kind = kind }
    convenience init(pid: pid_t) { self.init(.application(pid)) }
    convenience init(_ window: WindowReading, _ index: Int) { self.init(.object(window, index)) }

    private var identity: String {
        switch kind {
        case .everything: return "everything"
        case .application(let pid): return "app \(pid)"
        case .menuBar(let pid, _): return "menus \(pid)"
        case .object(let window, let index): return window.nodes[index].bus + window.nodes[index].path
        }
    }

    public static func == (a: AXUIElement, b: AXUIElement) -> Bool { a === b || a.identity == b.identity }
    public func hash(into hasher: inout Hasher) { hasher.combine(identity) }

    var pid: pid_t {
        switch kind {
        case .everything: return 0
        case .application(let pid), .menuBar(let pid, _): return pid
        case .object(let window, _): return window.pid
        }
    }

    var node: A11yNode? {
        if case .object(let window, let index) = kind { return window.nodes[index] }
        return nil
    }

    func attribute(_ name: String) -> Any? {
        switch kind {
        case .everything:
            guard name == "AXFocusedApplication" else { return nil }
            return Hyprland.activeWindow().map { AXUIElement(pid: $0.pid) }
        case .application(let pid): return application(pid, name)
        case .menuBar(_, let titles): return name == "AXChildren" ? titles as [Any] : nil
        case .object(let window, let index): return object(window, index, name)
        }
    }

    private func application(_ pid: pid_t, _ name: String) -> Any? {
        guard pid > 0 else { return nil }
        switch name {
        case "AXFocusedWindow", "AXMainWindow":
            // Whoever asks for the window is about to read it.
            return Applications.window(pid: pid).map { AXUIElement($0, 0) }
        case "AXWindows":
            return Applications.window(pid: pid).map { [AXUIElement($0, 0)] as [Any] }
        case "AXFocusedUIElement":
            guard let window = Applications.window(pid: pid) else { return nil }
            // The innermost: a list and its row can both say they have it.
            return window.nodes.indices.last { window.nodes[$0].states.contains(.focused) }.map { AXUIElement(window, $0) }
        case "AXMenuBar":
            return Applications.menuBar(pid: pid).map { AXUIElement(.menuBar(pid, $0)) }
        default: return nil
        }
    }

    private func object(_ window: WindowReading, _ index: Int, _ name: String) -> Any? {
        let node = window.nodes[index]
        func text(_ value: String?) -> Any? { value.flatMap { $0.isEmpty ? nil : $0 } }
        switch name {
        case "AXRole":
            // A paragraph of a web page has no words itself: they are in its parts.
            let isOnlyBox = AXRoles.isText(node.role) && !window.children[index].isEmpty
                && !(node.name + (node.value ?? "")).contains { !$0.isWhitespace && $0 != "\u{FFFC}" }
            return isOnlyBox ? "AXGroup" : AXRoles.role(node, isWindow: index == 0, inPage: window.isInPage(index))
        case "AXSubrole": return AXRoles.subrole(node)
        case "AXRoleDescription": return AXRoles.words(node)
        case "AXTitle": return AXRoles.isField(node) || AXRoles.isText(node.role) ? nil : text(node.name)
        case "AXDescription": return AXRoles.isField(node) ? text(node.name) : nil
        case "AXPlaceholderValue": return text(node.placeholder)
        case "AXHelp": return text(node.description)
        case "AXValue":
            if AXRoles.isSwitch(node) { return NSNumber(value: node.states.contains(.checked) || node.states.contains(.pressed) ? 1 : 0) }
            if AXRoles.isField(node) {
                // What Skyfall just typed is not in the reading.
                guard WindowReading.nowMs() - window.readAtMs > 100, node.role != AXRoles.password else { return text(node.value) }
                return A11y.text(bus: node.bus, path: node.path) ?? text(node.value)
            }
            if node.role == AXRoles.dropdown { return text(window.choice(index)) }
            return AXRoles.isText(node.role) ? text(node.name) ?? text(node.value) : nil
        case "AXEnabled":
            return NSNumber(value: node.states.contains(.enabled) || node.states.contains(.sensitive))
        case "AXFocused": return NSNumber(value: node.states.contains(.focused))
        case "AXMinimized": return NSNumber(value: node.states.contains(.iconified))
        case "AXPosition": return window.frame(index).map { AXValue(.point($0.origin)) }
        case "AXSize":
            guard let frame = window.frame(index) else { return nil }
            if node.states.contains(.showing) { return AXValue(.size(frame.size)) }
            // Further down the page.
            if node.states.contains(.visible), window.isInPage(index) { return AXValue(.size(frame.size)) }
            return node.role == AXRoles.menuItem ? AXValue(.size(.zero)) : nil
        case "AXChildren": return window.children[index].map { AXUIElement(window, $0) } as [Any]
        case "AXVisibleRows":
            let rows = window.children[index].filter { AXRoles.isRow(window.nodes[$0].role) }
            return rows.isEmpty ? nil : rows.map { AXUIElement(window, $0) } as [Any]
        case "AXParent": return node.parent >= 0 ? AXUIElement(window, node.parent) : AXUIElement(pid: window.pid)
        case "AXWindow": return AXUIElement(window, 0)
        case "AXLoaded": return AXRoles.isPage(node.role) ? NSNumber(value: !node.states.contains(.busy)) : nil
        case "AXSelectedText":
            guard AXRoles.isField(node), node.role != AXRoles.password else { return nil }
            return A11y.selectedText(bus: node.bus, path: node.path) ?? ""
        default: return nil
        }
    }
}

public func AXUIElementCreateSystemWide() -> AXUIElement { AXUIElement(.everything) }
public func AXUIElementCreateApplication(_ pid: pid_t) -> AXUIElement { AXUIElement(pid: pid) }
@discardableResult
public func AXUIElementSetMessagingTimeout(_ element: AXUIElement, _ seconds: Float) -> AXError { .success }

/// No permission guards the accessibility bus. What can be missing is the bus.
public func AXIsProcessTrusted() -> Bool { Hyprland.isRunning }

public func AXUIElementGetPid(_ element: AXUIElement, _ pid: UnsafeMutablePointer<pid_t>) -> AXError {
    pid.pointee = element.pid
    return element.pid > 0 ? .success : .invalidUIElement
}

@discardableResult
public func AXUIElementCopyAttributeValue(
    _ element: AXUIElement, _ attribute: CFString, _ value: UnsafeMutablePointer<CFTypeRef?>
) -> AXError {
    value.pointee = element.attribute(attribute)
    return value.pointee == nil ? .noValue : .success
}

public struct AXCopyMultipleAttributeOptions: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public init() { rawValue = 0 }
}

/// Missing ones are null, so that values and names stay side by side.
public func AXUIElementCopyMultipleAttributeValues(
    _ element: AXUIElement, _ attributes: CFArray, _ options: AXCopyMultipleAttributeOptions,
    _ values: UnsafeMutablePointer<CFArray?>
) -> AXError {
    values.pointee = attributes.map { ($0 as? String).flatMap(element.attribute) ?? NSNull() }
    return .success
}

public func AXUIElementCopyActionNames(_ element: AXUIElement, _ names: UnsafeMutablePointer<CFArray?>) -> AXError {
    guard let node = element.node else { return .invalidUIElement }
    names.pointee = AXRoles.canPress(node) ? [kAXPressAction] : []
    return .success
}

public func AXUIElementPerformAction(_ element: AXUIElement, _ action: CFString) -> AXError {
    if action == kAXScrollToVisibleAction, let node = element.node {
        return A11y.scrollTo(bus: node.bus, path: node.path) ? .success : .cannotComplete
    }
    guard action == kAXPressAction, let node = element.node, AXRoles.canPress(node) else { return .actionUnsupported }
    return A11y.press(bus: node.bus, path: node.path) ? .success : .cannotComplete
}

/// Where an element is now, read again: a page has just been scrolled.
public func AXUIElementCurrentFrame(_ element: AXUIElement) -> CGRect? {
    guard let window = Applications.window(pid: element.pid, fresh: true),
        let index = window.nodes.indices.first(where: { AXUIElement(window, $0) == element }),
        window.nodes[index].states.contains(.showing)
    else { return nil }
    return window.frame(index)
}

/// Only the focus can be set. Text goes in through the keyboard: a web page
/// that keeps its own copy of a field never hears of text put in any other way.
@discardableResult
public func AXUIElementSetAttributeValue(_ element: AXUIElement, _ attribute: CFString, _ value: CFTypeRef) -> AXError {
    guard let node = element.node else { return .invalidUIElement }
    switch attribute {
    case kAXFocusedAttribute: return A11y.focus(bus: node.bus, path: node.path) ? .success : .cannotComplete
    default: return .attributeUnsupported
    }
}

/// What is at a point of the screen, whichever application it belongs to.
public func AXUIElementCopyElementAtPosition(
    _ element: AXUIElement, _ x: Float, _ y: Float, _ hit: UnsafeMutablePointer<AXUIElement?>
) -> AXError {
    let point = CGPoint(x: Double(x), y: Double(y))
    let wanted = element.pid
    let windows = Hyprland.visibleWindows()
    let front = (windows.filter(\.floating) + windows.filter { !$0.floating }).first { $0.frame.contains(point) }
    guard let front, wanted == 0 || front.pid == wanted, let window = Applications.window(pid: front.pid),
        let index = window.hit(point)
    else { return .noValue }
    hit.pointee = AXUIElement(window, index)
    return .success
}
