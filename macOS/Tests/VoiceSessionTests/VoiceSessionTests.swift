import Foundation
@testable import InkFlowCore

@main
struct VoiceSessionTests {
    @MainActor static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        precondition(condition(), "Timed out awaiting synthetic completion")
    }
    @MainActor static func recordingLimitFinalizes() async throws {
        var results: [VoiceSession.Outcome] = []
        var requests: [UUID] = []
        var limits = VoiceSession.Limits()
        limits.recording = .milliseconds(5)
        let session = VoiceSession(limits: limits, onPreview: { _ in }, onRequestFinalize: { requests.append($0) },
                                   onFinish: { results.append($0) })
        let id = session.start()
        session.receiveFinal("录音", id: id)
        try await waitUntil { requests == [id] }
        try await Task.sleep(for: .milliseconds(30))
        precondition(results.isEmpty, "The recording limit requests finalization and does not finish by itself")
        session.stop(id: id)
        precondition(requests == [id], "A stop after the recording limit does not request finalization again")
        session.finalized(transcript: "录音", id: id)
        precondition(results == [.completed(rawFinal: "录音", insertedFinal: "录音", usedRawFallback: false)],
                     "The recording limit completes with the finalized transcript")
        session.finalized(transcript: "录音", id: id)
        precondition(results.count == 1, "A late finalized after the recording limit adds no second result")
    }

    @MainActor static func tailTimeoutCommitsShownText() async throws {
        var results: [VoiceSession.Outcome] = []
        var limits = VoiceSession.Limits()
        limits.tail = .milliseconds(5)
        let session = VoiceSession(limits: limits, onPreview: { _ in }, onRequestFinalize: { _ in },
                                   onFinish: { results.append($0) })
        let id = session.start()
        session.receiveFinal("已确认", id: id)
        session.receiveVolatile("未完", id: id)
        session.stop(id: id)
        try await waitUntil { !results.isEmpty }
        precondition(results == [.completed(rawFinal: "已确认未完", insertedFinal: "已确认未完", usedRawFallback: false)],
                     "A tail timeout commits the final segments and the volatile text already shown")
    }

    @MainActor static func tailTimeoutRunsAliasesWithoutPolish() async throws {
        var results: [VoiceSession.Outcome] = []
        var requests: [String] = []
        var limits = VoiceSession.Limits()
        limits.tail = .milliseconds(5)
        let session = VoiceSession(limits: limits,
            applyAliases: { $0.replacingOccurrences(of: "codux", with: "Codex") },
            correct: { text in
                requests.append(text)
                return text + "。"
            },
            onPreview: { _ in }, onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let id = session.start()
        session.receiveFinal("用 codux", id: id)
        session.stop(id: id)
        try await waitUntil { !results.isEmpty }
        precondition(requests.isEmpty, "A tail timeout does not send the transcript for polish")
        precondition(results == [.completed(rawFinal: "用 codux", insertedFinal: "用 Codex", usedRawFallback: true)],
                     "A tail timeout with polish set falls back to the aliased shown text")
        session.finalized(transcript: "用 codux", id: id)
        session.recognitionFailed(id: id)
        try await Task.sleep(for: .milliseconds(30))
        precondition(results.count == 1, "A late finalized or recognitionFailed adds no second result")
    }

    @MainActor static func tailTimeoutWithoutTextFails() async throws {
        var results: [VoiceSession.Outcome] = []
        var limits = VoiceSession.Limits()
        limits.tail = .milliseconds(5)
        let session = VoiceSession(limits: limits, onPreview: { _ in }, onRequestFinalize: { _ in },
                                   onFinish: { results.append($0) })
        let first = session.start()
        session.receiveFinal("旧", id: first)
        session.stop(id: first)
        session.finalized(transcript: "旧", id: first)
        let second = session.start()
        session.stop(id: second)
        try await waitUntil { results.count == 2 }
        precondition(results == [.completed(rawFinal: "旧", insertedFinal: "旧", usedRawFallback: false),
                                 .failed(.finalizationTimedOut)],
                     "A tail timeout without shown text fails, and the previous session's text is not kept")
    }

    @MainActor static func main() async throws {
        var results: [VoiceSession.Outcome] = []
        var requests: [String] = []
        let session = VoiceSession(correct: { text in
            requests.append(text)
            try await Task.sleep(for: .milliseconds(5))
            return text.uppercased()
        }, onPreview: { _ in }, onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let id = session.start()
        session.receiveFinal("a", id: id)
        session.receiveFinal("b", id: id)
        try await Task.sleep(for: .milliseconds(20))
        precondition(requests.isEmpty && results.isEmpty,
                     "Final ASR fragments must remain local until the complete transcript is finalized")
        session.stop(id: id)
        precondition(results.isEmpty)
        session.finalized(transcript: "ab", id: id)
        try await waitUntil { !results.isEmpty }
        precondition(requests == ["ab"], "A voice session must correct its complete finalized transcript exactly once")
        precondition(results == [.completed(rawFinal: "ab", insertedFinal: "AB", usedRawFallback: false)])
        session.finalized(transcript: "ab", id: id)
        precondition(results.count == 1)
        results = []
        let failed = VoiceSession(correct: { _ in
            try await Task.sleep(for: .milliseconds(100))
            throw VoiceCorrectionClient.Failure.incomplete
        }, onPreview: { _ in }, onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let failureID = failed.start()
        failed.receiveFinal("a", id: failureID)
        failed.receiveFinal("b", id: failureID)
        await Task.yield()
        failed.stop(id: failureID)
        failed.receiveFinal("tail", id: failureID)
        failed.finalized(transcript: "abtail", id: failureID)
        try await waitUntil { !results.isEmpty }
        precondition(results == [.completed(rawFinal: "abtail", insertedFinal: "abtail", usedRawFallback: true)])

        results = []
        var releaseCancelledCorrection: CheckedContinuation<Void, Never>?
        var cancelledCorrectionReturned = false
        let cancelled = VoiceSession(correct: { _ in
            await withCheckedContinuation { releaseCancelledCorrection = $0 }
            cancelledCorrectionReturned = true
            return "late"
        }, onPreview: { _ in }, onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let old = cancelled.start()
        cancelled.receiveFinal("raw", id: old)
        await Task.yield()
        cancelled.stop(id: old)
        cancelled.finalized(transcript: "raw", id: old)
        try await waitUntil { releaseCancelledCorrection != nil }
        cancelled.cancel(id: old)
        let fresh = cancelled.start()
        cancelled.finalized(transcript: "stale", id: old)
        cancelled.receiveFinal("stale", id: old)
        cancelled.stop(id: fresh)
        cancelled.finalized(transcript: "", id: fresh)
        releaseCancelledCorrection?.resume()
        releaseCancelledCorrection = nil
        try await waitUntil { cancelledCorrectionReturned }
        await Task.yield()
        precondition(results == [.cancelled, .completed(rawFinal: "", insertedFinal: "", usedRawFallback: false)])

        results = []
        var limits = VoiceSession.Limits()
        limits.tail = .milliseconds(5)
        let timeout = VoiceSession(limits: limits, onPreview: { _ in }, onRequestFinalize: { _ in },
                                   onFinish: { results.append($0) })
        let timeoutID = timeout.start()
        timeout.receiveFinal("partial", id: timeoutID)
        timeout.stop(id: timeoutID)
        try await waitUntil { !results.isEmpty }
        precondition(results == [.completed(rawFinal: "partial", insertedFinal: "partial", usedRawFallback: false)],
                     "A tail timeout with shown text commits that text instead of deleting it")
        results = []
        limits.tail = .seconds(1); limits.correctionWait = .milliseconds(5)
        let deadline = VoiceSession(limits: limits, correct: { _ in
            try await Task.sleep(for: .seconds(2)); return "late"
        }, onPreview: { _ in }, onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let deadlineID = deadline.start()
        deadline.receiveFinal("raw", id: deadlineID)
        deadline.stop(id: deadlineID)
        try await Task.sleep(for: .milliseconds(20))
        precondition(results.isEmpty)
        deadline.receiveFinal("tail", id: deadlineID)
        deadline.finalized(transcript: "rawtail", id: deadlineID)
        precondition(results == [.completed(rawFinal: "rawtail", insertedFinal: "rawtail", usedRawFallback: true)])

        results = []
        limits.correctionWait = .milliseconds(10)
        var deadlineRequests: [String] = []
        var releaseLateCorrection: CheckedContinuation<Void, Never>?
        var lateCorrectionReturned = false
        let lateDeadline = VoiceSession(limits: limits, correct: { text in
            deadlineRequests.append(text)
            await withCheckedContinuation { releaseLateCorrection = $0 }
            lateCorrectionReturned = true
            return "late corrected"
        }, onPreview: { _ in }, onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let lateDeadlineID = lateDeadline.start()
        lateDeadline.receiveFinal("raw", id: lateDeadlineID)
        lateDeadline.receiveFinal(" tail", id: lateDeadlineID)
        lateDeadline.stop(id: lateDeadlineID)
        precondition(deadlineRequests.isEmpty)
        lateDeadline.finalized(transcript: "raw tail", id: lateDeadlineID)
        try await waitUntil { deadlineRequests == ["raw tail"] }
        try await waitUntil { !results.isEmpty }
        precondition(results == [.completed(rawFinal: "raw tail", insertedFinal: "raw tail", usedRawFallback: true)])
        releaseLateCorrection?.resume()
        releaseLateCorrection = nil
        try await waitUntil { lateCorrectionReturned }
        await Task.yield()
        precondition(results == [.completed(rawFinal: "raw tail", insertedFinal: "raw tail", usedRawFallback: true)],
                     "A late correction that ignored cancellation must not complete the session again")

        results = []
        limits.textUTF16 = 2
        let bounded = VoiceSession(limits: limits, onPreview: { _ in }, onRequestFinalize: { _ in },
                                   onFinish: { results.append($0) })
        let boundedID = bounded.start()
        bounded.receiveVolatile("abc", id: boundedID)
        precondition(results == [.failed(.boundExceeded)])

        results = []
        let fallback = VoiceSession(correct: { _ in "" }, onPreview: { _ in },
            onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let fallbackID = fallback.start()
        fallback.receiveFinal("raw", id: fallbackID)
        fallback.stop(id: fallbackID)
        fallback.finalized(transcript: "raw tail", id: fallbackID)
        try await waitUntil { !results.isEmpty }
        precondition(results == [.completed(rawFinal: "raw tail", insertedFinal: "raw tail", usedRawFallback: true)])

        results = []
        var canonicalRequests: [String] = []
        let canonical = VoiceSession(correct: { text in canonicalRequests.append(text); return "correct" },
            onPreview: { _ in }, onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let canonicalID = canonical.start()
        canonical.receiveFinal("raw", id: canonicalID)
        canonical.stop(id: canonicalID)
        canonical.finalized(transcript: "raw tail", id: canonicalID)
        try await waitUntil { !results.isEmpty }
        precondition(canonicalRequests == ["raw tail"])
        precondition(results == [.completed(rawFinal: "raw tail", insertedFinal: "correct", usedRawFallback: false)])

        results = []
        var aliasPolishRequests: [String] = []
        let aliasFirst = VoiceSession(applyAliases: { $0.replacingOccurrences(of: "codux", with: "Codex") },
            correct: { text in aliasPolishRequests.append(text); return text + "。" },
            onPreview: { _ in }, onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let aliasID = aliasFirst.start()
        aliasFirst.stop(id: aliasID)
        aliasFirst.finalized(transcript: "用 codux", id: aliasID)
        try await waitUntil { !results.isEmpty }
        precondition(aliasPolishRequests == ["用 Codex"], "Exact voice aliases run before optional AI polish")
        precondition(results == [.completed(rawFinal: "用 codux", insertedFinal: "用 Codex。", usedRawFallback: false)])
        let configuration = AISuggestionConfiguration(baseURL: "https://api.deepseek.com/v1", apiKey: "fixture", model: "deepseek-v4-flash")
        let request = try VoiceCorrectionClient.makeRequest(text: "测试", style: .defaultStyle,
                                                            configuration: configuration)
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
        let customRequest = try VoiceCorrectionClient.makeRequest(text: "用户完整转写", style: .custom(customStyle),
            configuration: configuration)
        let customBody = try JSONSerialization.jsonObject(with: customRequest.httpBody!) as! [String: Any]
        let customMessages = customBody["messages"] as! [[String: String]]
        precondition(customMessages.count == 2 && customMessages.map { $0["role"]! } == ["system", "user"])
        precondition(customMessages[0]["content"]!.contains(VoicePolishPrompt.immutableContract))
        precondition(customMessages[0]["content"]!.contains(customStyle))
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
                                                                configuration: config)
            let genericBody = try JSONSerialization.jsonObject(with: generic.httpBody!) as! [String: Any]
            precondition(config.isComplete && generic.url?.absoluteString == endpoint)
            precondition(generic.value(forHTTPHeaderField: "Authorization") == "Bearer ollama")
            precondition(genericBody["thinking"] == nil, "Generic services do not receive DeepSeek-only fields")
        }
        let otherModel = try VoiceCorrectionClient.makeRequest(text: "测试", style: .defaultStyle,
            configuration: .init(baseURL: "https://api.deepseek.com", apiKey: "fixture", model: "other-model"))
        let otherModelBody = try JSONSerialization.jsonObject(with: otherModel.httpBody!) as! [String: Any]
        precondition(otherModelBody["thinking"] == nil)
        for baseURL in ["file:///tmp/model", "https://user:password@example.org", "https://example.org?key=fixture", "https://example.org/#fragment"] {
            do {
                _ = try VoiceCorrectionClient.makeRequest(text: "test", style: .defaultStyle,
                    configuration: .init(baseURL: baseURL, apiKey: "fixture", model: "model"))
                preconditionFailure("Accepted unsupported endpoint")
            } catch { precondition(error as? VoiceCorrectionClient.Failure == .invalidConfiguration) }
        }
        results = []
        let smallRanges = VoiceSession(onPreview: { _ in }, onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let manyID = smallRanges.start()
        for _ in 0..<512 { smallRanges.receiveFinal("字", id: manyID) }
        smallRanges.stop(id: manyID)
        smallRanges.finalized(transcript: String(repeating: "字", count: 512), id: manyID)
        precondition(results == [.completed(rawFinal: String(repeating: "字", count: 512),
                                            insertedFinal: String(repeating: "字", count: 512),
                                            usedRawFallback: false)])
        results = []
        let tooManyID = smallRanges.start()
        for _ in 0..<513 { smallRanges.receiveFinal("字", id: tooManyID) }
        precondition(results == [.failed(.boundExceeded)])
        try await recordingLimitFinalizes()
        try await tailTimeoutCommitsShownText()
        try await tailTimeoutRunsAliasesWithoutPolish()
        try await tailTimeoutWithoutTextFails()
        print("Voice session and transport tests passed")


    }
}
