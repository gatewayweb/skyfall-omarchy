import CLinuxDesktop
import Foundation

// ---------------------------------------------------------------------------
// The accessibility bus, for Swift
// ---------------------------------------------------------------------------

/// The bits of an AT-SPI state set Skyfall looks at.
public struct A11yStates: OptionSet, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    private static func bit(_ index: UInt64) -> A11yStates { A11yStates(rawValue: 1 << index) }

    public static let active = bit(1)
    public static let busy = bit(3)
    public static let checked = bit(4)
    public static let collapsed = bit(5)
    public static let editable = bit(7)
    public static let enabled = bit(8)
    public static let expanded = bit(10)
    public static let focused = bit(12)
    public static let iconified = bit(15)
    public static let modal = bit(16)
    public static let multiLine = bit(17)
    public static let pressed = bit(20)
    public static let selected = bit(23)
    public static let sensitive = bit(24)
    public static let showing = bit(25)
    public static let visible = bit(30)
    public static let checkable = bit(41)
}

/// One object of an application, as it was when its window was read.
public struct A11yNode: Sendable {
    public var parent: Int
    public var bus: String
    public var path: String
    public var role: UInt32
    public var states: A11yStates
    public var name: String
    public var description: String
    public var value: String?
    public var placeholder: String?
    /// Relative to the window.
    public var frame: CGRect?
    public var hasAction: Bool
    public var hasEditableText: Bool
}

public struct A11yApp: Sendable, Equatable {
    public var bus: String
    public var name: String
    public var pid: Int32
}

public enum A11y {
    public static let rootPath = "/org/a11y/atspi/accessible/root"

    /// Ask toolkits to describe their windows, for as long as this process
    /// runs. Some look at this only when they start, so the sooner the better.
    @discardableResult
    public static func hold() -> Bool { sf_a11y_hold() >= 0 }

    public static func apps() -> [A11yApp] {
        var buffer = [sf_app](repeating: sf_app(), count: 256)
        let count = sf_a11y_apps(&buffer, 256)
        guard count > 0 else { return [] }
        return buffer.prefix(Int(count)).map { app in
            A11yApp(bus: text(app.bus), name: text(app.name), pid: app.pid)
        }
    }

    private static func text<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// The subtree under an object, parents before their children. nil when
    /// the application does not answer.
    public static func tree(
        bus: String, path: String, maxNodes: Int = 3000, maxDepth: Int = 48, budgetMs: Int = 900, hidden: Bool = false
    ) -> (nodes: [A11yNode], isPartial: Bool)? {
        guard let tree = sf_a11y_tree(bus, path, Int32(maxNodes), Int32(maxDepth), Int32(budgetMs), hidden ? 1 : 0) else { return nil }
        defer { sf_a11y_tree_free(tree) }
        func string(_ pointer: UnsafePointer<CChar>?) -> String? { pointer.map { String(cString: $0) } }
        let nodes = (0..<Int(tree.pointee.count)).map { index -> A11yNode in
            let node = tree.pointee.nodes[index]
            return A11yNode(
                parent: Int(node.parent), bus: String(cString: node.bus), path: String(cString: node.path),
                role: node.role, states: A11yStates(rawValue: node.states), name: string(node.name) ?? "",
                description: string(node.description) ?? "", value: string(node.value),
                placeholder: string(node.placeholder),
                frame: node.has_frame == 0 ? nil : CGRect(
                    x: Double(node.x), y: Double(node.y), width: Double(node.width), height: Double(node.height)
                ),
                hasAction: node.has_action != 0, hasEditableText: node.has_editable_text != 0
            )
        }
        return (nodes, tree.pointee.truncated != 0)
    }

    public static func press(bus: String, path: String) -> Bool { acting { sf_a11y_do_action(bus, path, 0) } }
    public static func focus(bus: String, path: String) -> Bool { acting { sf_a11y_grab_focus(bus, path) } }
    public static func scrollTo(bus: String, path: String) -> Bool { acting { sf_a11y_scroll_to(bus, path) } }
    public static func setText(bus: String, path: String, _ text: String) -> Bool { acting { sf_a11y_set_text(bus, path, text) } }
    public static func select(bus: String, path: String, _ range: Range<Int>) -> Bool {
        acting { sf_a11y_select(bus, path, Int32(range.lowerBound), Int32(range.upperBound)) }
    }

    private final class Acting: @unchecked Sendable {
        let lock = NSLock()
        var handler: (@Sendable () -> Void)?
    }

    private static let actingListener = Acting()

    /// `handler` hears before and after each change made here. The compositor
    /// takes some for input: a field that gets the cursor is one.
    public static func onActing(_ handler: @escaping @Sendable () -> Void) {
        actingListener.lock.withLock { actingListener.handler = handler }
    }

    private static func acting(_ change: () -> Int32) -> Bool {
        let handler = actingListener.lock.withLock { actingListener.handler }
        handler?()
        defer { handler?() }
        return change() == 1
    }

    public static func text(bus: String, path: String, max: Int = 4000) -> String? {
        guard let text = sf_a11y_text(bus, path, Int32(max)) else { return nil }
        defer { free(text) }
        return String(cString: text)
    }

    public static func selectedText(bus: String, path: String) -> String? {
        guard let text = sf_a11y_selected_text(bus, path) else { return nil }
        defer { free(text) }
        return String(cString: text)
    }

    // MARK: Changes

    private final class Listener: @unchecked Sendable {
        let lock = NSLock()
        var handler: (@Sendable (_ bus: String, _ event: String, _ detail: String) -> Void)?
    }

    private static let listener = Listener()

