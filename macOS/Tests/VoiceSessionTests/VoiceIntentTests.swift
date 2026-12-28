import Foundation
@testable import InkFlowCore
import InkFlowAITestSupport

enum VoiceIntentTests {
    private struct Fixture {
        let name: String
        let source: String
        let expected: String
        let regressions: [String]
        let accepts: @Sendable (String) -> Bool
    }

    private static let fixtures = [
        Fixture(name: "withdrawn-screen-title",
                source: "映后导演讲十分钟，哦分错了，导演讲八分钟，翻译两分钟。中场银幕要打片名，等一下，银幕只放无字海报，不打片名。纸质节目单还是印片名。",
                expected: "导演 8 min，翻译 2 min。中场银幕只放无字海报，纸质节目单保留片名。",
                regressions: [
                    "导演 8 min，翻译 2 min。中场银幕要打片名。银幕只放无字海报，纸质节目单印片名。",
                    "导演 10 min，改为导演 8 min，翻译 2 min。银幕只放无字海报，纸质节目单印片名。",
                    "导演 8 min，翻译 2 min。银幕只放无字海报，纸质节目单不印片名。"
                ]) { text in
            let clauses = text.components(separatedBy: CharacterSet(charactersIn: "，。！？；,.!?;\n"))
            let screen = clauses.filter { $0.contains("银幕") || $0.contains("屏幕") }
            let conflict = screen.contains { $0.contains("片名") && !$0.contains("不") && !$0.contains("别") }
            return !conflict && !text.contains("十分钟") && !text.contains("10")
                && screen.contains { $0.contains("海报") && ($0.contains("无字") || $0.contains("没有文字")) }
                && clauses.contains { $0.contains("节目单") && $0.contains("片名") && !$0.contains("不") }
                && text.contains(/导演[^0-9，。]{0,8}[八8](?![0-9])/)
                && text.contains(/翻译[^0-9，。]{0,8}[二两2](?![0-9])/)
        },
        Fixture(name: "local-correction",
                source: "昨天我在电脑上添了新段落，今天在手机上删了那一段，不对，手机还没同步，我删的是更早的那句话，新段落要保留。",
                expected: "昨天我在电脑上添了新段落，今天用手机删除的是之前的句子。手机还没同步，新段落要保留。",
                regressions: [
                    "手机还没同步。我删的是更早的那句话，新段落要保留。",
                    "昨天电脑加了新段落。今天手机已同步，删了新段落，保留旧句子。",
                    "昨天电脑加了新段落。今天手机删了那一段。不对，手机还没同步，删的是旧句子，新段落要保留。"
                ]) { text in
            text.contains("昨天") && text.contains("电脑") && text.contains("手机") && text.contains("今天")
                && text.contains(/(没|未).{0,4}同步/) && text.contains(/(新段落|新.{0,6}段|新.{0,6}内容)/)
                && text.contains(/删[^，。]{0,8}(早|旧|之前|原来|前面|以前|先前).{0,5}句/)
                && !text.contains(/删(掉|除)?了?(那一段|那段|新段落)/)
        },
        Fixture(name: "conditional-warning",
                source: "假如整理书架的时候只看书名和作者相同就把两个版本合并成一本，麻烦就来了。修订版有单独的注释。",
                expected: "整理书架时，如果仅凭书名和作者相同就合并两个版本，麻烦就来了。修订版有单独的注释。",
                regressions: [
                    "只看书名和作者相同就合并两个版本。麻烦就来了。修订版有单独的注释。",
                    "书名和作者相同就合并，没问题。修订版有注释。"
                ]) { text in
            text.contains("书名") && text.contains("作者") && text.contains("注释")
                && text.contains(/合并[^。！？；.!?;\n]*(麻烦|问题)/)
                && !text.contains(/(没|不).{0,4}(麻烦|问题)/)
        }
    ]

    static func run() async {
        for fixture in fixtures {
            precondition(fixture.accepts(fixture.expected), fixture.name)
            for regression in fixture.regressions {
                precondition(!fixture.accepts(regression), fixture.name)
            }
        }
        guard let path = ProcessInfo.processInfo.environment["INKFLOW_VOICE_LIVE_ENV"] else { return }
        do {
            let configuration = try AILiveConfiguration.loadConfiguration(path: path)
            let url = try AIChatCompletionsClient.completionURL(configuration: configuration)
            guard url.host?.lowercased() == "api.deepseek.com", url.scheme?.lowercased() == "https",
                  url.port == nil || url.port == 443 else { throw AIServiceError.invalidConfiguration }
            var failed = false
            for fixture in fixtures {
                for mode in [VoicePolishInput.Mode.whole, .background] {
                    let input = VoicePolishInput(mode: mode, source: fixture.source, left: "", leftRaw: "",
                                                 look: mode == .background ? "换个话题，我们来谈下周的天气。" : "")
                    let format = VoicePolishFormat(traditional: false, englishPunctuation: false, cornerQuotes: true)
                    let result = try await VoiceCorrectionClient().correct(input: input, style: .defaultStyle,
                                                                           format: format, configuration: configuration)
                    if case let .commit(text, nil, _) = result, fixture.accepts(text) {
                        print("PASS \(fixture.name) \(mode)")
                    } else {
                        print("FAIL \(fixture.name) \(mode)")
                        failed = true
                    }
                }
            }
            if failed { exit(1) }
        } catch let failure as VoiceCorrectionClient.Failure {
            print("FAIL live semantic fixtures: \(failure)")
            exit(1)
        } catch {
            print("FAIL live semantic fixtures: configuration unavailable")
            exit(1)
        }
    }
}
