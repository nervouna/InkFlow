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
        var correct: VoiceSession.Correction?
        if polish {
            correct = { input in
                precondition(input.mode == (requests == count - 1 ? .tail : .background))
                precondition(input.leftRaw == String(commits.last?.lowercased().suffix(120) ?? ""))
                precondition(input.left == String(commits.last?.suffix(120) ?? ""))
                requests += 1
                try await time.sleep(for: .seconds(1))
                if requests == count / 2 { throw VoiceCorrectionClient.Failure.network }
                let keep = input.mode == .background ? "尾\(requests)" : nil
                let prefix = input.source.dropLast(keep?.count ?? 0)
                return .commit(text: prefix.uppercased(), keepFrom: keep, newParagraph: false)
            }
        }
        let session = VoiceSession(sleep: time.sleep, correct: correct,
            onPreview: { _ in }, onCommit: { commits.append($0.text) },
            onRequestFinalize: { _ in stops += 1 }, onFinish: { outcomes.append($0) })
        let id = session.start(continuous: true)
        var expected: [String] = []
        var held = ""
        for index in 0..<count {
            let length = index == 0 ? 500 : 100
            let end = "尾\(index + 1)"
            let pad = String(repeating: "句", count: length - held.count - end.count - 1)
            let raw = index == count - 1 ? "end" : pad + "a" + end
            session.receiveFinal(raw, id: id)
            if !polish { precondition(commits.last == raw) }
            if escape && index == count - 1 { break }
            if polish && index + 1 != count / 2 {
                let nextHeld = index == count - 1 ? "" : "尾\(index + 1)"
                expected.append((held + raw).dropLast(nextHeld.count).uppercased())
                held = nextHeld
            } else {
                expected.append(held + raw)
                held = ""
            }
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
        limits.tail = .milliseconds(20)
        let session = VoiceSession(limits: limits,
            aliases: .init(generation: 1, revision: 1, availability: .available,
                           entries: [.init(code: "codux", text: "Codex", commits: 1)]),
            correct: { input in
                requests.append(input.source)
                try await Task.sleep(for: .seconds(1))
                return .commit(text: input.source + "。", keepFrom: nil, newParagraph: false)
            }, onPreview: { _ in }, onCommit: { commits.append($0.text) },
            onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let id = session.start()
        let first = String(repeating: "字", count: 500) + "用 codux"
        session.receiveFinal(first, id: id)
        try await waitUntil { !requests.isEmpty }
        session.receiveFinal("待定", id: id)
        session.receiveVolatile("和 codux", id: id)
        session.stop(id: id)
        try await waitUntil { !results.isEmpty }
        precondition(requests == [String(repeating: "字", count: 500)])
        precondition(commits == [requests[0] + "用 Codex待定和 Codex"])
        session.finalized(id: id)
        session.recognitionFailed(id: id)
        let next = session.start()
        session.stop(id: next)
        try await waitUntil { results.count == 2 }
        precondition(results == [.completed(usedRawFallback: true), .failed(.finalizationTimedOut)])
        precondition(commits.count == 1)
    }

    @MainActor static func lateCorrection(cancel: Bool) async throws {
        var results: [VoiceSession.Outcome] = []
        var commits: [String] = []
        var resume: CheckedContinuation<Void, Never>?
        var returned = false
        var limits = VoiceSession.Limits()
        if !cancel { limits.correctionWait = .milliseconds(30) }
        let raw = String(repeating: "字", count: 500)
        let session = VoiceSession(limits: limits, correct: { input in
            if input.mode == .background {
                await withCheckedContinuation { resume = $0 }
                returned = true
                return .commit(text: "late", keepFrom: nil, newParagraph: false)
            }
            return .commit(text: input.source.uppercased(), keepFrom: nil, newParagraph: false)
        }, onPreview: { _ in }, onCommit: { commits.append($0.text) },
            onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let id = session.start()
        session.receiveFinal(raw, id: id)
        try await waitUntil { resume != nil }
        var current = id
        if cancel {
            session.cancel(id: id)
            current = session.start()
            session.finalized(id: id)
            session.receiveFinal("stale", id: id)
        } else {
            try await waitUntil { commits == [raw] }
        }
        session.stop(id: current)
        session.receiveFinal("tail", id: current)
        session.finalized(id: current)
        resume?.resume()
        try await waitUntil { returned && session.id == nil }
        precondition(commits == (cancel ? ["TAIL"] : [raw, "TAIL"]))
        precondition(results == (cancel ? [.cancelled, .completed(usedRawFallback: false)]
                                        : [.completed(usedRawFallback: true)]))
    }

    @MainActor static func bounds() {
        var results: [VoiceSession.Outcome] = []
        var limits = VoiceSession.Limits()
        limits.textUTF16 = 2
        let session = VoiceSession(limits: limits, correct: { _ in .wait },
            onPreview: { _ in }, onCommit: { _ in preconditionFailure() },
            onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let id = session.start()
        session.receiveFinal("字", id: id)
        session.receiveVolatile("🙂", id: id)
        precondition(results == [.failed(.boundExceeded)])
        let many = VoiceSession(correct: { _ in .wait }, onPreview: { _ in },
            onCommit: { _ in preconditionFailure() }, onRequestFinalize: { _ in }, onFinish: { results.append($0) })
        let manyID = many.start()
        for _ in 0..<600 { many.receiveFinal("字", id: manyID) }
        precondition(many.id == manyID)
        many.receiveFinal(String(repeating: "字", count: 15_401), id: manyID)
        precondition(results == [.failed(.boundExceeded), .failed(.boundExceeded)])
    }

    @MainActor static func aliasExpansion() async throws {
        var limits = VoiceSession.Limits()
        limits.textUTF16 = 6
        var outcomes: [VoiceSession.Outcome] = []
        var commits: [String] = []
        let aliases = VoiceAliasSnapshot(status: "ok", rows: "x\tCodex\t1\n", generation: 1, revision: 1)
        let session = VoiceSession(limits: limits, aliases: aliases, correct: { _ in
            throw VoiceCorrectionClient.Failure.network
        }, onPreview: { _ in }, onCommit: { commits.append($0.text) },
            onRequestFinalize: { _ in }, onFinish: { outcomes.append($0) })
        let id = session.start()
        session.receiveFinal("x ", id: id)
        session.receiveFinal("x", id: id)
        session.stop(id: id)
        session.finalized(id: id)
        try await waitUntil { session.id == nil }
        precondition(outcomes == [.completed(usedRawFallback: true)] && commits == ["x x"])
    }

    @MainActor static func orderedPreview() async throws {
        var previews: [String] = []
        var commits: [String] = []
        var requests: [String] = []
        var outcomes: [VoiceSession.Outcome] = []
        var resume: CheckedContinuation<Void, Never>?
        var hits = 0
        let aliases = VoiceAliasSnapshot(status: "ok", rows: "cdx\tCodex\t1\n", generation: 1, revision: 1)
        let first = String(repeating: "甲", count: 490) + "🙂用 cdx。"
        let session = VoiceSession(aliases: aliases, onAliasHit: { hits += $0 }, correct: { input in
            requests.append(input.source)
            switch requests.count {
            case 1:
                precondition(input.mode == .background && input.look.isEmpty)
                await withCheckedContinuation { resume = $0 }
                return .commit(text: "改用 Codex。", keepFrom: "第二句", newParagraph: true)
            case 2:
                precondition(input.left == "改用 Codex。" && input.leftRaw.hasSuffix("用 cdx。"))
                precondition(input.source.hasPrefix("第二句") && input.mode == .background)
                return .commit(text: "改用 Codex。第二。", keepFrom: "停", newParagraph: false)
            default:
                precondition(input.mode == .tail)
                return .commit(text: "", keepFrom: nil, newParagraph: false)
            }
        }, onPreview: { previews.append($0) }, onCommit: { commits.append($0.text) },
            onRequestFinalize: { _ in }, onFinish: { outcomes.append($0) })
        let id = session.start()
        session.receiveFinal(first + "第二句", id: id)
        let more = String(repeating: "乙", count: 96) + "停"
        session.receiveFinal(more, id: id)
        session.receiveVolatile("尾", id: id)
        try await waitUntil { resume != nil }
        precondition(requests == [String(repeating: "甲", count: 490) + "🙂用 Codex。第二句"])
        precondition(commits.isEmpty && previews.last == first + "第二句" + more + "尾")
        resume?.resume()
        try await waitUntil { requests.count == 2 }
        precondition(previews.last == "第二句" + more + "尾" && commits == ["改用 Codex。"])
        session.stop(id: id)
        session.receiveFinal("尾巴", id: id)
        session.finalized(id: id)
        try await waitUntil { session.id == nil }
        precondition(requests == [requests[0], "第二句" + more, "第二句" + more + "尾巴"])
        precondition(commits == ["改用 Codex。", "第二句" + more + "尾巴"] && hits == 1)
        precondition(outcomes == [.completed(usedRawFallback: true)])
    }

    @MainActor static func unsafeBoundaries() async throws {
        let raw = String(repeating: "甲", count: 491) + "codux尾尾尾完"
        let aliases = VoiceAliasSnapshot(status: "ok", rows: "codux\tCodex\t1\n", generation: 1, revision: 1)
        for anchor: String? in ["甲甲", "尾尾", "正好缺失", "dex", nil] {
            var requests: [String] = []
            var commits: [String] = []
            var hits = 0
            let session = VoiceSession(aliases: aliases, onAliasHit: { hits += $0 }, correct: { input in
                requests.append(input.source)
                if requests.count == 1 {
                    return .commit(text: "错误", keepFrom: anchor, newParagraph: false)
                }
                return .wait
            }, onPreview: { _ in }, onCommit: { commits.append($0.text) },
                onRequestFinalize: { _ in }, onFinish: { _ in })
            let id = session.start()
            session.receiveFinal(raw, id: id)
            try await waitUntil { requests.count == 1 }
            let more = String(repeating: "乙", count: 39)
            session.receiveFinal(more, id: id)
            for _ in 0..<5 { await Task.yield() }
            precondition(requests.count == 1 && commits.isEmpty)
            session.receiveFinal("丙", id: id)
            try await waitUntil { requests.count == 2 }
            precondition(requests[1] == requests[0] + more + "丙" && commits.isEmpty)
            session.receiveFinal(more + "丁", id: id)
            try await waitUntil { !commits.isEmpty }
            precondition(requests.count == 3 && commits == [requests[1] + more + "丁"] && hits == 1)
            session.stop(id: id)
            session.finalized(id: id)
            precondition(session.id == nil)
        }
    }

    @MainActor static func stopDuringBackground() async throws {
        var resume: CheckedContinuation<Void, Never>?
        var requests: [VoicePolishInput] = []
        var commits: [String] = []
        let first = String(repeating: "字", count: 500)
        let session = VoiceSession(correct: { input in
            requests.append(input)
            if input.mode == .background {
                await withCheckedContinuation { resume = $0 }
                return .commit(text: "第一段。", keepFrom: nil, newParagraph: false)
            }
            return .commit(text: "第二段。", keepFrom: nil, newParagraph: true)
        }, onPreview: { _ in }, onCommit: { commits.append($0.text) },
            onRequestFinalize: { _ in }, onFinish: { _ in })
        let id = session.start()
        session.receiveFinal(first + "第二", id: id)
        session.receiveVolatile("临时", id: id)
        try await waitUntil { resume != nil }
        session.stop(id: id)
        session.receiveFinal("段", id: id)
        session.finalized(id: id)
        precondition(requests.count == 1 && requests[0].source == first && requests[0].look == "第二")
        resume?.resume()
        try await waitUntil { session.id == nil }
        precondition(requests.count == 2 && requests[1].mode == .tail && requests[1].source == "第二段")
        precondition(commits == ["第一段。", "\n\n第二段。"])
    }

    @MainActor static func submittedRange() {
        func prefix(_ source: String, look: String = "", anchor: String?, text: String) -> String? {
            let batch = VoicePolishBatch(pending: source + look, threshold: source.count, mode: .background,
                                         aliases: .unknown(), left: "", leftRaw: "")
            let decision = VoicePolishDecision.commit(text: text, keepFrom: anchor, newParagraph: false)
            return batch.prefix(for: decision)?.raw
        }
        let source = "先确认时间。"
        let hold = "明天讨论预算"
        let echo = "先确认时间。明天讨论预算。"
        precondition(prefix(source + hold, anchor: hold, text: echo) == nil)
        precondition(prefix(source, look: hold, anchor: nil, text: echo) == nil)
        precondition(prefix(source + "明天", look: "开会", anchor: "明天", text: source + "明天开会。") == nil)
        precondition(prefix(source, anchor: "。", text: source) == nil)
        precondition(prefix(source + "走", anchor: "走", text: source) == source)
        precondition(prefix(source, look: source, anchor: nil, text: source) == source)
        precondition(prefix(source + "明天", anchor: source, text: source) == nil)
        precondition(prefix(source + "e\u{301}", anchor: "\u{301}", text: source) == nil)
        precondition(prefix(source + "e\u{301}", anchor: "é", text: source) == nil)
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
        try await aliasExpansion()
        try await orderedPreview()
        try await unsafeBoundaries()
        try await stopDuringBackground()
        submittedRange()
        let configuration = AISuggestionConfiguration(baseURL: "https://api.deepseek.com/v1", apiKey: "fixture", model: "deepseek-v4-flash")
        let format = VoicePolishFormat(InputPreferences())
        let whole = VoicePolishInput(mode: .whole, source: "测试", left: "", leftRaw: "", look: "")
        let request = try VoiceCorrectionClient.makeRequest(input: whole, style: .defaultStyle,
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
        let custom = VoicePolishInput(mode: .whole, source: "用户完整转写", left: "", leftRaw: "", look: "")
        let customRequest = try VoiceCorrectionClient.makeRequest(input: custom, style: .custom(customStyle),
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
            let generic = try VoiceCorrectionClient.makeRequest(input: whole, style: .defaultStyle,
                                                                format: format, configuration: config)
            let genericBody = try JSONSerialization.jsonObject(with: generic.httpBody!) as! [String: Any]
            precondition(config.isComplete && generic.url?.absoluteString == endpoint)
            precondition(generic.value(forHTTPHeaderField: "Authorization") == "Bearer ollama")
            precondition(genericBody["thinking"] == nil, "Generic services do not receive DeepSeek-only fields")
        }
        let otherModel = try VoiceCorrectionClient.makeRequest(input: whole, style: .defaultStyle,
            format: format, configuration: .init(baseURL: "https://api.deepseek.com", apiKey: "fixture",
                                                  model: "other-model"))
        let otherModelBody = try JSONSerialization.jsonObject(with: otherModel.httpBody!) as! [String: Any]
        precondition(otherModelBody["thinking"] == nil)
        for baseURL in ["file:///tmp/model", "https://user:password@example.org", "https://example.org?key=fixture", "https://example.org/#fragment"] {
            do {
                _ = try VoiceCorrectionClient.makeRequest(input: whole, style: .defaultStyle,
                    format: format, configuration: .init(baseURL: baseURL, apiKey: "fixture", model: "model"))
                preconditionFailure("Accepted unsupported endpoint")
            } catch { precondition(error as? VoiceCorrectionClient.Failure == .invalidConfiguration) }
        }
        let tail = VoicePolishInput(mode: .tail, source: "当前", left: "上下文。", leftRaw: "上下文", look: "")
        let followup = try VoiceCorrectionClient.makeRequest(input: tail, style: .custom(customStyle),
                                                             format: customFormat, configuration: configuration)
        let followupBody = try JSONSerialization.jsonObject(with: followup.httpBody!) as! [String: Any]
        let followupMessages = followupBody["messages"] as! [[String: String]]
        let system = followupMessages[0]["content"]!
        precondition(system.contains("繁体") && system.contains("英文标点"))
        precondition(system.contains(customStyle) && system.contains("只读前文") && !system.contains("上下文"))
        let content = Data(followupMessages[1]["content"]!.utf8)
        let fields = try JSONDecoder().decode([String: String].self, from: content)
        precondition(fields == ["source": "当前", "left": "上下文。", "leftRaw": "上下文", "look": ""])
        try await VoicePolishTests.run()
        print("Voice session and transport tests passed")
    }
}