    /// Hear about every change applications report, on a thread of its own.
    /// While someone listens all applications report: `unwatch` when done.
    public static func watch(_ handler: @escaping @Sendable (_ bus: String, _ event: String, _ detail: String) -> Void) {
        listener.lock.lock()
        listener.handler = handler
        listener.lock.unlock()
        _ = sf_a11y_watch({ bus, member, detail, _ in
            guard let bus, let member else { return }
            A11y.listener.lock.lock()
            let handler = A11y.listener.handler
            A11y.listener.lock.unlock()
            handler?(String(cString: bus), String(cString: member), detail.map { String(cString: $0) } ?? "")
        }, nil)
    }

    public static func unwatch() { sf_a11y_unwatch() }
}

/// Buttons and the wheel.
public enum VirtualPointer {
    public static let leftButton: UInt32 = 0x110

    @discardableResult public static func open() -> Bool { sf_pointer_open() == 0 }
    @discardableResult public static func button(_ button: UInt32 = leftButton, down: Bool) -> Bool {
        sf_pointer_button(button, down ? 1 : 0) == 0
    }
    @discardableResult public static func scroll(horizontal: Bool, notches: Int) -> Bool {
        sf_pointer_scroll(horizontal ? 1 : 0, Int32(notches)) == 0
    }
    @discardableResult public static func nudge() -> Bool { sf_pointer_nudge() == 0 }
}

/// Whether the mouse or the keyboard is used, by anyone.
public enum InputActivity {
    private final class Listener: @unchecked Sendable {
        let lock = NSLock()
        var handler: (@Sendable () -> Void)?
    }

    private static let listener = Listener()

    /// `handler` hears of the first input after `quietMs` without any. False
    /// when the compositor cannot tell.
    public static func start(quietMs: Int, _ handler: @escaping @Sendable () -> Void) -> Bool {
        listener.lock.withLock { listener.handler = handler }
        return sf_activity_start(UInt32(quietMs), { _ in
            InputActivity.listener.lock.withLock { InputActivity.listener.handler }?()
        }, nil) == 0
    }

    public static func stop() { sf_activity_stop() }
}

/// Keys and text, to whatever has the keyboard.
public enum Keyboard {
    /// The names of xkb for the ones whose name is not the character itself.
    private static let names: [String: String] = [
        "return": "Return", "escape": "Escape", "delete": "BackSpace", "space": "space", "tab": "Tab", "up": "Up",
        "down": "Down", "left": "Left", "right": "Right", " ": "space", "=": "equal", "-": "minus", "+": "plus",
        "[": "bracketleft", "]": "bracketright", "{": "braceleft", "}": "braceright", ";": "semicolon", ":": "colon",
        "'": "apostrophe", "\"": "quotedbl", ",": "comma", ".": "period", "/": "slash", "\\": "backslash", "|": "bar",
        "`": "grave", "~": "asciitilde", "_": "underscore", "?": "question", "<": "less", ">": "greater", "!": "exclam",
        "@": "at", "#": "numbersign", "$": "dollar", "%": "percent", "^": "asciicircum", "&": "ampersand",
        "*": "asterisk", "(": "parenleft", ")": "parenright",
    ]

    public static func name(_ key: String) -> String? {
        if let name = names[key.lowercased()] { return name }
        if key.count == 1 { return key.lowercased() }
        // F1 to F12, Home, Page_Up and the like are the same in xkb.
        return key.range(of: "^[A-Za-z][A-Za-z0-9_]*$", options: .regularExpression) != nil ? key : nil
    }

    /// Press and let go. `modifiers` are "ctrl", "shift" and "alt". Hyprland
    /// delivers it to the focused surface, past the person's own shortcuts.
    @discardableResult
    public static func press(_ key: String, modifiers: [String]) -> Bool {
        guard let name = name(key) else { return false }
        let mods = modifiers.map { $0.uppercased() }.joined(separator: " ")
        func state(_ state: String) -> Bool {
            Hyprland.dispatch("hl.dsp.send_key_state({ mods = \"\(mods)\", key = \"\(name)\", state = \"\(state)\" })")
        }
        if state("down") {
            Thread.sleep(forTimeInterval: 0.02)
            return state("up")
        }
        // A key the layout does not have: this brings a layout of its own.
        let bits: [String: UInt32] = ["shift": 1, "ctrl": 4, "alt": 8]
        return sf_keyboard_press(name, modifiers.reduce(0) { $0 | (bits[$1] ?? 0) }) == 0
    }

    private final class Interrupt: @unchecked Sendable {
        let flag = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        init() { flag.pointee = 0 }
    }

    private static let interrupt = Interrupt()

    /// The characters to type for `text`: whole ones where a script has them,
    /// and nothing that is a command to a terminal.
    static func characters(_ text: String) -> [UInt32] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .precomposedStringWithCanonicalMapping.unicodeScalars.map(\.value)
            .filter { $0 == 9 || $0 == 10 || ($0 >= 32 && !(127..<160).contains($0)) }
    }

    /// Any text in any script. Returns what was not typed: nothing, or what
    /// was left when `stopTyping` was called or the compositor refused.
    @discardableResult
    public static func type(_ text: String) -> String {
        let characters = characters(text)
        interrupt.flag.pointee = 0
        let typed = sf_keyboard_type(characters, Int32(characters.count), interrupt.flag)
        var rest = String.UnicodeScalarView()
        rest.append(contentsOf: characters.dropFirst(max(0, Int(typed))).compactMap(UnicodeScalar.init))
        return String(rest)
    }

    /// Stop typing at once, in the middle of a text.
    public static func stopTyping() { interrupt.flag.pointee = 1 }
}
