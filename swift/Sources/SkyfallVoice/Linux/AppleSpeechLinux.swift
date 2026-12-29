#if os(Linux)
/// The recognizer that is part of macOS. The name stays so that the code that
/// chooses between recognizers is the same; choosing this one fails.
public final class AppleSpeechEngine: @unchecked Sendable {
    public enum Activity: Sendable { case speech, nonSpeech }
    public struct Result: Sendable { public var text: String, isFinal: Bool }

    public static let maxHints = 0
    public let voiceActivity = AsyncThrowingStream<Activity, any Error> { $0.finish() }
    public let results = AsyncThrowingStream<Result, any Error> { $0.finish() }

    public init(language: String?, hints: [String]) {}
    public func updateScreenHints(_ terms: [String]) {}
    public func start() async throws { throw SkyfallVoiceError("Apple's speech recognition is only on a Mac") }
    public func analyze(samples: [Float]) {}
    public func stop() {}
}
#endif
