#if os(Linux)
import AppKit
import CoreGraphics
import Foundation
import Synchronization
import LinuxDesktop

// ---------------------------------------------------------------------------
// Screen.swift for Linux: pictures by grim, their sizes by reading the header
// ---------------------------------------------------------------------------

/// Convert a model grounding point (0-1000 grid, y first) to screen points
/// local to the captured display. Add the display origin for global points.
public func gridToPoints(y: Int64, x: Int64, width: Double, height: Double) -> (x: Double, y: Double) {
    (Double(x) / 1000.0 * width, Double(y) / 1000.0 * height)
}

/// Main display size in points.
public func mainDisplayPoints() throws -> (Double, Double) {
    try displayPoints(mainDisplayGeometry())
}

/// Size of `display` in points.
public func displayPoints(_ display: DisplayGeometry) throws -> (Double, Double) {
    guard display.width > 0.0, display.height > 0.0 else { throw SkyfallError("Hyprland reported a zero-sized display") }
    return (display.width, display.height)
}

/// Pixel size of a JPEG or PNG file.
public func imagePixelSize(_ path: URL) throws -> (Double, Double) {
    guard let data = try? Data(contentsOf: path), let size = pixelSize(data) else {
        throw SkyfallError("no pixel size in \(path.path)")
    }
    return size
}

func pixelSize(_ data: Data) -> (Double, Double)? {
    let bytes = [UInt8](data)
    func number(_ at: Int, _ count: Int) -> Int {
        bytes[at..<at + count].reduce(0) { $0 << 8 | Int($1) }
    }
    if bytes.count > 24, bytes.starts(with: [0x89, 0x50, 0x4e, 0x47]) {
        return (Double(number(16, 4)), Double(number(20, 4)))
    }
    guard bytes.starts(with: [0xff, 0xd8]) else { return nil }
    var at = 2
    while at + 9 < bytes.count {
        guard bytes[at] == 0xff else { return nil }
        let marker = bytes[at + 1]
        // The start of a frame, in any coding; C4, C8 and CC are other tables.
        if (0xc0...0xcf).contains(marker), ![0xc4, 0xc8, 0xcc].contains(marker) {
            return (Double(number(at + 7, 2)), Double(number(at + 5, 2)))
        }
        at += marker == 0xff ? 1 : 2 + number(at + 2, 2)
    }
    return nil
}

private func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("skyfall-screen-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
    )
    return directory
}

/// The display at up to `maxWidth` pixels; nil when grim cannot take it. With
/// `area`, only that part of the display, in points from its top left.
func screenImage(
    _ display: DisplayGeometry, maxWidth: UInt32, area: CGRect? = nil, format: Capture.Format = .jpeg
) -> Data? {
    let part = area ?? CGRect(x: 0, y: 0, width: display.width, height: display.height)
    let scale = min(largestDisplayScale(), Double(maxWidth) / part.width)
    return Capture.image(part.offsetBy(dx: display.x, dy: display.y), scale: scale, format: format)
}

/// Capture the target display as JPEG, at most `maxWidth` pixels wide.
/// Returns the image path and the temporary directory keeping it alive.
/// `display` defaults to the screen that owns the front window.
public func captureJPEG(
    maxWidth: UInt32, tempDir: URL? = nil, display: DisplayGeometry? = nil
) throws -> (path: URL, dir: URL) {
    let directory = try tempDir ?? temporaryDirectory()
    let path = directory.appendingPathComponent("screen.jpg")
    let target = display ?? targetDisplay(pid: NSWorkspace.shared.frontmostApplication?.processIdentifier)
    guard let image = screenImage(target, maxWidth: maxWidth) else {
        throw SkyfallError("could not take a picture of the screen; is grim installed?")
    }
    try image.write(to: path)
    return (path, directory)
}

/// The front window of `pid` as a JPEG up to `maxWidth` pixels wide, without
/// the notifications and panels that lie over it.
public func windowPicture(pid: pid_t, maxWidth: Double = 1400) async -> Data? {
    guard let frame = frontWindowFrame(pid: pid), isUsableWindowFrame(frame) else { return nil }
    let scale = min(largestDisplayScale(), maxWidth / frame.width)
    let window = Hyprland.visibleWindows().first { $0.pid == pid && $0.frame.integral == frame.integral }
    return window.flatMap { Capture.window($0, scale: scale) } ?? Capture.image(frame, scale: scale, format: .jpeg)
}

// MARK: - Text on the screen

/// Every line of text on the image; empty when it cannot be read in time.
public func readScreenText(_ path: URL, limitMs: Int = 2500) -> [ScreenLine] {
    guard let data = try? Data(contentsOf: path) else { return [] }
    return textReader.run(limitMs: limitMs) { recognizeLines(data) } ?? []
}

