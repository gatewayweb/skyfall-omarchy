import Foundation
#if os(Linux)
import LinuxDesktop
#endif

// ---------------------------------------------------------------------------
// LinuxApps: what the applications of a Linux desktop are, by their ids
//
// An id is the name of a .desktop file or the class of a window. The lists of
// the Mac apps are with the rules that use them; these stand beside them, and
// not between them, so that a new version of Skyfall merges without conflicts.
// ---------------------------------------------------------------------------

package enum LinuxApps {
    private static let terminals: Set<String> = [
        "foot", "footclient", "foot-server", "alacritty", "kitty", "com.mitchellh.ghostty", "ghostty",
        "org.wezfurlong.wezterm", "wezterm", "org.gnome.terminal", "org.gnome.ptyxis", "org.gnome.console",
        "org.kde.konsole", "org.kde.yakuake", "xterm", "uxterm", "urxvt", "st", "st-256color", "xfce4-terminal",
        "terminator", "tilix", "com.gexperts.tilix", "guake", "tilda", "rio", "tabby", "dev.warp.warp", "contour",
        "com.raggesilver.blackbox", "omarchy-terminal", "qconsole",
    ]

    /// Omarchy opens its terminal programs in windows with classes of their own.
    private static let terminalPrefixes = ["org.omarchy.", "tui."]

    static func isTerminal(_ id: String?) -> Bool {
        guard let id = id?.lowercased(), !id.isEmpty else { return false }
        if terminals.contains(id) || terminalPrefixes.contains(where: id.hasPrefix) { return true }
        #if os(Linux)
        // Neovim, btop, lazygit: whatever says that it runs in a terminal.
        return DesktopApps.installed().contains { $0.isTerminal && $0.id.lowercased() == id }
        #else
        return false
        #endif
    }

    private static let editors: Set<String> = [
        "code", "code-oss", "code-url-handler", "codium", "vscodium", "cursor", "windsurf", "antigravity", "kiro",
        "dev.zed.zed", "dev.zed.zed-preview", "zed", "nvim", "neovide", "gvim", "emacs", "emacsclient",
        "sublime_text", "sublime-text", "org.gnome.builder", "org.kde.kate", "geany", "rstudio", "positron",
        "studio", "android-studio", "helix", "lapce", "t3code", "t3-code",
    ]

    static func isEditor(_ id: String?) -> Bool {
        guard let id = id?.lowercased() else { return false }
        return editors.contains(id) || id.hasPrefix("jetbrains-") || id.hasPrefix("org.gnu.emacs")
    }

    static func keepsSecrets(_ id: String) -> Bool {
        [
            "1password", "com.onepassword.onepassword", "bitwarden", "com.bitwarden.desktop", "keepassxc",
            "org.keepassxc.keepassxc", "org.keepass.keepass", "proton-pass", "proton pass", "me.proton.pass",
            "org.gnome.seahorse.application", "org.gnome.world.secrets", "org.kde.kwalletmanager",
            "enpass", "gcr-prompter", "gcr-viewer", "io.ente.auth", "com.belmoussaoui.authenticator",
        ].contains(id.lowercased())
    }

    /// True when the app in front is the one that `kind` stands for here: any
    /// browser for "Safari", the person's file manager for "Finder".
    static func isFront(_ kind: String, _ front: FrontAppInfo?) -> Bool {
        #if os(Linux)
        guard let id = front?.bundleId else { return false }
        if kind == BROWSER_APP { return isBrowser(id) || chosen(for: "browser") == id }
        return chosen(for: kind.lowercased()) == id
        #else
        return false
        #endif
    }

    static func isBrowser(_ id: String) -> Bool {
        let id = id.lowercased()
        return ["chromium", "google-chrome", "google-chrome-beta", "com.google.chrome", "firefox", "zen", "zen-browser",
                "librewolf", "vivaldi-stable", "opera", "ladybird", "org.gnome.epiphany", "helium", "qutebrowser"]
            .contains(id)
            || ["brave-", "org.mozilla.", "microsoft-edge", "com.brave.", "app.zen_browser", "org.ladybird."]
            .contains(where: id.hasPrefix)
    }

    /// The settings of the system.
    static func isSettings(_ id: String) -> Bool {
        [
            "org.gnome.settings", "gnome-control-center", "systemsettings", "org.kde.systemsettings",
            "nm-connection-editor", "blueman-manager", "system-config-printer", "limine-snapper-restore",
            "org.gnome.diskutility", "gparted", "com.github.tchx84.flatseal", "hyprpolkitagent",
        ].contains(id.lowercased())
    }

    private static let fileManagers: Set<String> = [
        "folio", "org.gnome.nautilus", "nautilus", "org.kde.dolphin", "thunar", "nemo", "pcmanfm", "pcmanfm-qt",
        "com.system76.cosmicfiles",
    ]

    /// Applications in which ⌘N, here Ctrl+N, is a new window.
    static func opensWindows(_ id: String) -> Bool { isTerminal(id) || fileManagers.contains(id.lowercased()) }

    /// Applications in which ⌘W, here Ctrl+W, closes a tab. Elsewhere it can be
    /// anything: it deletes a word in a terminal.
    static func closesTabs(_ id: String) -> Bool {
        let id = id.lowercased()
        return isBrowser(id) || isEditor(id) || fileManagers.contains(id)
            || ["com.microsoft.vscode", "obsidian", "org.gnome.papers", "org.gnome.evince"].contains(id)
    }

    #if os(Linux)
    // -- The person's own choice --------------------------------------------

    /// Entries that only start another application. Their windows are that
    /// one's, so they are never in front.
    static let launchers: Set<String> = [
        "omarchy-browser", "omarchy-terminal", "omarchy-launch-editor", "foot-server", "footclient",
    ]

    /// Words for a kind of application, with the names that Skyfall uses for
    /// the ones a Mac has, and the question that finds the person's.
    private static let kinds: [(words: Set<String>, ask: [String])] = [
        (["finder", "files", "file manager", "file browser", "my files"], ["xdg-mime", "query", "default", "inode/directory"]),
        (["mail", "email", "e-mail"], ["xdg-mime", "query", "default", "x-scheme-handler/mailto"]),
        (["terminal", "console", "shell"], ["xdg-terminal-exec", "--print-id"]),
        (["safari", "browser", "web browser", "default browser"], []),
        (["calendar"], ["xdg-mime", "query", "default", "text/calendar"]),
        (["text editor", "editor", "code editor"], ["omarchy-default-editor"]),
        (["image viewer", "photo viewer"], ["xdg-mime", "query", "default", "image/png"]),
        (["video player", "media player"], ["xdg-mime", "query", "default", "video/mp4"]),
        (["pdf viewer", "pdf reader", "document viewer"], ["xdg-mime", "query", "default", "application/pdf"]),
    ]

    /// What Omarchy keeps in its menu, where a Mac has an application for it.
    private static let places: [(words: Set<String>, name: String, route: String)] = [
        (["settings", "system settings", "system preferences", "preferences", "omarchy settings", "setup"], "Settings", "setup"),
        (["omarchy menu", "main menu"], "Omarchy menu", "root"),
        (["theme", "themes", "theme picker"], "Themes", "appearance.theme"),
        (["wallpaper", "wallpapers", "background", "backgrounds"], "Backgrounds", "appearance.background"),
    ]

    /// The name under which an order of the desktop goes through the rules for
    /// "open": no application is called that.
    static func orderName(in request: String) -> String? {
        DesktopOrder.find(request).map { $0.link }
    }

    /// True for what `place` gives, which is not an application.
    package static func isDesktop(_ bundleId: String?) -> Bool {
        bundleId.map {
            $0.hasPrefix("omarchy.do.") || $0.hasPrefix("omarchy.menu.") || $0.hasPrefix("omarchy.install.")
        } ?? false
    }

    static func place(for word: String) -> AppRef? {
        if word.hasPrefix(DesktopOrder.scheme + ":") {
            return DesktopOrder.named(word).map { AppRef(bundleId: "omarchy.do.\($0.key)", name: $0.name, url: $0.link) }
        }
        return places.first { $0.words.contains(word) }.map {
            AppRef(bundleId: "omarchy.menu.\($0.route)", name: $0.name, url: DesktopApps.menuScheme + ":" + $0.route)
        }
    }

    private final class Answers: @unchecked Sendable {
        let lock = NSLock()
        var known: [Int: (id: String?, at: Date)] = [:]
    }
    private static let answers = Answers()

    /// The id of the application the person chose for what `word` names.
    static func chosen(for word: String) -> String? {
        guard let kind = kinds.firstIndex(where: { $0.words.contains(word) }) else { return nil }
        answers.lock.lock()
        defer { answers.lock.unlock() }
        if let answer = answers.known[kind], Date().timeIntervalSince(answer.at) < 60 { return answer.id }
        let id: String?
        if kinds[kind].ask.isEmpty {
            id = DesktopApps.defaultBrowser()
        } else {
            let answer = HostCommand.run(kinds[kind].ask, timeoutMs: 1500)
            id = answer.flatMap(DesktopApps.id(in:)) ?? answer.flatMap(DesktopApps.id(command:))
        }
        answers.known[kind] = (id, Date())
        return id
    }
    #endif

    /// True for a synthetic install order that really installs something:
    /// a catalog installer or a package. Pickers and install-menu pages are
    /// navigation, not installs, and stay reversible.
    package static func isInstallOrder(_ bundleId: String?) -> Bool {
        guard let id = bundleId?.lowercased() else { return false }
        return id.hasPrefix("omarchy.install.curated.") || id.hasPrefix("omarchy.install.pkg.")
    }
}

/// True when the keys mean "close this window": ⌘Q, and ⌘W in an application
/// without tabs. Hyprland does that here, whatever the application's keys are.
package func closesWindow(_ combo: KeyCombo, bundleId: String?) -> Bool {
    guard combo.modifiers == ["command"] else { return false }
    return combo.key == "q" || combo.key == "w" && !LinuxApps.closesTabs(bundleId ?? "")
}
