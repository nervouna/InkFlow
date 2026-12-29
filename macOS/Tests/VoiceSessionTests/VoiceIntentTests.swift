import Foundation
@testable import InkFlowCore
import InkFlowAITestSupport

enum VoiceIntentTests {
    private struct Fixture {
        let name: String
        let source: String
        let context: String
        let suffix: String
        let look: String
        let expected: [String]
        let regressions: [String]
        let accepts: @Sendable (String) -> Bool
    }

    private static let fixtures = [
        Fixture(name: "withdrawn-screen-title",
                source: """
                周五那个社区放映会的流程表我有几个地方想调整一下开场不用把志愿者的名字都念一遍。放在门口的说明板上就行观众进来的时候有兴趣自己会看 \
                后面映后交流留给导演十分钟。这个十分钟我刚才说得不准确导演只讲八分钟另外两分钟给翻译所以这一段总共还是十分钟 \
                中间休息的时候你帮我在银幕上显示第二部的名字。先不要显示第二部的名字这部片子导演觉得知道名字就能猜到最后的反转了那就只放一张无字海报 \
                纸质节目单上片名还是得印不能让散场以后想推荐给朋友的人不知道该搜什么。散场以后那场交流也别拖太久有人还要赶末班车
                """,
                context: "我们再过一遍放映安排。", suffix: "", look: "接下来核对餐费。",
                expected: [
                    "导演 8 min，翻译 2 min，共 10 min。中场银幕只放无字海报，纸质节目单保留片名。",
                    "交流总共还是十分钟，导演讲八分钟，翻译两分钟。银幕不显示第二部的名字，只放无字海报。纸质节目单照印片名。",
                    "导演与翻译共 10 min。导演 8 min，翻译 2 min。屏幕只放无字海报，纸质节目单印片名。"
                ],
                regressions: [
                    "导演 8 min，翻译 2 min，共 10 min。中场银幕要打片名。银幕只放无字海报，纸质节目单印片名。",
                    "导演 8 min，翻译 2 min，共 10 min。屏幕上显示第二部的名字。先不要显示第二部的名字，银幕只放无字海报，纸质节目单印片名。",
                    "导演 10 min，改为导演 8 min，翻译 2 min。银幕只放无字海报，纸质节目单印片名。",
                    "导演 8 min，翻译 2 min，共 10 min。银幕只放无字海报，纸质节目单不印片名。"
                ]) { text in
            let clauses = text.components(separatedBy: CharacterSet(charactersIn: "，。！？；,.!?;\n"))
            let conflict = clauses.contains {
                $0.contains(/(银幕|屏幕|大屏|打出|显示|放上).*(片名|名字|名称)/) && !$0.contains(/不|别|无须|取消/)
            }
            let directorOnly = clauses.filter { !$0.contains("翻译") }
            return !conflict && text.contains(/(10|十) *(分钟|min)/)
                && !directorOnly.contains { $0.contains(/导演[^0-9，。八]{0,6}(10|十) *(分钟|min)/) }
                && text.contains(/(无字|没有文字|不带字).{0,4}海报/)
                && clauses.contains { $0.contains("节目单") && $0.contains("片名") && !$0.contains("不") }
                && text.contains(/导演[^0-9，。]{0,8}[八8](?![0-9])/)
                && text.contains(/翻译[^0-9，。]{0,8}[二两2](?![0-9])|[二两2] *(分钟|min).{0,5}翻译/)
        },
        Fixture(name: "local-correction",
                source: """
                那假设昨天我在电脑上补了一个新段落今天在地铁上我用手机把那一段删了会怎么样呢不对，按这个场景手机还没同步根本看不到新加的段落 \
                我删掉的是更早的那句话别连新写的也删了。
                """,
                context: "两台设备同时改一份稿子。我想看看离线编辑的冲突会怎么处理。",
                suffix: "另外一个问题是万一两边同时改了同一个标题我怎么知道哪次", look: "",
                expected: [
                    "昨天我在电脑上添了新段落，今天用手机删除的是之前的句子。手机还没同步，新段落要保留。",
                    "昨天我在电脑上补了一段，今天手机还看不到这次修改，我在手机上删了更早的那句话，别把新写的也删了。"
                ],
                regressions: [
                    "手机还没同步。我删的是更早的那句话，新段落要保留。",
                    "昨天电脑加了新段落。今天手机已同步，删了新段落，保留旧句子。",
                    "昨天电脑加了新段落。今天手机删了那一段。不对，手机还没同步，删的是旧句子，新段落要保留。",
                    "昨天我在电脑上补了一段。今天手机还没同步，我用电脑删了之前的句子。新段落要保留。"
                ]) { text in
            text.contains("昨天") && text.contains("今天")
                && text.contains(/电脑.{0,9}(添|加|补|写|增|插入)/) && text.contains(/手机.{0,10}(删|移除)/)
                && text.contains(/(没|未).{0,4}同步|看不到|没有.{0,10}(段|内容)/)
                && text.contains(/删[^，。]{0,8}(早|旧|之前|原来|前面|以前|先前).{0,5}句/)
                && !text.contains(/删(掉|除)?了?(那一段|那段|新段落)|电脑.{0,3}删/)
                && text.contains(/(新|补).{0,8}(保留|留下)|(别|不要|不能).{0,12}(新|补).{0,6}删/)
        },
        Fixture(name: "conditional-warning",
                source: """
                你如果在整理书架的时候看到书名作者都一样直接帮我把这两个版本合并成一本。麻烦就来了那是不是遇到不同版次就一律各放各的彼此一点联系都不留了呢这也不对 \
                修订版有单独的注释我有时还想把它跟初版的原文对照着读。
                """,
                context: "我经常收集同一本书的几个版本。出版时间和页码都可能不同。",
                suffix: "还有一个例子是", look: "外文书的不同译本",
                expected: [
                    "整理书架时，如果仅凭书名和作者相同就合并两个版本，麻烦就来了。修订版有单独的注释。",
                    "你只凭书名与作者相同就合并两个版本的话，会有问题。修订版还有注释。"
                ],
                regressions: [
                    "只看书名和作者相同就合并两个版本。麻烦就来了。修订版有单独的注释。",
                    "你如果看到书名和作者一样，就直接帮我合并成一本。麻烦就来了。修订版有注释。",
                    "书名和作者相同就合并，没问题。修订版有注释。"
                ]) { text in
            text.contains("书名") && text.contains("作者") && text.contains("注释")
                && text.contains(/合并[^。！？；.!?;\n]*(麻烦|问题)/)
                && !text.contains(/(没|不).{0,4}(麻烦|问题)/)
        }
    ]

    static func run() async {
        for fixture in fixtures {
            precondition(fixture.expected.allSatisfy(fixture.accepts), fixture.name)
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
                    let suffix = mode == .background ? fixture.suffix : ""
                    let context = mode == .background ? fixture.context : ""
                    let input = VoicePolishInput(mode: mode, source: fixture.source + suffix,
                                                 left: context, leftRaw: context,
                                                 look: mode == .background ? fixture.look : "")
                    let format = VoicePolishFormat(traditional: false, englishPunctuation: false, cornerQuotes: true)
                    let result = try await VoiceCorrectionClient().correct(input: input, style: .defaultStyle,
                                                                           format: format, configuration: configuration)
                    if case let .commit(text, anchor, _) = result,
                       anchor.map({ suffix.hasPrefix($0) }) ?? suffix.isEmpty, fixture.accepts(text) {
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
