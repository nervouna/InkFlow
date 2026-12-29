import Foundation
@testable import InkFlowCore

enum VoicePolishTests {
    static let format = VoicePolishFormat(traditional: true, englishPunctuation: false, cornerQuotes: true)
    static let background = VoicePolishInput(mode: .background, source: "我有一个想法。接下来",
                                             left: "只读稿件。", leftRaw: "只读原话", look: "")
    static let tail = VoicePolishInput(mode: .tail, source: "接下来再说", left: "好了。", leftRaw: "好了", look: "")

    private static func body(_ input: VoicePolishInput, format: VoicePolishFormat = format,
                             style: VoicePolishPrompt.Style = .defaultStyle,
                             host: String = "api.deepseek.com",
                             model: String = "deepseek-flash") throws -> [String: Any] {
        let configuration = AISuggestionConfiguration(baseURL: "https://\(host)", apiKey: "fixture", model: model)
        let request = try VoiceCorrectionClient.makeRequest(input: input, style: style, format: format,
                                                            configuration: configuration)
        return try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
    }

    private static func requests() throws {
        let recording = try body(background)
        precondition(recording["thinking"] as? [String: String] == ["type": "enabled"])
        precondition(recording["max_tokens"] as? Int == 4096)
        precondition(recording["response_format"] as? [String: String] == ["type": "json_object"])
        let messages = recording["messages"] as! [[String: String]]
        let prompt = messages[0]["content"]!
        precondition(prompt.contains(VoicePolishPrompt.immutableContract) && prompt.contains("繁体"))
        precondition(prompt.contains("「」") && prompt.contains("最后一个语义单元"))
        precondition(!prompt.contains(background.source) && !prompt.contains(background.leftRaw))
        let context = try JSONDecoder().decode([String: String].self, from: Data(messages[1]["content"]!.utf8))
        precondition(context == ["source": background.source, "left": background.left,
                                 "leftRaw": background.leftRaw, "look": ""])
        let whole = VoicePolishInput(mode: .whole, source: "这是完整的一句", left: "", leftRaw: "", look: "")
        let plain = VoicePolishFormat(traditional: false, englishPunctuation: true, cornerQuotes: true)
        let writing = try body(whole, format: plain)
        precondition(writing["thinking"] as? [String: String] == ["type": "disabled"])
        precondition(writing["response_format"] == nil)
        let wholeMessages = writing["messages"] as! [[String: String]]
        let wholePrompt = wholeMessages[0]["content"]!
        precondition(wholePrompt.contains("简体") && wholePrompt.contains("英文标点"))
        precondition(!wholePrompt.contains("「」") && wholeMessages[1]["content"] == whole.source)
        let final = try body(tail, style: .custom("Use sections"), model: "deepseek-v4-pro")
        precondition(final["thinking"] as? [String: String] == ["type": "disabled"])
        precondition(final["response_format"] as? [String: String] == ["type": "json_object"])
        let finalPrompt = (final["messages"] as! [[String: String]])[0]["content"]!
        precondition(finalPrompt.contains("Use sections") && finalPrompt.contains(VoicePolishPrompt.immutableContract))
        precondition(finalPrompt.contains("join") && !finalPrompt.contains(VoicePolishPrompt.defaultStyle))
        for generic in [try body(background, host: "api.deepseek.com.example.org"),
                        try body(background, model: "another-model")] {
            precondition(generic["thinking"] == nil && generic["response_format"] == nil)
        }
    }

    private static func decisions() throws {
        let wait = #"{"action":"wait"}"#
        let partial = #"{"action":"commit","text":"有个想法。","join":"new","keepFrom":"接下来"}"#
        let complete = #"{"action":"commit","text":"再说。","join":"continue","keepFrom":null}"#
        let first = try VoiceCorrectionClient.decision(partial, for: background)
        precondition(first == .commit(text: "有个想法。", keepFrom: "接下来", newParagraph: true))
        let last = try VoiceCorrectionClient.decision(complete, for: tail)
        precondition(last == .commit(text: "再说。", keepFrom: nil, newParagraph: false))
        let hold = try VoiceCorrectionClient.decision(wait, for: background)
        precondition(hold == .wait)
        let earlier = VoicePolishInput(mode: .background, source: tail.source, left: "", leftRaw: "", look: "然后呢")
        let all = try VoiceCorrectionClient.decision(complete, for: earlier)
        precondition(all == last)
        for invalid in [
            "plain", "{}", complete, #"{"action":"wait","text":"extra"}"#,
            #"{"action":"commit","join":"new","text":"缺字段"}"#,
            #"{"action":"commit","join":"new","text":"字","keepFrom":""}"#,
            #"{"action":"commit","join":"maybe","text":"字","keepFrom":"接下来"}"#,
            #"{"action":"commit","join":"new","text":"\u0000","keepFrom":"接下来"}"#,
            #"{"action":"commit","join":"new","text":" ","keepFrom":"接下来"}"#,
            #"{"action":"commit","join":"new","text":"字","keepFrom":true}"#
        ] {
            precondition((try? VoiceCorrectionClient.decision(invalid, for: background)) == nil)
        }
        for invalid in [partial, wait] {
            precondition((try? VoiceCorrectionClient.decision(invalid, for: tail)) == nil)
        }
    }

    static func run() async throws {
        try requests()
        try decisions()
        await VoiceIntentTests.run()
    }
}
