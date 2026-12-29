#if os(Linux)
import Foundation
import Glibc

/// What Skyfall saw and chose, for finding out why it did something. Off
/// unless SKYFALL_TRACE names a file; it then holds everything on the screen,
/// so it stays on this computer and readable by its owner alone.
public enum Trace {
    private static let file: FileHandle? = {
        guard let path = ProcessInfo.processInfo.environment["SKYFALL_TRACE"], !path.isEmpty else { return nil }
        let file = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        return file < 0 ? nil : FileHandle(fileDescriptor: file, closeOnDealloc: true)
    }()
    private static let lock = NSLock()

    public static var isOn: Bool { file != nil }

    public static func note(_ text: @autoclosure () -> String) {
        guard let file else { return }
        let line = "\(Date().timeIntervalSince1970) \(text())\n"
        lock.withLock { try? file.write(contentsOf: Data(line.utf8)) }
    }
}
#endif
