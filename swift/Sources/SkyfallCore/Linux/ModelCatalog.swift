#if os(Linux)
import Foundation

// ---------------------------------------------------------------------------
// The models Skyfall can run here, and which one is chosen
//
// One model does everything by default: it picks the control, checks the pick,
// writes answers and points at the screen. Pointing can go to another model,
// trained for nothing else.
// ---------------------------------------------------------------------------

/// How a family of models wants to be asked where something is, and answers.
public enum PointingStyle: String, Codable, Sendable {
    /// A box as Google's models draw it, y before x.
    case gemma
    /// A JSON object with x and y.
    case holo
    /// A coordinate [x, y].
    case qwen
}

/// The marks around the turns of a conversation.
public enum TurnFormat: String, Codable, Sendable {
    case gemma, chatml
    /// The same, for a model that thinks unless it is told that it has.
    case chatmlThinking
}

public struct ModelFile: Codable, Equatable, Sendable {
    public var name: String
    public var url: String
    public var sha256: String
    public var bytes: Int64
}

public struct ModelOption: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// What it is good for, in a few words.
    public var note: String
    public var license: String
    public var weights: ModelFile
    /// The part that sees. Without it a model only reads.
    public var eyes: ModelFile?
    /// A small change to the weights, trained for one job; only used when there.
    public var adapter: ModelFile?
    public var turns: TurnFormat
    public var pointing: PointingStyle
    /// Tokens for one picture. More of them make small controls visible, and
    /// every look at the screen slower.
    public var imageTokens: Int?
    public var canPlan = true
    /// How much doubt about an agent's step makes Skyfall ask the person, as
    /// `SECOND_OPINION_THRESHOLD`. Each model weighs a yes differently: this
    /// was set on the "dev" cases of `skyfall bench second-opinion`. One
    /// nobody measured gets upstream's, with which it asks about nearly all.
    public var asksFrom: Double?

    /// Everything that has to be in place, including a tuned adapter.
    public var files: [ModelFile] { [weights, eyes, adapter].compactMap { $0 } }
    public var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
    public func isInstalled(in root: URL) -> Bool {
        files.allSatisfy { file in
            let path = root.appendingPathComponent(file.name).resolvingSymlinksInPath().path
            return (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int64 == file.bytes
        }
    }
}

public enum ModelCatalog {
    private static func file(_ name: String, _ repository: String, _ path: String, _ sha256: String, _ bytes: Int64) -> ModelFile {
        let parts = repository.split(separator: "@")
        return ModelFile(
            name: name, url: "https://huggingface.co/\(parts[0])/resolve/\(parts[1])/\(path)", sha256: sha256, bytes: bytes
        )
    }

    private static let e2b = "google/gemma-4-E2B-it-qat-q4_0-gguf@675cff42a74c774d6cb76f76d8eacb49b48c9b93"
    private static let e4b = "google/gemma-4-E4B-it-qat-q4_0-gguf@4b4a2c1d584be7264f87aac328a1bc739ce81b6c"
    private static let holo4 = "mradermacher/Holo-3.1-4B-GGUF@72283b3ae666b79a6408dfa69d8b38643dac7fa8"
    private static let holo08 = "mradermacher/Holo-3.1-0.8B-GGUF@a78bdf3064781ab564fcc7e189bd49765809820b"
    private static let owl = "mradermacher/GUI-Owl-1.5-4B-Instruct-GGUF@f77e8a457158e773d9f3135ff0cac5811878d3b7"
    private static let mai = "mradermacher/MAI-UI-2B-GGUF@d5225b4924a14ac6d919fcf8c2673e7be6aef62c"

