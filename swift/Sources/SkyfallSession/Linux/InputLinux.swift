#if os(Linux)
import AppKit
import CoreGraphics
import Foundation
import LinuxDesktop
import SkyfallCore

// ---------------------------------------------------------------------------
// Input on Linux: keys through Hyprland, text through a virtual keyboard, the
// pointer through Hyprland and a virtual one
//
// Requests and shortcuts keep the Mac's names all the way down to here. Only
// what is sent differs: Command is Ctrl, or Ctrl+Shift in a terminal, where
// Ctrl+C alone would interrupt what runs; Option is Alt.
// ---------------------------------------------------------------------------

public final class CGEventPoster: InputPosting, @unchecked Sendable {
    public init() {}

    /// The modifiers that are really pressed for `combo`.
    static func modifiers(_ combo: KeyCombo, inTerminal: Bool) -> [String] {
        var held = Set<String>()
        if combo.modifiers.contains("command") {
            held.insert("ctrl")
            if inTerminal { held.insert("shift") }
        }
        if combo.modifiers.contains("control") { held.insert("ctrl") }
        if combo.modifiers.contains("option") { held.insert("alt") }
        if combo.modifiers.contains("shift") { held.insert("shift") }
        if combo.key.count == 1, combo.key != combo.key.lowercased() { held.insert("shift") }
        return ["ctrl", "alt", "shift"].filter(held.contains)
    }

    public func keyDown(_ combo: KeyCombo) {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if closesWindow(combo, bundleId: front) {
            InputWatch.shared.posting { _ = Hyprland.closeActiveWindow() }
            return
        }
        let inTerminal = isTerminalApp(nil, bundleId: front)
        InputWatch.shared.posting { _ = Keyboard.press(combo.key, modifiers: Self.modifiers(combo, inTerminal: inTerminal)) }
    }

    /// Already let go: no key stays down between two steps, so none can get stuck.
    public func keyUp(_ combo: KeyCombo) {}

    /// What the last text still lacks: the person took over in the middle.
    private(set) var untyped = ""

    public func postText(_ text: String) {
        guard !text.isEmpty else { return }
        InputWatch.shared.typing { untyped = Keyboard.type(text) }
    }

    private func move(to point: CGPoint) {
        Hyprland.moveCursor(to: point)
        // Between two monitors of different heights it is held at the edge.
        InputWatch.shared.moved(to: Hyprland.cursor() ?? point)
        // Without it a page may not see that the pointer came.
        VirtualPointer.nudge()
    }

    public func mouseMove(to point: CGPoint) { InputWatch.shared.posting { move(to: point) } }
    public func mouseDrag(to point: CGPoint) { InputWatch.shared.posting { move(to: point) } }

    public func mouseDown(at point: CGPoint) {
        InputWatch.shared.posting { VirtualPointer.button(down: true) }
    }

    public func mouseUp(at point: CGPoint) {
        InputWatch.shared.posting { VirtualPointer.button(down: false) }
    }

    /// About half a window for each unit, as on the Mac.
    public func scroll(direction: Direction, amount: Int, at point: CGPoint?) {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var height = mainDisplayGeometry().height
        if let front, let window = frontWindowFrame(pid: front) { height = window.height }
        let notches = max(1, Int((height * 0.5 / Self.notchHeight).rounded())) * max(1, abs(amount))
        InputWatch.shared.posting {
            if let point { move(to: point) }
            // One by one: some applications count events and not how far they go.
            for _ in 0..<min(notches, 200) {
                VirtualPointer.scroll(horizontal: false, notches: direction == .up ? -1 : 1)
                Thread.sleep(forTimeInterval: 0.004)
            }
        }
    }

    /// What browsers and toolkits move for one notch, more or less.
    private static let notchHeight = 60.0
}

extension LiveInputController {
    static func pointerPlace() -> CGPoint? { Hyprland.cursor() }
}

/// Tells a hand on the keyboard from the compositor's own signs of life. It
/// reports a use also when a page puts the cursor into a field, but then once.
/// A key or a button reports twice, as it goes down and as it comes up.
struct HandSigns {
    static let withinMs = 800.0
    private var lastMs: Double?

    /// Whether this sign and the one before it can only be a hand.
    mutating func isHand(atMs now: Double) -> Bool {
        defer { lastMs = now }
        return lastMs.map { now - $0 < Self.withinMs } ?? false
    }

    mutating func forget() { lastMs = nil }
}

/// Notices that the person uses the mouse or the keyboard while Skyfall acts.
///
/// Wayland lets no program see the input of another. What can be known is
/// where the pointer is, and that something was used at all. Both also happen
/// when Skyfall itself posts input, so that is told apart by time and place.
final class InputWatch: @unchecked Sendable {
    static let shared = InputWatch()

    /// How long after input of its own the compositor may still report it.
    private static let echoMs = 160.0
    /// The key that sent the request is let go, and the hand leaves it.
    private static let startMs = 450.0
    private static let intervalMs = 30.0
    /// Shorter than a key is held, so that it reports going down and coming up.
    private static let quietMs = 30

    private let lock = NSCondition()
    private var handler: (@Sendable (TapEvent) -> Void)?
    private var isActing = false
    private var isRunning = false
    private var busy = 0
    private var isTyping = false
    private var ownUntilMs = 0.0
    private var place: CGPoint?
    private var signs = HandSigns()

