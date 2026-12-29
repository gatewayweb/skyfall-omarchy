#if os(Linux)
/// Where a person changes what a message is about. The Mac app has a settings
/// window; here the panel holds the everyday settings and the file the rest.
enum Places {
    static let agents = "Skyfall's panel in the bar, under Settings"
    static let file = "~/.config/skyfall.plist"
}
#endif
