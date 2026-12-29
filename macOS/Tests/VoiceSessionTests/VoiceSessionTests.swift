import Foundation
@testable import InkFlowDomain
@testable import InkFlowCore

@main
struct VoiceSessionTests {
    @MainActor private final class Timeline {
        var elapsed = Duration.zero
        var timers: [(Duration, CheckedContinuation<Void, Never>)] = []

        func sleep(for duration: Duration) async throws {
            try Task.checkCancellation()
            await withCheckedContinuation { timers.append((elapsed + duration, $0)) }
            try Task.checkCancellation()
        }

        func advance(_ duration: Duration) async {
            for _ in 0..<5 { await Task.yield() }
            elapsed += duration
            for (deadline, continuation) in timers where deadline <= elapsed { continuation.resume() }
            timers.removeAll { $0.0 <= elapsed }
            for _ in 0..<5 { await Task.yield() }
        }
    }

    @MainActor static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        precondition(condition(), "Timed out awaiting synthetic completion")
    }

    @MainActor static func stream(count: Int, polish: Bool, escape: Bool = false) async throws -> Duration {
        let time = Timeline()
        var commits: [String] = []
        var outcomes: [VoiceSession.Outcome] = []
        var requests = 0
        var stops = 0
        var limits = VoiceSession.Limits()
        limits.segments = 2
        limits.textUTF16 = 64
        var correct: VoiceSession.Correction?
        if polish {
            correct = { text, previous in
                precondition(previous == (requests == 0 ? nil : "raw\(requests - 1)"))
                precondition(text == "raw\(requests)")
                requests += 1
                try await time.sleep(for: .seconds(1))
                if requests == count / 2 { throw VoiceCorrectionClient.Failure.network }
                return text.uppercased()
            }
        }
        let session = VoiceSession(limits: limits, sleep: time.sleep, correct: correct,
            onPreview: { _ in }, onCommit: { commits.append($0.text) },
            onRequestFinalize: { _ in stops += 1 }, onFinish: { outcomes.append($0) })
        let id = session.start(continuous: true)
        var expected: [String] = []
        for index in 0..<count {
            let raw = "raw\(index)"
            session.receiveFinal(raw, id: id)
            if !polish { precondition(commits.last == raw) }
            if escape && index == count - 1 { break }
            expected.append(polish && index + 1 != count / 2 ? raw.uppercased() : raw)
            if index < count - 1 {
                await time.advance(.seconds(10))
                precondition(commits == expected && stops == 0 && outcomes.isEmpty)
            }
        }
        let stopped = time.elapsed
        if escape {
            session.cancel(id: id)
            precondition(outcomes == [.cancelled] && stops == 0)
        } else {
            session.stop(id: id)
            session.finalized(id: id)
            precondition(stops == 1)
            if polish {
                precondition(commits == Array(expected.dropLast()) && outcomes.isEmpty)
                await time.advance(.seconds(1))
            }
            precondition(outcomes == [.completed(usedRawFallback: polish)])
            precondition(requests == (polish ? count : 0))
        }
        let delay = time.elapsed - stopped
        session.finalized(id: id)
        await time.advance(.seconds(1801))
        precondition(commits == expected && outcomes.count == 1 && time.timers.isEmpty)
        return delay
    }

    @MainActor static func automaticStops() async {
        for backstop in [false, true] {
            let time = Timeline()
            var requests: [UUID] = []
            var results: [VoiceSession.Outcome] = []
            let session = VoiceSession(sleep: time.sleep, onPreview: { _ in }, onCommit: { _ in },
                onRequestFinalize: { requests.append($0) }, onFinish: { results.append($0) })
            let id = session.start(continuous: true)
            if backstop {
                for _ in 0..<90 {
                    precondition(requests.isEmpty)
                    session.receiveFinal("字", id: id)
                    await time.advance(.seconds(20))
                }
            } else {
                await time.advance(.seconds(20))
                session.receiveVolatile("新", id: id)
                await time.advance(.seconds(29))
                precondition(requests.isEmpty)
                session.receiveVolatile("新", id: id)
                await time.advance(.seconds(1))
            }
            precondition(requests == [id] && results.isEmpty)
            session.stop(id: id)
            session.finalized(id: id)
            session.finalized(id: id)
            await time.advance(.seconds(1801))
            precondition(requests == [id] && results == [.completed(usedRawFallback: false)])
        }
    }

    @MainActor static func pendingTail() async throws {
        var results: [VoiceSession.Outcome] = []
        var commits: [String] = []
        var requests: [String] = []
        var limits = VoiceSession.Limits()
        limits.tail = .milliseconds(10)
        let session = VoiceSession(limits: limits,
            aliases: .init(generation: 1, revision: 1, availability: .available,
                           entries: [.init(code: "codux", text: "Codex", commits: 1)]),
            correct: { text, _ in
                requests.append(text)
                if text == "待定" { try await Task.sleep(for: .seconds(1)) }
                return text + "。"
            }, onPreview: { _ in }, onCommit: { commits.append($0.text) },
            onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let id = session.start()
        session.receiveFinal("用 codux", id: id)
        try await waitUntil { commits == ["用 Codex。"] }
        session.receiveFinal("待定", id: id)
        session.receiveVolatile("和 codux", id: id)
        session.stop(id: id)
        try await waitUntil { !results.isEmpty }
        precondition(requests == ["用 Codex", "待定"])
        precondition(commits == ["用 Codex。", "待定", "和 Codex"])
        session.finalized(id: id)
        session.recognitionFailed(id: id)
        let next = session.start()
        session.stop(id: next)
        try await waitUntil { results.count == 2 }
        precondition(results == [.completed(usedRawFallback: true), .failed(.finalizationTimedOut)])
        precondition(commits.count == 3)
    }

    @MainActor static func lateCorrection(cancel: Bool) async throws {
        var results: [VoiceSession.Outcome] = []
        var commits: [String] = []
        var resume: CheckedContinuation<Void, Never>?
        var returned = false
        var limits = VoiceSession.Limits()
        if !cancel { limits.correctionWait = .milliseconds(30) }
        let session = VoiceSession(limits: limits, correct: { text, _ in
            if text == "raw" {
                await withCheckedContinuation { resume = $0 }
                returned = true
                return "late"
            }
            return text.uppercased()
        }, onPreview: { _ in }, onCommit: { commits.append($0.text) },
            onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let id = session.start()
        session.receiveFinal("raw", id: id)
        try await waitUntil { resume != nil }
        var current = id
        if cancel {
            session.cancel(id: id)
            current = session.start()
            session.finalized(id: id)
            session.receiveFinal("stale", id: id)
        } else {
            try await waitUntil { commits == ["raw"] }
        }
        session.stop(id: current)
        session.receiveFinal("tail", id: current)
        session.finalized(id: current)
        resume?.resume()
        try await waitUntil { returned && session.id == nil }
        precondition(commits == (cancel ? ["TAIL"] : ["raw", "TAIL"]))
        precondition(results == (cancel ? [.cancelled, .completed(usedRawFallback: false)]
                                        : [.completed(usedRawFallback: true)]))
    }

    @MainActor static func bounds() {
        var results: [VoiceSession.Outcome] = []
        var limits = VoiceSession.Limits()
        limits.textUTF16 = 2
        let session = VoiceSession(limits: limits, correct: { text, _ in text },
            onPreview: { _ in }, onCommit: { _ in preconditionFailure() },
            onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let id = session.start()
        session.receiveFinal("字", id: id)
        session.receiveVolatile("🙂", id: id)
        precondition(results == [.failed(.boundExceeded)])
        let many = VoiceSession(correct: { text, _ in text }, onPreview: { _ in },
            onCommit: { _ in preconditionFailure() }, onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let manyID = many.start()
        for _ in 0..<512 { many.receiveFinal("字", id: manyID) }
        precondition(many.id == manyID)
        many.receiveFinal("字", id: manyID)
        precondition(results == [.failed(.boundExceeded), .failed(.boundExceeded)])
    }

    @MainActor static func orderedPreview() async throws {
        var previews: [String] = []
        var commits: [String] = []
        var requests: [String] = []
        var outcomes: [VoiceSession.Outcome] = []
        var resume: CheckedContinuation<Void, Never>?
        let session = VoiceSession(correct: { text, previous in
            requests.append(text)
            switch text {
            case "第一":
                await withCheckedContinuation { resume = $0 }
                return "第一。"
            case "第二":
                precondition(previous == "第一")
                return "第一。第二。"
            default:
                precondition(previous == "第二")
                return ""
            }
        }, onPreview: { previews.append($0) }, onCommit: { commits.append($0.text) },
            onRequestFinalize: { _ in }, onFinish: { outcomes.append($0) })
        let id = session.start()
        session.receiveFinal("第一", id: id)
        session.receiveFinal("第二", id: id)
        session.receiveVolatile("尾", id: id)
        try await waitUntil { resume != nil }
        precondition(requests == ["第一"] && commits.isEmpty && previews.last == "第一第二尾")
        resume?.resume()
        try await waitUntil { commits.count == 2 }
        precondition(previews.suffix(2) == ["第二尾", "尾"])
        session.stop(id: id)
        session.receiveFinal("尾巴", id: id)
        session.finalized(id: id)
        try await waitUntil { session.id == nil }
        precondition(requests == ["第一", "第二", "尾巴"])
        precondition(commits == ["第一。", "第二", "尾巴"])
        precondition(outcomes == [.completed(usedRawFallback: true)])
    }

    @MainActor static func main() async throws {
        _ = try await stream(count: 100, polish: false)
        let short = try await stream(count: 3, polish: true)
        let long = try await stream(count: 100, polish: true)
        precondition(short == .seconds(1) && short == long)
        _ = try await stream(count: 100, polish: true, escape: true)
        await automaticStops()
        try await pendingTail()
        try await lateCorrection(cancel: true)
        try await lateCorrection(cancel: false)
        bounds()
        try await orderedPreview()
        let configuration = AISuggestionConfiguration(baseURL: "https://api.deepseek.com/v1", apiKey: "fixture", model: "deepseek-v4-flash")
        let format = VoicePolishFormat(InputPreferences())
        let request = try VoiceCorrectionClient.makeRequest(text: "测试", style: .defaultStyle,
                                                            format: format, configuration: configuration)
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let messages = body["messages"] as! [[String: String]]
        precondition(request.url!.path == "/v1/chat/completions")
        precondition((body["thinking"] as? [String: String]) == ["type": "disabled"])
        precondition(body["stream"] as? Bool == false)
        precondition(messages.count == 2 && messages.map { $0["role"]! } == ["system", "user"])
        precondition(messages[0]["content"]!.contains(VoicePolishPrompt.immutableContract))
        precondition(messages[0]["content"]!.contains(VoicePolishPrompt.defaultStyle))
        precondition(messages[0]["content"]!.contains("不加标题"),
                     "The conservative default style retains the existing no-heading policy")
        precondition(!messages[0]["content"]!.contains("测试"), "Transcript content must not be interpolated into the system message")
        precondition(messages[1] == ["role": "user", "content": "测试"],
                     "The transcript must remain the sole user message")
        let customStyle = "Organize long dictation into short paragraphs and useful headings."
        let options = InputPreferences([.traditional: true, .englishPunctuation: true, .cornerQuotes: false])
        let customFormat = VoicePolishFormat(options)
        let customRequest = try VoiceCorrectionClient.makeRequest(text: "用户完整转写", style: .custom(customStyle),
            format: customFormat, configuration: configuration)
        let customBody = try JSONSerialization.jsonObject(with: customRequest.httpBody!) as! [String: Any]
        let customMessages = customBody["messages"] as! [[String: String]]
        precondition(customMessages.count == 2 && customMessages.map { $0["role"]! } == ["system", "user"])
        precondition(customMessages[0]["content"]!.contains(VoicePolishPrompt.immutableContract))
        precondition(customMessages[0]["content"]!.contains(customStyle))
        let instructions = customMessages[0]["content"]!
        precondition(instructions.contains("繁体") && instructions.contains("英文标点"))
        precondition(!instructions.contains("简体") && !instructions.contains("中文标点"))
        precondition(!customMessages[0]["content"]!.contains(VoicePolishPrompt.defaultStyle),
                     "A custom style replaces rather than appends the conservative default style")
        precondition(!customMessages[0]["content"]!.contains("不加标题"),
                     "A custom headings style must not inherit the default no-heading restriction")
        precondition(!customMessages[0]["content"]!.contains("用户完整转写"))
        precondition(customMessages[1] == ["role": "user", "content": "用户完整转写"])
        for metadata in ["com.openai.codex", "Codex", "pid=77", "/Applications/Codex.app", "window title"] {
            precondition(!request.httpBody!.contains(Data(metadata.utf8))
                         && !customRequest.httpBody!.contains(Data(metadata.utf8)),
                         "Application metadata must not enter the voice correction request")
        }
        for finish in ["length", "content_filter", "null"] {
            let data = Data("{\"choices\":[{\"finish_reason\":\"\(finish)\",\"message\":{\"content\":\"partial\"}}]}".utf8)
            do { _ = try VoiceCorrectionClient.decode(data); preconditionFailure("Accepted incomplete response") }
            catch { precondition(error as? VoiceCorrectionClient.Failure == .incomplete) }
        }
        let empty = Data(#"{"choices":[{"finish_reason":"stop","message":{"content":" "}}]}"#.utf8)
        do { _ = try VoiceCorrectionClient.decode(empty); preconditionFailure("Accepted empty response") }
        catch { precondition(error as? VoiceCorrectionClient.Failure == .empty) }
        let valid = Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"测试。"}}]}"#.utf8)
        let decoded = try VoiceCorrectionClient.decode(valid)
        precondition(decoded == "测试。")
        for (baseURL, endpoint) in [("http://localhost:11434/v1/", "http://localhost:11434/v1/chat/completions"),
                                    ("https://example.org/custom/api", "https://example.org/custom/api/chat/completions"),
                                    ("https://example.org/v1/chat/completions/", "https://example.org/v1/chat/completions")] {
            let config = AISuggestionConfiguration(baseURL: baseURL, apiKey: "ollama", model: "local-model")
            let generic = try VoiceCorrectionClient.makeRequest(text: "测试", style: .defaultStyle,
                                                                format: format, configuration: config)
            let genericBody = try JSONSerialization.jsonObject(with: generic.httpBody!) as! [String: Any]
            precondition(config.isComplete && generic.url?.absoluteString == endpoint)
            precondition(generic.value(forHTTPHeaderField: "Authorization") == "Bearer ollama")
            precondition(genericBody["thinking"] == nil, "Generic services do not receive DeepSeek-only fields")
        }
        let otherModel = try VoiceCorrectionClient.makeRequest(text: "测试", style: .defaultStyle,
            format: format, configuration: .init(baseURL: "https://api.deepseek.com", apiKey: "fixture",
                                                  model: "other-model"))
        let otherModelBody = try JSONSerialization.jsonObject(with: otherModel.httpBody!) as! [String: Any]
        precondition(otherModelBody["thinking"] == nil)
        for baseURL in ["file:///tmp/model", "https://user:password@example.org", "https://example.org?key=fixture", "https://example.org/#fragment"] {
            do {
                _ = try VoiceCorrectionClient.makeRequest(text: "test", style: .defaultStyle,
                    format: format, configuration: .init(baseURL: baseURL, apiKey: "fixture", model: "model"))
                preconditionFailure("Accepted unsupported endpoint")
            } catch { precondition(error as? VoiceCorrectionClient.Failure == .invalidConfiguration) }
        }
        let followup = try VoiceCorrectionClient.makeRequest(text: "当前", previous: "上下文",
            style: .custom(customStyle), format: customFormat, configuration: configuration)
        let followupBody = try JSONSerialization.jsonObject(with: followup.httpBody!) as! [String: Any]
        let followupMessages = followupBody["messages"] as! [[String: String]]
        let system = followupMessages[0]["content"]!
        precondition(system.contains("繁体") && system.contains("英文标点"))
        precondition(system.contains(customStyle) && system.contains("只读前文") && !system.contains("上下文"))
        precondition(followupMessages[1]["content"] == "只读前文：上下文\n当前片段：当前")
        try await VoicePolishTests.run()
        print("Voice session and transport tests passed")
    }
}