/// Every line in one part of a display, `area` from 0 to 1, with frames on the
/// whole of it, read from a picture in full size. nil when it cannot be taken.
func readScreenText(on display: DisplayGeometry, area: CGRect, limitMs: Int = 2500) -> [ScreenLine]? {
    let part = area.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    guard !part.isEmpty, let image = screenImage(display, maxWidth: SCREEN_TEXT_MAX_WIDTH, area: CGRect(
        x: part.minX * display.width, y: part.minY * display.height,
        width: part.width * display.width, height: part.height * display.height
    ), format: .ppm) else { return nil }
    return textReader.run(limitMs: limitMs) { recognizeLines(image).map { placed($0, in: part) } }
}

private let textReader = ImpatientRunner()

/// The languages tesseract has data for, of those the person uses.
private let recognitionLanguages: String = {
    let installed = Set(HostCommand.run(["tesseract", "--list-langs"])?.split(separator: "\n").map(String.init) ?? [])
    let codes = ["en": "eng", "de": "deu", "fr": "fra", "es": "spa", "pl": "pol", "da": "dan", "it": "ita",
        "pt": "por", "nl": "nld", "sv": "swe", "ko": "kor", "ja": "jpn", "zh": "chi_sim", "ru": "rus", "uk": "ukr"]
    let wanted = (Locale.preferredLanguages.compactMap { codes[String($0.prefix(2))] } + ["eng"])
        .filter(installed.contains)
    var seen = Set<String>()
    return wanted.filter { seen.insert($0).inserted }.joined(separator: "+")
}()

private func recognizeLines(_ image: Data) -> [ScreenLine] {
    guard !recognitionLanguages.isEmpty else { return [] }
    // 11 looks for text anywhere rather than for columns of a page, but leaves
    // out light words on a dark button. 12 and 3 each find some of those. They
    // run side by side.
    let ways = ["11", "12", "3"]
    let found = Mutex<[Int: [ScreenLine]]>([:])
    DispatchQueue.concurrentPerform(iterations: ways.count) { way in
        let table = HostCommand.run(
            ["tesseract", "stdin", "stdout", "-l", recognitionLanguages, "--psm", ways[way], "tsv"], input: image
        )
        guard let lines = table.map(linesFromTable) else { return }
        found.withLock { $0[way] = lines }
    }
    let lines = found.withLock { found in ways.indices.reduce([]) { together($0, found[$1] ?? []) } }
    Trace.note("read on the screen: " + lines.map(\.text).joined(separator: " | "))
    return lines
}

/// Both readings of one picture: what only the second one has is added.
func together(_ first: [ScreenLine], _ second: [ScreenLine]) -> [ScreenLine] {
    first + second.filter { line in
        !first.contains { known in
            let shared = known.frame.intersection(line.frame)
            return !shared.isNull && shared.width * shared.height > 0.3 * min(
                known.frame.width * known.frame.height, line.frame.width * line.frame.height
            )
        }
    }
}

/// Tesseract gives a row for each word. Words of one line can be far apart, as
/// the labels of a toolbar are; a wide gap ends a line here.
func linesFromTable(_ table: String) -> [ScreenLine] {
    struct Word { var text: String, x: Double, y: Double, width: Double, height: Double, line: String }
    var page = (width: 0.0, height: 0.0)
    var words: [Word] = []
    for row in table.split(separator: "\n").dropFirst() {
        let fields = row.split(separator: "\t", omittingEmptySubsequences: false)
        guard fields.count >= 12, let x = Double(fields[6]), let y = Double(fields[7]),
            let width = Double(fields[8]), let height = Double(fields[9]), let sure = Double(fields[10])
        else { continue }
        if fields[0] == "1" { page = (width, height) }
        let text = fields[11].trimmingCharacters(in: .whitespaces)
        guard fields[0] == "5", sure >= 40, !text.isEmpty else { continue }
        words.append(Word(text: text, x: x, y: y, width: width, height: height, line: fields[2...4].joined(separator: ".")))
    }
    guard page.width > 0, page.height > 0 else { return [] }
    var lines: [ScreenLine] = []
    var last: Word?
    for word in words {
        let frame = CGRect(
            x: word.x / page.width, y: word.y / page.height,
            width: word.width / page.width, height: word.height / page.height
        )
        if let before = last, before.line == word.line,
            word.x - (before.x + before.width) < max(before.height, word.height) * 1.2 {
            lines[lines.count - 1].text += " " + word.text
            lines[lines.count - 1].frame = lines[lines.count - 1].frame.union(frame)
        } else {
            lines.append(ScreenLine(text: word.text, frame: frame))
        }
        last = word
    }
    return lines
}

// MARK: - The pointing bench

/// The screenshot as a capture would give it: a JPEG at most
/// `VISION_MAX_WIDTH` pixels wide.
func pictureAsCaptured(_ file: URL, in directory: URL) throws -> (path: URL, width: Double, height: Double) {
    let path = directory.appendingPathComponent("screen.jpg")
    guard HostCommand.run(["magick", file.path, "-resize", "\(VISION_MAX_WIDTH)x>", "-quality", "90", path.path]) != nil
    else { throw SkyfallError("could not scale \(file.lastPathComponent)") }
    let (width, height) = try imagePixelSize(path)
    return (path, width, height)
}
#endif
