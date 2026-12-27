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
        let unavailable = NSRange(location: NSNotFound, length: NSNotFound)

        func key(_ code: UInt16, _ text: String = "") {
            check(controller.handle(keyEvent(code, text), client: client))
        }
        func compose(_ input: String, after text: String, imkRanges: Bool = false) {
            client.document = text
            client.mark = imkRanges ? unavailable : NSRange(location: NSNotFound, length: 0)
            client.selection = NSRange(location: text.utf16.count, length: 0)
            client.requests.removeAll()
            for character in input { key(0, String(character)) }
            check(controller.candidates(nil) as? [String] == engine.snapshot().candidates)
        }
        func pages(after text: String, imkRanges: Bool = false) -> [String] {
            compose("xie", after: text, imkRanges: imkRanges)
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
            legacy.setCandidateCount(count)
            legacy.setPrecedingText(prefix)
            type(legacy, "xie")
            var expected = legacy.snapshot().candidates
            legacy.clear()
            if count < 9 {
                check(!expected.contains("谢"))
                expected.removeLast()
                expected.insert("谢", at: 1)
            }
            let ranked = pages(after: prefix)
            check(Array(ranked.prefix(count)) == expected,
                  "Expected \(expected) with \(count) candidates, got \(ranked.prefix(count))")
            check(client.requests == [NSRange(location: 0, length: 3)])
            check(pages(after: prefix, imkRanges: true) == ranked, "IMK paging with \(count) candidates")
            check(client.requests == [NSRange(location: 0, length: 3)])
            let plain = pages(after: "")
            check(plain.sorted() == ranked.sorted(), "Every candidate stays reachable exactly as often")
            check(client.requests.isEmpty)
            if count == 5 { check(Array(plain.prefix(count)) == oldPage) }
        }
        settings.candidateCount = 3
        legacy.setCandidateCount(3)
        legacy.setPrecedingText("便")
        type(legacy, "xie")
        check(legacy.snapshot().candidates == ["鞋", "写", "些"])
        legacy.clear()
        let lastSlot = pages(after: "便")
        check(Array(lastSlot.prefix(3)) == ["鞋", "血", "写"], "Keep the old leader from native slot three")
        check(lastSlot.sorted() == pages(after: "").sorted())

        settings.candidateCount = 5
        legacy.setCandidateCount(5)
        legacy.startDocumentContext(prefix)
        type(legacy, "xie")
        check(legacy.snapshot().candidates.first == "谢", "The explicit first-place API stays available")
        legacy.clear()
        compose("xie", after: "完全无关")
        check(engine.snapshot().candidates == oldPage)
        key(53)
        for action in ["forget", "end", "home", "page"] {
            compose("xie", after: prefix)
            let original = engine.snapshot().candidates
            if action == "forget" || action == "page" {
                key(121)
                if action == "forget" {
                    controller.candidateSelectionChanged(NSAttributedString(string: "斜"))
                    check(engine.snapshot().candidates[engine.snapshot().highlight] == "斜")
                    check(controller.handle(keyEvent(51, "\u{8}", .shift), client: client))
                    check(engine.snapshot().page == 1)
                }
                key(116)
                check(engine.snapshot().candidates == original, "\(action) return \(engine.snapshot())")
            }
            if action == "home" {
                key(115)
                check(engine.snapshot().cursor == 0)
            }
            key(119)
            check(engine.snapshot().candidates == original && engine.snapshot().cursor == 3,
                  "\(action) End at the existing caret must preserve the same page: \(engine.snapshot())")
            key(49, " ")
            check(client.document == prefix + "写")
            engine.key(0xff08)
        }
        compose("xie", after: "螃")
        check(engine.snapshot().candidates.prefix(2) == ["写", "蟹"])
        key(53)
        for (context, input, expected) in [("准备午", "can", "餐"), ("最新软", "jian", "件")] {
            compose(input, after: context)
            legacy.setPrecedingText(context)
            type(legacy, input)
            check(engine.snapshot().candidates.first == expected)
            check(engine.snapshot().candidates == legacy.snapshot().candidates)
            legacy.clear()
            key(53)
        }

        func checkBoundary(_ boundary: String, _ context: String, _ input: String, plain: [String], action: String) {
            compose(input, after: context)
            let shown = engine.snapshot().candidates
            check(context.isEmpty ? shown == plain : shown != plain)
            let target = boundary == "switch" ? RecordingClient(document: "") : client
            func send(_ code: UInt16, _ text: String = "") {
                check(controller.handle(keyEvent(code, text), client: target))
            }
            controller.secureInput = { boundary == "secure" }
            if boundary == "activate" { controller.activateServer(client) }
            send(119)
            check(engine.qualitySnapshot().precedingContext.isEmpty)
            check(engine.snapshot().candidates == shown, "\(boundary) End changed \(shown) to \(engine.snapshot())")
            controller.secureInput = { false }
            send(121)
            check(engine.snapshot().page == 1)
            send(116)
            check(engine.snapshot().page == 0 && engine.snapshot().candidates == shown, boundary)
            if action == "edit" {
                send(51, "\u{8}")
                send(0, String(input.suffix(1)))
                check(engine.snapshot().candidates == plain && engine.qualitySnapshot().precedingContext.isEmpty,
                      "\(boundary) cannot revive the old order after an edit")
                send(53)
                return
            }
            target.mutations.removeAll()
            if action == "space" { send(49, " ") }
            else { send(19, "2") }
            let expected = action == "space" ? shown[0] : shown[1]
            check(target.mutations == ["insert:" + expected], "\(boundary) \(action) must select \(expected)")
            engine.key(0xff08)
        }

        for (count, context, input) in [(5, "准备午", "can"), (3, "便", "xie"), (5, prefix, "xie"), (5, "", "can")] {
            settings.candidateCount = count
            compose(input, after: "")
            let plain = engine.snapshot().candidates
            key(53)
            for boundary in ["secure", "switch", "activate"] {
                for action in ["edit", "space", "digit"] {
                    checkBoundary(boundary, context, input, plain: plain, action: action)
                }
            }
        }
        for (count, context, page, winner) in [(9, "装", 1, "卸"), (3, "便", 3, "携")] {
            settings.candidateCount = count
            compose("xie", after: context)
            for _ in 0..<page { key(121) }
            let later = engine.snapshot().candidates
            check(later.first == winner, "Expected \(winner) on page \(page + 1): \(later)")
            controller.secureInput = { true }
            key(116)
            controller.secureInput = { false }
            key(121)
            check(engine.snapshot().candidates == later && engine.qualitySnapshot().precedingContext.isEmpty,
                  "Preserve the visible page \(later), got \(engine.snapshot())")
            key(49, " ")
            check(client.document == context + winner)
            engine.key(0xff08)
        }
        settings.candidateCount = 5

        for mode in ["secure", "missing", "secure-during-read"] {
            compose("xie", after: prefix)
            check(engine.snapshot().candidates.prefix(2) == ["写", "谢"])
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
        check(engine.qualitySnapshot().precedingContext.isEmpty)
        check(engine.snapshot().candidates.prefix(2) == ["写", "谢"] && engine.snapshot().highlight == 1)
        key(53)
        controller.secureInput = { false }

        compose("x", after: prefix)
        client.testClientID = nil
        controller.activateServer(client)
        key(0, "i")
        key(0, "e")
        check(engine.snapshot().candidates == oldPage && engine.qualitySnapshot().precedingContext.isEmpty)
        key(53)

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
        check(controller.handle(keyEvent(19, "2"), client: destination))
        check(destination.document == "谢", "Changing the client cannot remap a displayed number")
        engine.key(0xff08)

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
            check(engine.snapshot().candidates.prefix(2) == ["写", "谢"] && engine.snapshot().highlight == 0,
                  "\(action) requires a fresh candidate list, got \(engine.snapshot())")
            client.mutations.removeAll()
            switch action {
            case "return": key(36, "\r")
            case "secure-before-space":
                controller.secureInput = { true }
                key(49, " ")
                controller.secureInput = { false }
            case "space": key(49, " ")
            case "digit": key(19, "2")
            case "arrow":
                key(125)
                check(engine.snapshot().highlight == 1)
                key(49, " ")
            default: controller.candidateSelected(NSAttributedString(string: "谢"))
            }
            let expected = switch action {
            case "space", "secure-before-space": "写"
            case "return": "xie"
            default: "谢"
            }
            let insertions = client.mutations.filter { $0.hasPrefix("insert:") }
            check(client.document == prefix + expected && insertions == ["insert:" + expected],
                  "\(action) document \(client.document ?? "") mutations \(client.mutations)")
            check(client.requests.count == 1)
            engine.key(0xff08)
        }

        let phrase = try settings.saveCustomPhrase(code: "xie", text: "自定义短语")
        compose("xie", after: prefix)
        check(engine.snapshot().candidates.first == phrase.text)
        key(49, " ")
        check(client.document == prefix + phrase.text)
        try settings.deleteCustomPhrase(id: phrase.id)
        print("PASS controller document context: 写 stays first, 谢 moves from 6 to 2, 3/5/9 paging and isolation")
    }
}
