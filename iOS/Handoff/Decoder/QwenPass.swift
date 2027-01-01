import Foundation

struct RoundtableError: Error {
    let message: String
    init(_ message: String) {
        self.message = message
    }
}

public actor QwenPass {
    private let model: Transcriber
    private var draft: [Int] = []

    public init(directory: URL) async throws {
        let table = directory.appending(path: "embed.f16")
        let bytes = try table.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard bytes == 151936 * D * MemoryLayout<Float16>.size else { throw CocoaError(.fileReadCorruptFile) }
        model = try await Transcriber(directory: directory)
    }

    public func clear() async {
        draft = []
        await model.beginClip(cache: false)
    }

    public func decode(_ pcm: Data, continuing: Bool, final: Bool) async throws -> String? {
        let samples = pcm.withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Float($0) / 32768 }
        }
        guard samples.count <= Int(Transcriber.maxSeconds * 16000) else {
            throw CocoaError(.fileReadTooLarge)
        }
        if !continuing {
            draft = []
            await model.beginClip(cache: true)
        }
        let result = try await model.transcribe(samples, draft: draft)
        if final { return result.text }
        draft = result.tokens
        return nil
    }
}
