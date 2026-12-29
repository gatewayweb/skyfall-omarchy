import Foundation

/// What the desktop itself does when it is asked, without a window to click in:
/// workspaces, sound, brightness, the panels of Omarchy's bar. The orders are a
/// fixed list. Nothing that a person or a model writes becomes a command.
///
/// The words follow Omarchy's manual and its list of hotkeys.
public struct DesktopOrder: Equatable, Sendable {
    /// What Skyfall says that it opens or does: "Workspace 3".
    public let name: String
    /// "workspace.3", "panel.omarchy.network": the part after the scheme.
    public let key: String

    public static let scheme = "omarchy-do"
    public var link: String { DesktopOrder.scheme + ":" + key }

    // MARK: The bar

    /// The panels that hang off the bar. A plugin may not see the other icons
    /// there, and need not: Omarchy opens each panel by its id.
    private static let panels: [(words: Set<String>, name: String, id: String)] = [
        (["wifi", "wi-fi", "wi fi", "network", "internet", "networks"], "Network panel", "omarchy.network"),
        (["bluetooth"], "Bluetooth panel", "omarchy.bluetooth"),
        (["audio", "sound", "volume", "speaker"], "Audio panel", "omarchy.audio"),
        (["display", "monitor", "screen", "brightness"], "Display panel", "omarchy.monitor"),
        (["power", "battery"], "Power panel", "omarchy.power"),
        (["clock", "calendar", "time", "date"], "Calendar panel", "omarchy.clock"),
        (["world clock", "elsewhen"], "World clock", "omarchy.elsewhen"),
        (["weather", "forecast"], "Weather panel", "omarchy.weather"),
        (["tailscale", "vpn"], "Tailscale panel", "omarchy.tailscale"),
        (["agents", "agent"], "Agents panel", "omarchy.agents"),
        (["clipboard", "clipboard history", "clipboard manager"], "Clipboard", "omarchy.clipboard"),
        (["emoji", "emojis", "emoji picker"], "Emojis", "omarchy.emojis"),
    ]

    /// Names that need no "panel" after them. "Calendar" alone is the person's
    /// calendar, and "screen" and "power" are words of other requests.
    private static let clearAlone: Set<String> = [
        "wifi", "wi-fi", "wi fi", "bluetooth", "world clock", "clipboard history", "clipboard manager", "emoji picker",
    ]

    private static func panel(_ word: String) -> DesktopOrder? {
        panels.first { $0.words.contains(word) }.map { DesktopOrder(name: $0.name, key: "panel." + $0.id) }
    }

    // MARK: Everything else

    private static let orders: [(words: Set<String>, name: String, key: String)] = [
        (["volume up", "turn up the volume", "turn the volume up", "louder", "raise the volume", "increase the volume",
          "turn it up"], "Volume up", "volume.raise"),
        (["volume down", "turn down the volume", "turn the volume down", "quieter", "lower the volume",
          "decrease the volume", "turn it down"], "Volume down", "volume.lower"),
        (["mute", "unmute", "mute the sound", "unmute the sound", "mute the volume", "mute audio", "mute the audio"],
         "Mute", "volume.mute-toggle"),
        (["brightness up", "turn up the brightness", "turn the brightness up", "brighter", "increase the brightness",
          "raise the brightness", "make the screen brighter"], "Brightness up", "brightness.+5%"),
        (["brightness down", "turn down the brightness", "turn the brightness down", "dimmer", "decrease the brightness",
          "lower the brightness", "dim the screen", "make the screen darker"], "Brightness down", "brightness.5%-"),
        (["next track", "next song", "skip this song", "skip the song", "skip this track"], "Next track", "media.next"),
        (["previous track", "previous song", "last song"], "Previous track", "media.previous"),
        (["play the music", "pause the music", "pause music", "play music", "pause the song", "resume the music"],
         "Play or pause", "media.playPause"),
        (["take a screenshot", "take screenshot", "screenshot"], "Screenshot", "run.screenshot"),
        (["lock the screen", "lock screen", "lock my screen", "lock the computer", "lock my computer", "lock system",
          "lock the laptop"], "Lock screen", "run.lock"),
        (["turn on night light", "turn on the night light", "night light on", "enable night light"],
         "Night light", "nightlight.on"),
        (["turn off night light", "turn off the night light", "night light off", "disable night light"],
         "Night light off", "nightlight.off"),
        (["turn on do not disturb", "do not disturb", "do not disturb on", "enable do not disturb",
          "silence notifications", "mute notifications"], "Do not disturb", "dnd.on"),
        (["turn off do not disturb", "do not disturb off", "disable do not disturb", "unsilence notifications",
          "unmute notifications"], "Do not disturb off", "dnd.off"),
        (["stay awake", "keep the computer awake", "keep my computer awake", "keep the laptop awake",
          "keep my laptop awake"], "Stay awake", "idle.stay-awake"),
        (["allow idle", "let the computer sleep", "stop staying awake", "turn off stay awake"], "Idle lock", "idle.allow-idle"),
        (["next workspace", "go to the next workspace", "switch to the next workspace"], "Next workspace", "workspace.next"),
        (["previous workspace", "go to the previous workspace", "switch to the previous workspace"],
         "Previous workspace", "workspace.previous"),
        (["former workspace", "last workspace", "go back to the last workspace"], "Former workspace", "workspace.former"),
        (["full screen", "fullscreen", "go full screen", "make this full screen", "make it full screen",
          "toggle full screen", "exit full screen", "leave full screen", "make this window full screen"],
         "Full screen", "window.fullscreen"),
        (["full width", "make this full width", "maximize", "maximize this window", "maximize the window"],
         "Full width", "window.maximized"),
        (["float this window", "tile this window", "float the window", "tile the window", "toggle floating"],
         "Window floating or tiled", "window.float"),
    ]