    /// Run `post`, whose input is not the person's.
    func posting(_ post: () -> Void) {
        lock.withLock { busy += 1 }
        post()
        lock.withLock {
            busy -= 1
            ownUntilMs = max(ownUntilMs, LiveClock.nowMs() + Self.echoMs)
            signs.forget()
        }
    }

    /// A long text takes seconds. Keys in between cannot be told from
    /// Skyfall's own, but it leaves the pointer alone: when that moves, the
    /// person wants something else, and the rest is not typed.
    func typing(_ post: () -> Void) {
        let now = Hyprland.cursor()
        lock.withLock {
            isTyping = true
            place = now ?? place
        }
        posting(post)
        lock.withLock { isTyping = false }
    }

    func moved(to point: CGPoint) { lock.withLock { place = point } }

    /// A request runs, or none does. Nothing is watched in between.
    func setActing(_ acting: Bool) {
        lock.withLock {
            guard acting != isActing else { return }
            isActing = acting
            if acting {
                ownUntilMs = max(ownUntilMs, LiveClock.nowMs() + Self.startMs)
                place = nil
                signs.forget()
            }
            lock.broadcast()
        }
    }

    /// The person just answered in Skyfall's own panel: that is no takeover.
    func ignoreForAMoment() {
        lock.withLock {
            ownUntilMs = max(ownUntilMs, LiveClock.nowMs() + Self.startMs)
            place = nil
        }
    }

    func start(_ handler: @escaping @Sendable (TapEvent) -> Void) -> Bool {
        guard Hyprland.isRunning else { return false }
        let first = lock.withLock { () -> Bool in
            self.handler = handler
            defer { isRunning = true }
            return !isRunning
        }
        if first {
            A11y.onActing { [self] in posting {} }
            let thread = Thread { [self] in run() }
            thread.name = "skyfall-takeover"
            thread.start()
        }
        return true
    }

    func stop() {
        lock.withLock {
            handler = nil
            lock.broadcast()
        }
    }

    private func run() {
        while true {
            lock.lock()
            while !isActing || handler == nil { lock.wait() }
            lock.unlock()
            let hears = InputActivity.start(quietMs: Self.quietMs) { [self] in used() }
            while lock.withLock({ isActing && handler != nil }) {
                look()
                Thread.sleep(forTimeInterval: Self.intervalMs / 1000)
            }
            if hears { InputActivity.stop() }
        }
    }

    /// The pointer is somewhere Skyfall did not put it.
    private func look() {
        guard lock.withLock({ busy == 0 || isTyping }), let now = Hyprland.cursor() else { return }
        var from = CGPoint.zero
        let told = lock.withLock { () -> (@Sendable (TapEvent) -> Void)? in
            guard busy == 0 || isTyping else { return nil }
            guard let before = place, isTyping || LiveClock.nowMs() > ownUntilMs else {
                // Not known yet, or still settling where Skyfall put it.
                if place == nil { place = now }
                return nil
            }
            // A text is not broken off for a hand that only touches the mouse.
            guard hypot(now.x - before.x, now.y - before.y) >= (isTyping ? 25 : 2) else { return nil }
            place = now
            from = before
            return handler
        }
        guard let told else { return }
        // It counts how far the pointer went, so it is told both ends.
        told(TapEvent(type: .mouseMoved, location: from))
        told(TapEvent(type: .mouseMoved, location: now))
        if lock.withLock({ isTyping }) { Keyboard.stopTyping() }
    }

    /// Something was used: a key, a button or the wheel. Which one is not
    /// known. When it was the pointer that moved, `look` says so.
    private func used() {
        let (told, before) = lock.withLock { () -> ((@Sendable (TapEvent) -> Void)?, CGPoint?) in
            let now = LiveClock.nowMs()
            guard busy == 0, now > ownUntilMs, signs.isHand(atMs: now) else { return (nil, nil) }
            return (handler, place)
        }
        guard let told, let now = Hyprland.cursor() else { return }
        if let before, hypot(now.x - before.x, now.y - before.y) >= 1 { return }
        told(TapEvent(type: .keyDown, location: now))
    }
}

/// The name the shared code knows the Mac's event tap by.
public final class CGEventTapMonitor: EventTapInstalling, @unchecked Sendable {
    private let lock = NSLock()
    private var installed = false

    public init() {}

    public var isInstalled: Bool { lock.withLock { installed } }

    public func start(handler: @escaping @Sendable (TapEvent) -> Void) -> Bool {
        let started = InputWatch.shared.start(handler)
        lock.withLock { installed = started }
        return started
    }

    public func stop() {
        guard lock.withLock({ () -> Bool in
            defer { installed = false }
            return installed
        }) else { return }
        InputWatch.shared.stop()
    }

    deinit { stop() }
}

/// Keys are sent by name here, so their place on the keyboard does not matter.
/// The codes only tell held keys apart.
public final class KeyboardLayout: @unchecked Sendable {
    public static let shared = KeyboardLayout()
    public var currentLayoutID: String { "xkb" }
    public func keyCode(for char: String) -> UInt16? { KeyCodes.usKeyCode(for: char.lowercased()) ?? Self.code(char) }
    public func resolve(_ key: String) -> CGKeyCode? { key.count == 1 ? keyCode(for: key) : KeyCodes.namedKeyCode(for: key) }
    public func startObserving() {}
    public func refresh() {}

    /// Letters beyond the US keyboard, such as "ø".
    private static func code(_ char: String) -> UInt16? {
        char.unicodeScalars.first.map { 0x8000 | UInt16(truncatingIfNeeded: $0.value) }
    }
}
#endif
