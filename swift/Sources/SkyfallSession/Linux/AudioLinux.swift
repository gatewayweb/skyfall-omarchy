#if os(Linux)
import Foundation
import LinuxDesktop
import SkyfallVoice

// ---------------------------------------------------------------------------
// The microphone on Linux: PipeWire's own recorder, which already gives 16 kHz
// mono and follows the default input when it changes
// ---------------------------------------------------------------------------

public struct AudioInput: Identifiable, Equatable, Sendable {
    /// PipeWire's node name, which stays the same when a device comes back.
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public enum AudioInputs {
    /// Every connected device that records, by name.
    public static func available() -> [AudioInput] {
        guard let dump = HostCommand.data(["pw-dump"]),
            let objects = try? JSONSerialization.jsonObject(with: dump) as? [[String: Any]]
        else { return [] }
        return objects.compactMap { object in
            guard let info = object["info"] as? [String: Any], let props = info["props"] as? [String: Any],
                props["media.class"] as? String == "Audio/Source", let id = props["node.name"] as? String
            else { return nil }
            return AudioInput(id: id, name: props["node.description"] as? String ?? id)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// nil when the device is not connected.
    static func device(uid: String) -> AudioInput? { available().first { $0.id == uid } }
}

enum AudioOutputs {
    /// Whether it is headphones is not asked: a speaker is assumed.
    static func playAloud() -> Bool { true }
}

public enum MicError: Error {
    case noInputFormat
}

/// What the settings ask of the microphone.
struct MicChoice: Equatable {
    var deviceUID: String?
    var cancelsEcho: Bool

    enum Outcome { case listen, reopen, discard }

    /// What to do with a microphone that was opened with this choice, now that
    /// it runs: the person may have changed something meanwhile.
    func outcome(enabled: Bool, wanted: MicChoice) -> Outcome {
        guard enabled else { return .discard }
        return self == wanted ? .listen : .reopen
    }
}

extension MicChoice {
    init(_ settings: VoiceSettings) {
        self.init(deviceUID: settings.inputDevice, cancelsEcho: settings.cancelsEcho)
    }
}

final class MicSource: @unchecked Sendable {
    /// 16 kHz mono, plus the chunk's RMS level.
    var onChunk: ((CleanedSound, Double) -> Void)?
    /// Never called: no echo is taken out here.
    var onEchoCancellation: ((Bool) -> Void)?

    private let deviceUID: String?
    private var process: Process?

    init(deviceUID: String? = nil, cancelsEcho: Bool = false) { self.deviceUID = deviceUID }

    func start() throws {
        var arguments = ["pw-record", "--rate", "16000", "--channels", "1", "--format", "f32", "--latency", "20ms"]
        if let deviceUID, AudioInputs.available().contains(where: { $0.id == deviceUID }) {
            arguments += ["--target", deviceUID]
        }
        guard let process = HostCommand.process(arguments + ["-"]) else { throw MicError.noInputFormat }
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        self.process = process
        let thread = Thread { [weak self] in
            // 20 ms at a time, as the voice pipeline expects it.
            let size = 320 * MemoryLayout<Float>.size
            var pending = Data()
            while let more = UnixSocket.readSome(output.fileHandleForReading.fileDescriptor) {
                pending.append(more)
                while pending.count >= size {
                    let samples = pending.prefix(size).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                    pending = Data(pending.dropFirst(size))
                    let power = samples.reduce(0) { $0 + Double($1 * $1) } / Double(samples.count)
                    guard let self, let onChunk = self.onChunk else { return }
                    onChunk(CleanedSound(voice: samples, judged: samples), power.squareRoot())
                }
            }
        }
        thread.name = "skyfall-mic"
        thread.start()
    }

    func stop() {
        onChunk = nil
        process?.terminate()
        process = nil
    }

    deinit { process?.terminate() }
}
#endif
