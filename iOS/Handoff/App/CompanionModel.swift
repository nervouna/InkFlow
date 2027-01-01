import Foundation
#if canImport(HandoffDecoder)
import HandoffDecoder
#endif

actor CompanionModel {
    #if canImport(HandoffDecoder)
    private var decoder: QwenPass?
    private var loading = false
    private var prepared: SentenceID?
    private var expiry: Task<Void, Never>?
    static let installed = true
    static let initialStatus = "模型未载入"
    #else
    static let installed = false
    static let initialStatus = "仅传输应答，双路测试将回退到 Apple"
    #endif

    func prepare() async -> String {
        #if canImport(HandoffDecoder)
        guard !loading else { return "正在载入" }
        guard decoder == nil else { return "模型已就绪" }
        loading = true
        defer { loading = false }
        do {
            let start = Handoff.now
            decoder = try await QwenPass(directory: URL.documentsDirectory.appending(path: "models"))
            return String(format: "模型已就绪，载入 %.0f ms", (Handoff.now - start) * 1000)
        } catch {
            return "本地模型不可用，双路测试将回退到 Apple"
        }
        #else
        return Self.initialStatus
        #endif
    }

    func decode(_ request: Request) async throws -> String? {
        #if canImport(HandoffDecoder)
        guard let decoder else { return nil }
        if !request.final, prepared == request.id { return nil }
        expiry?.cancel()
        let continuing = prepared == request.id
        prepared = nil
        do {
            let result = try await decoder.decode(request.pcm, continuing: continuing, final: request.final)
            if request.final {
                await decoder.clear()
            } else {
                prepared = request.id
                expiry = Task {
                    try? await Task.sleep(for: .seconds(Handoff.lifetime))
                    guard !Task.isCancelled else { return }
                    prepared = nil
                    await decoder.clear()
                }
            }
            return result
        } catch {
            await decoder.clear()
            throw error
        }
        #else
        return nil
        #endif
    }
}
