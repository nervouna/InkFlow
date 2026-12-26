@testable import InkFlowRime
import InputMethodKit
@testable import InkFlowCore
import InkFlowTestSupport

extension ControllerTests {
    @MainActor static func documentContext(settings: IFSettings) throws {
        let prefix = "非常感"
        let client = RecordingClient(document: prefix)
        let controller = InkFlowInputController(server: nil, delegate: nil, client: client,
            settings: settings, settingsWindow: IFSettingsWindowController(settings: settings),
            secureInput: { false })!
        let engine = controller.engine!

        func key(_ code: UInt16, _ text: String = "") {
            check(controller.handle(keyEvent(code, text), client: client))
        }
        func compose(_ input: String, after text: String) {
            client.document = text
            client.mark = NSRange(location: NSNotFound, length: 0)
            client.selection = NSRange(location: text.utf16.count, length: 0)
            client.requests.removeAll()
            for character in input { key(0, String(character)) }
            check(controller.candidates(nil) as? [String] == engine.snapshot().candidates)
        }
        func pages(after text: String) -> [String] {
            compose("xie", after: text)
            let first = engine.snapshot().candidates
            check(first.count == settings.candidateCount)
            var all = first
            for page in 0..<1000 {
                key(121)
                let next = engine.snapshot()
                if next.page == page { break }
                check(next.page == page + 1)
                all += next.candidates
            }
            for _ in 0..<engine.snapshot().page { key(116) }
            check(engine.snapshot().page == 0 && engine.snapshot().candidates == first)
            key(53)
            check(client.document == text && engine.snapshot().preedit.isEmpty)
            return all
        }

        check(settings.candidateCount == 5 && engine.candidateCount == 5)
        let legacy = IFEngine()!
        legacy.setPrecedingText(prefix)
        type(legacy, "xie")
        let oldPage = legacy.snapshot().candidates
        check(oldPage.count == 5 && !oldPage.contains("谢"))
        check(legacy.key(0xff56) && legacy.snapshot().candidates.first == "谢")
        legacy.clear()

        for count in [5, 3, 9] {
            settings.candidateCount = count
            let ranked = pages(after: prefix)
            check(ranked.first == "谢", "Expected 谢 first with \(count) candidates, got \(ranked.prefix(count))")
            check(client.requests == [NSRange(location: 0, length: 3)])
            let plain = pages(after: "")
            check(plain.sorted() == ranked.sorted(), "Every candidate stays reachable exactly as often")
            check(client.requests.isEmpty)
            if count == 5 { check(Array(plain.prefix(count)) == oldPage) }
        }
        settings.candidateCount = 5
        compose("xie", after: "完全无关")
        check(engine.snapshot().candidates == oldPage)
        key(53)
        compose("xie", after: "螃")
        check(engine.snapshot().candidates.first == "蟹")
        key(53)
        for (context, input, expected) in [("准备午", "can", "餐"), ("最新软", "jian", "件")] {
            compose(input, after: context)
            check(engine.snapshot().candidates.first == expected)
            key(53)
        }

        for mode in ["secure", "missing", "secure-during-read"] {
            compose("xie", after: prefix)
            check(engine.snapshot().candidates.first == "谢")
            key(53)
            let other = RecordingClient(document: prefix)
            other.contextAvailable = mode != "missing"
            var secure = mode == "secure"
            controller.secureInput = { secure }
            if mode == "secure-during-read" {
                other.substringResponse = { range in
                    secure = true
                    return (prefix, range)
                }
            }
            for letter in "xie" { check(controller.handle(keyEvent(0, String(letter)), client: other)) }
            check(other.requests.count == (mode == "secure" ? 0 : 1))
            check(engine.qualitySnapshot().precedingContext.isEmpty && engine.snapshot().candidates == oldPage, mode)
            check(controller.handle(keyEvent(53, ""), client: other))
            controller.secureInput = { false }
        }

        for mode in ["secure", "switch"] {
            compose("x", after: prefix)
            let target = mode == "secure" ? client : RecordingClient(document: "")
            controller.secureInput = { mode == "secure" }
            for letter in "ie" { check(controller.handle(keyEvent(0, String(letter)), client: target)) }
            check(engine.snapshot().candidates == oldPage && engine.qualitySnapshot().precedingContext.isEmpty,
                  "Unexpected context after \(mode) while composing: \(engine.snapshot().candidates)")
            check(controller.handle(keyEvent(53, ""), client: target))
            controller.secureInput = { false }
        }

        compose("xie", after: prefix)
        controller.secureInput = { true }
        controller.candidateSelectionChanged(NSAttributedString(string: "谢"))
        check(engine.qualitySnapshot().precedingContext.isEmpty && engine.snapshot().candidates.first == "谢")
        key(53)
        controller.secureInput = { false }

        weak var previous: RecordingClient?
        autoreleasepool {
            let temporary = RecordingClient(document: prefix)
            previous = temporary
            check(controller.handle(keyEvent(0, "x"), client: temporary))
            controller.refresh(nil)
        }
        check(previous == nil, "Ranking context cannot retain a released client")
        for letter in "ie" { check(controller.handle(keyEvent(0, String(letter)), client: nil)) }
        check(engine.snapshot().candidates == oldPage && engine.qualitySnapshot().precedingContext.isEmpty)
        check(controller.handle(keyEvent(53, ""), client: nil))

        compose("xie", after: prefix)
        let destination = RecordingClient(document: "")
        check(controller.handle(keyEvent(18, "1"), client: destination))
        check(destination.document == "谢", "Changing the client cannot remap a displayed number")

        compose("nia", after: "谢谢")
        check(engine.snapshot().candidates.first == "你啊")
        controller.candidateSelected(NSAttributedString(string: "你"))
        check(engine.snapshot().hasSelectedPrefix && engine.snapshot().preedit == "你a")
        key(53)
        check(engine.snapshot().preedit == "你", "Escape cancels the remaining raw input first")
        key(53)
        check(engine.snapshot().preedit.isEmpty && client.document == "谢谢")
        compose("zhefenoffer", after: prefix)
        check(engine.snapshot().candidates.contains("这份offer"))
        key(53)
        check(engine.snapshot().preedit.isEmpty, "Escape from mixed input: \(engine.snapshot())")
        for action in ["return", "secure-before-space", "space", "digit", "arrow", "panel"] {
            compose("xie", after: prefix)
            check(engine.snapshot().candidates.first == "谢" && engine.snapshot().highlight == 0)
            client.mutations.removeAll()
            switch action {
            case "return": key(36, "\r")
            case "secure-before-space":
                controller.secureInput = { true }
                key(49, " ")
                controller.secureInput = { false }
            case "space": key(49, " ")
            case "digit": key(18, "1")
            case "arrow":
                key(125)
                check(engine.snapshot().highlight == 1)
                key(126)
                key(49, " ")
            default: controller.candidateSelected(NSAttributedString(string: "谢"))
            }
            let expected = action == "return" ? "xie" : "谢"
            let insertions = client.mutations.filter { $0.hasPrefix("insert:") }
            check(client.document == prefix + expected && insertions == ["insert:" + expected],
                  "\(action) document \(client.document ?? "") mutations \(client.mutations)")
            check(client.requests.count == 1)
        }

        let phrase = try settings.saveCustomPhrase(code: "xie", text: "自定义短语")
        compose("xie", after: prefix)
        check(engine.snapshot().candidates.first == phrase.text)
        key(49, " ")
        check(client.document == prefix + phrase.text)
        try settings.deleteCustomPhrase(id: phrase.id)
        print("PASS controller document context: 谢 moves from 6 to 1, 3/5/9 paging, isolation and selection")
    }
}