    private static let numbers = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
    ]

    private static func groups(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: "^(?:" + pattern + ")$"),
            let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }

    /// What a whole request, in lower case, asks of the desktop. nil when it is
    /// about something else, or about more than this.
    public static func find(_ request: String) -> DesktopOrder? {
        let request = request.trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
        if let order = orders.first(where: { $0.words.contains(request) }) {
            return DesktopOrder(name: order.name, key: order.key)
        }
        let number = "(10|[1-9]|" + numbers.keys.sorted().joined(separator: "|") + ")"
        func slot(_ word: String) -> Int? { Int(word) ?? numbers[word] }
        if let found = groups("(?:(?:go|switch|move|jump|change) to |open |show )?(?:the )?workspace " + number, request),
            let slot = slot(found[0]) {
            return DesktopOrder(name: "Workspace \(slot)", key: "workspace.\(slot)")
        }
        if let found = groups(
            "(?:move|send|put) (?:this|the|it|this window|the window|this app|the app)(?: over)? (?:to|on|onto) (?:the )?workspace "
                + number, request),
            let slot = slot(found[0]) {
            return DesktopOrder(name: "Window to workspace \(slot)", key: "window-to.\(slot)")
        }
        // Outside the bar an icon with such a name belongs to the application.
        let verb = "(?:click|press|tap|open|show|hit|select)(?: on)?(?: me)?(?: the| my)? "
        let kind = "(?: icon| button| widget| panel| menu| indicator| symbol)?"
        let bar = " (?:in|on|from|at|of) (?:the |my )?(?:top |omarchy |status |menu |system )?(?:bar|top of the screen)"
        if let found = groups(verb + "(.+?)" + kind + bar, request) { return panel(found[0]) }
        if let found = groups(verb + "(.+) panel", request) { return panel(found[0]) }
        if let found = groups("(?:open|show)(?: me)?(?: the| my)? (.+)", request), clearAlone.contains(found[0]) {
            return panel(found[0])
        }
        return nil
    }

    /// The order that has this link; nil for a link that `find` never made.
    public static func named(_ link: String) -> DesktopOrder? {
        guard link.hasPrefix(scheme + ":") else { return nil }
        let key = String(link.dropFirst(scheme.count + 1))
        if let order = orders.first(where: { $0.key == key }) { return DesktopOrder(name: order.name, key: key) }
        if let panel = panels.first(where: { "panel." + $0.id == key }) { return DesktopOrder(name: panel.name, key: key) }
        for (start, name) in [("workspace.", "Workspace "), ("window-to.", "Window to workspace ")] {
            guard key.hasPrefix(start), let slot = Int(key.dropFirst(start.count)), (1...10).contains(slot) else { continue }
            return DesktopOrder(name: name + String(slot), key: key)
        }
        return nil
    }

    // MARK: Doing it

    /// False when it can't be done here, like a panel that is not on the bar.
    public static func run(_ key: String) -> Bool {
        guard let dot = key.firstIndex(of: ".") else { return false }
        let group = key[..<dot], what = String(key[key.index(after: dot)...])
        switch group {
        case "panel":
            guard panels.contains(where: { $0.id == what }) else { return false }
            return shell("shell", "summon", what, "{}") == "ok"
        case "volume": return HostCommand.start(["omarchy-audio-output-volume", what])
        case "brightness": return HostCommand.start(["omarchy-brightness-display", what])
        case "media": return shell("media", what) != nil
        case "run":
            // The picture that a person takes, with the choice of what is on it.
            let programs = ["screenshot": "omarchy-capture-screenshot", "lock": "omarchy-system-lock"]
            return programs[what].map { HostCommand.start([$0]) } ?? false
        case "nightlight":
            let answer = HostCommand.run(["omarchy-toggle-nightlight", "--status"], timeoutMs: 2000) ?? ""
            let isOn = answer.contains("\"enabled\":true")
            return isOn == (what == "on") || HostCommand.start(["omarchy-toggle-nightlight"])
        case "dnd":
            guard let answer = shell("notifications", "isDnd") else { return false }
            return answer == what || HostCommand.start(["omarchy-toggle-notification-silencing"])
        case "idle": return HostCommand.start(["omarchy-toggle-idle", what])
        case "workspace":
            let special = ["next": "m+1", "previous": "m-1", "former": "previous_per_monitor"]
            if let place = special[what] { return Hyprland.dispatch("hl.dsp.focus({ workspace = \"\(place)\" })") }
            guard let slot = Int(what) else { return false }
            // Every monitor has ten workspaces of its own in Omarchy.
            return Hyprland.dispatch("o.workspaces.focus(\(slot))")
                || Hyprland.dispatch("hl.dsp.focus({ workspace = \(slot) })", old: "workspace \(slot)")
        case "window-to":
            guard let slot = Int(what) else { return false }
            return Hyprland.dispatch("o.workspaces.move_window(\(slot))")
                || Hyprland.dispatch("hl.dsp.window.move({ workspace = \(slot) })", old: "movetoworkspace \(slot)")
        case "window":
            if what == "float" { return Hyprland.dispatch("hl.dsp.window.float({ action = \"toggle\" })", old: "togglefloating") }
            guard ["fullscreen", "maximized"].contains(what) else { return false }
            return Hyprland.dispatch(
                "hl.dsp.window.fullscreen({ mode = \"\(what)\" })", old: "fullscreen \(what == "fullscreen" ? 0 : 1)")
        default: return false
        }
    }

    private static func shell(_ arguments: String...) -> String? {
        HostCommand.run(["omarchy-shell"] + arguments, timeoutMs: 2000)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
