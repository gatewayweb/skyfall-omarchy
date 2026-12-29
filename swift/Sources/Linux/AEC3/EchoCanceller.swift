// ---------------------------------------------------------------------------
// AEC3 on Linux: no echo is taken out
//
// The Mac app removes what its own speakers play from the microphone. The
// package it uses for that is made for Apple's Accelerate, and PipeWire has an
// echo canceller of its own (module-echo-cancel) for whoever needs one. This
// hands the sound on unchanged.
// ---------------------------------------------------------------------------

public final class EchoCanceller {
    public static let blockLength = 64
    /// The results come one block late, as those of the real one.
    private var before = [Float](repeating: 0, count: blockLength)

    public init(roomBlocks: Int) {}

    public func process(microphone: [Float], played: [Float], subtracted: inout [Float], turnedDown: inout [Float]) {
        subtracted = before
        turnedDown = before
        before = microphone
    }
}
