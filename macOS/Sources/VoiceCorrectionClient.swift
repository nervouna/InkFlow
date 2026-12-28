import Foundation

struct VoiceCorrectionClient: Sendable {
    enum Failure: Error, Equatable { case invalidConfiguration, invalidResponse, empty, incomplete, network, http(Int) }
    private let session: URLSession
    private static let sharedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration, delegate: AIRejectRedirects(), delegateQueue: nil)
    }()

    init(session: URLSession? = nil) { self.session = session ?? Self.sharedSession }

    static func makeRequest(text: String, previous: String? = nil, style: VoicePolishPrompt.Style,
                            configuration: AISuggestionConfiguration) throws -> URLRequest {
        let input = VoicePolishInput(mode: .whole, source: text, left: "", leftRaw: previous ?? "", look: "")
        let format = VoicePolishFormat(traditional: false, englishPunctuation: false, cornerQuotes: true)
        return try makeRequest(input: input, style: style, format: format, configuration: configuration)
    }

    static func makeRequest(input: VoicePolishInput, style: VoicePolishPrompt.Style,
                            format: VoicePolishFormat, configuration: AISuggestionConfiguration) throws -> URLRequest {
        guard let url = try? AIChatCompletionsClient.completionURL(configuration: configuration) else {
            throw Failure.invalidConfiguration
        }
        let fields = ["source": input.source, "left": input.left, "leftRaw": input.leftRaw, "look": input.look]
        guard !input.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              fields.values.allSatisfy({ $0.utf16.count <= 16_000 }) else { throw Failure.invalidResponse }
        var systemMessage = VoicePolishPrompt.systemMessage(style: style, format: format, input: input)
        let content: String
        if input.mode != .whole {
            content = String(decoding: try JSONEncoder().encode(fields), as: UTF8.self)
        } else if !input.leftRaw.isEmpty {
            systemMessage += "\n用户消息包含只读前文和当前片段。前文只供理解，不输出、不改写前文，只输出当前片段的修正文。"
            content = "只读前文：\(input.leftRaw)\n当前片段：\(input.source)"
        } else {
            content = input.source
        }
        let thinking = input.mode == .background
        var body: [String: Any] = ["model": configuration.model, "stream": false,
            "max_tokens": thinking ? 4096 : 2048, "temperature": 0,
            "messages": [["role": "system", "content": systemMessage], ["role": "user", "content": content]]]
        if url.host?.lowercased() == "api.deepseek.com",
           ["deepseek-flash", "deepseek-v4-flash", "deepseek-v4-pro"].contains(configuration.model.lowercased()) {
            body["thinking"] = ["type": thinking ? "enabled" : "disabled"]
            if input.mode != .whole { body["response_format"] = ["type": "json_object"] }
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    func correct(text: String, previous: String?, style: VoicePolishPrompt.Style,
                 configuration: AISuggestionConfiguration) async throws -> String {
        try Task.checkCancellation()
        let request = try Self.makeRequest(text: text, previous: previous, style: style,
                                           configuration: configuration)
        return try await send(request)
    }

    func correct(input: VoicePolishInput, style: VoicePolishPrompt.Style, format: VoicePolishFormat,
                 configuration: AISuggestionConfiguration) async throws -> VoicePolishDecision {
        try Task.checkCancellation()
        let request = try Self.makeRequest(input: input, style: style, format: format, configuration: configuration)
        let content = try await send(request)
        return try Self.decision(content, for: input)
    }

    private func send(_ request: URLRequest) async throws -> String {
        var data = Data()
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
            guard (200..<300).contains(http.statusCode) else { throw Failure.http(http.statusCode) }
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < 128 * 1024 else { throw Failure.invalidResponse }
                data.append(byte)
            }
            try Task.checkCancellation()
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if let failure = error as? Failure { throw failure }
            throw Failure.network
        }
        return try Self.decode(data)
    }

    static func decode(_ data: Data) throws -> String {
        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
                let finish_reason: String?
            }
            let choices: [Choice]
        }
        guard data.count <= 128 * 1024,
              let decoded = try? JSONDecoder().decode(Completion.self, from: data),
              decoded.choices.count == 1, let choice = decoded.choices.first else { throw Failure.invalidResponse }
        guard choice.finish_reason == "stop" else { throw Failure.incomplete }
        return try validatedText(choice.message.content ?? "")
    }

    static func decision(_ content: String, for input: VoicePolishInput) throws -> VoicePolishDecision {
        if input.mode == .whole {
            return .commit(text: try validatedText(content), keepFrom: nil, newParagraph: false)
        }
        guard let fields = try? JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any] else {
            throw Failure.invalidResponse
        }
        if input.mode == .background, fields["action"] as? String == "wait", fields.count == 1 {
            return .wait
        }
        guard fields.count == 4, fields["action"] as? String == "commit",
              let text = fields["text"] as? String, let join = fields["join"] as? String,
              join == "new" || join == "continue" else { throw Failure.invalidResponse }
        let anchor: String?
        if fields["keepFrom"] is NSNull {
            guard input.mode == .tail || !input.look.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure.invalidResponse
            }
            anchor = nil
        } else {
            guard input.mode == .background, let raw = fields["keepFrom"] as? String,
                  !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  raw.utf16.count <= input.source.utf16.count else { throw Failure.invalidResponse }
            anchor = raw
        }
        return .commit(text: try validatedText(text), keepFrom: anchor, newParagraph: join == "new")
    }

    private static func validatedText(_ content: String) throws -> String {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.empty }
        guard text.utf16.count <= 16_000, !text.contains("```"),
              !text.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t"
              }) else { throw Failure.invalidResponse }
        return text
    }
}