    public static let all: [ModelOption] = [
        ModelOption(
            id: "gemma-4-e2b", name: "Gemma 4 E2B", note: "The smallest that plans well", license: "Apache-2.0",
            weights: file("gemma-4-E2B-qat-q4_0.gguf", e2b, "gemma-4-E2B_q4_0-it.gguf",
                "fa401b55b07ee70a54c6dae3903c783a6e65064312529ea57175cb5f8dec6634", 3_349_516_256),
            eyes: file("gemma-4-E2B-mmproj.gguf", e2b, "gemma-4-E2B-it-mmproj.gguf",
                "021059cce659fe7f9170d5599761d7bbaf644b798dab9503aca30dc43e6beb14", 986_833_664),
            turns: .gemma, pointing: .gemma, imageTokens: 1120, asksFrom: -2.75
        ),
        ModelOption(
            id: "gemma-4-e4b", name: "Gemma 4 E4B", note: "Larger, slower, understands more", license: "Apache-2.0",
            weights: file("gemma-4-E4B-qat-q4_0.gguf", e4b, "gemma-4-E4B_q4_0-it.gguf",
                "676c35070db6dbe52f93e9c864ee0fba4eddea94b9c875d9cb10daff453fbaee", 5_154_941_280),
            eyes: file("gemma-4-E4B-mmproj.gguf", e4b, "gemma-4-E4B-it-mmproj.gguf",
                "7498a37cb619e55f2fcf87eb931f56e99389ed6d432e4c5c66110694c0d65578", 991_552_256),
            turns: .gemma, pointing: .gemma, imageTokens: 1120
        ),
        ModelOption(
            id: "holo-3.1-4b", name: "Holo 3.1 4B", note: "Trained to work computers; points well", license: "Apache-2.0",
            weights: file("Holo-3.1-4B.Q4_K_M.gguf", holo4, "Holo-3.1-4B.Q4_K_M.gguf",
                "cfdd26e8e9ee34de0c052ea68fb5c61dd8f34986fa3e1b631e2bab6ab1b44ac9", 3_066_386_464),
            eyes: file("Holo-3.1-4B.mmproj-f16.gguf", holo4, "Holo-3.1-4B.mmproj-f16.gguf",
                "4eca6e6633c5384c4f6e220e1076fd6b96c53bc75baf421c553a8d8ba9649f5f", 672_424_256),
            turns: .chatmlThinking, pointing: .holo
        ),
        ModelOption(
            id: "holo-3.1-0.8b", name: "Holo 3.1 0.8B", note: "Only points; small and quick", license: "Apache-2.0",
            weights: file("Holo-3.1-0.8B.Q8_0.gguf", holo08, "Holo-3.1-0.8B.Q8_0.gguf",
                "54b3f4e1c14338e30e2f1e5519013f1f482d414a1df20d53db665720a8494b5b", 1_082_016_800),
            eyes: file("Holo-3.1-0.8B.mmproj-f16.gguf", holo08, "Holo-3.1-0.8B.mmproj-f16.gguf",
                "e1df4bc8a7b5f560c22ecdd1d0f3ba78ade62fb37c965b4020b805df1a5231c7", 204_987_776),
            turns: .chatmlThinking, pointing: .holo, canPlan: false
        ),
        ModelOption(
            id: "gui-owl-1.5-4b", name: "GUI-Owl 1.5 4B", note: "Trained to work computers and phones", license: "MIT",
            weights: file("GUI-Owl-1.5-4B.Q4_K_M.gguf", owl, "GUI-Owl-1.5-4B-Instruct.Q4_K_M.gguf",
                "8e1793b69bb4064671ab6529b43f5b943850f73a9244ad139c16e93a44709232", 2_497_282_208),
            eyes: file("GUI-Owl-1.5-4B.mmproj-f16.gguf", owl, "GUI-Owl-1.5-4B-Instruct.mmproj-f16.gguf",
                "eabdc0291d460f2e68874f51044030a7da8fe956c2a6b86abd69fd701227c105", 836_180_288),
            turns: .chatml, pointing: .qwen
        ),
        ModelOption(
            id: "mai-ui-2b", name: "MAI-UI 2B", note: "Only points; small", license: "Apache-2.0",
            weights: file("MAI-UI-2B.Q8_0.gguf", mai, "MAI-UI-2B.Q8_0.gguf",
                "957cdf72613d43fe3a4d38daca566ac54a019cb17535bc0ad39beda5f17b9e9e", 1_834_427_872),
            eyes: file("MAI-UI-2B.mmproj-f16.gguf", mai, "MAI-UI-2B.mmproj-f16.gguf",
                "8a6951c3f7708402c6a939e69293a1cf6769c80cb88b92a1f3f1de22bda6adce", 819_394_848),
            turns: .chatml, pointing: .qwen, canPlan: false
        ),
    ]

    public static func option(_ id: String) -> ModelOption? { all.first { $0.id == id } }
}

/// What was chosen, in ~/.config/skyfall/models.json. The person may also add
/// models of their own there, in the same form as the ones above.
public struct ModelChoice: Codable, Equatable, Sendable {
    public var planner: String
    /// The model that points; nil when the planner does it too.
    public var pointer: String?
    public var own: [ModelOption]?
    /// Seconds without a request after which the memory is given back.
    public var idleSeconds: Int?
    /// A model takes gigabytes that other programs may want, and is back in
    /// a few seconds. The panel wakes it when it opens.
    static let usualIdleSeconds = 900

    public static let standard = ModelChoice(planner: "gemma-4-e2b", pointer: nil)

    public init(planner: String, pointer: String?) {
        self.planner = planner
        self.pointer = pointer
    }

    public static var url: URL {
        let environment = ProcessInfo.processInfo.environment
        let home = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/.config"
        return URL(fileURLWithPath: home).appendingPathComponent("skyfall/models.json")
    }

    /// `SKYFALL_PLANNER` and `SKYFALL_POINTER` win over the file, for benches.
    public static func current() throws -> ModelChoice {
        var choice = standard
        if let data = try? Data(contentsOf: url) {
            do {
                choice = try JSONDecoder().decode(ModelChoice.self, from: data)
            } catch { throw SkyfallError("\(url.path) cannot be read: \(error)") }
        }
        let environment = ProcessInfo.processInfo.environment
        if let planner = environment["SKYFALL_PLANNER"], !planner.isEmpty {
            choice.planner = planner
            choice.pointer = nil
        }
        if let pointer = environment["SKYFALL_POINTER"], !pointer.isEmpty { choice.pointer = pointer }
        return choice
    }

    public func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(
            at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try encoder.encode(self).write(to: Self.url, options: .atomic)
    }

    public func option(_ id: String) throws -> ModelOption {
        if let option = own?.first(where: { $0.id == id }) ?? ModelCatalog.option(id) { return option }
        let known = (ModelCatalog.all + (own ?? [])).map(\.id).joined(separator: ", ")
        throw SkyfallError("there is no model \"\(id)\"; there are \(known)")
    }

    public func plannerOption() throws -> ModelOption {
        let option = try option(planner)
        guard option.canPlan else { throw SkyfallError("\(option.name) only points; choose another model to plan") }
        return option
    }

    public func pointerOption() throws -> ModelOption? {
        guard let pointer, pointer != planner else { return nil }
        let option = try option(pointer)
        guard option.eyes != nil else { throw SkyfallError("\(option.name) cannot see, so it cannot point") }
        return option
    }
}
#endif
