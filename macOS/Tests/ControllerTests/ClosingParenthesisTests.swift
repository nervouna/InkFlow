import AppKit
@testable import InkFlowCore
@testable import InkFlowRime
import InkFlowTestSupport

extension ControllerTests {
    @MainActor static func closingParentheses(settings: IFSettings) {
        let close = keyEvent(29, ")", .shift)
        let controller = InkFlowInputController(server: nil, delegate: nil, client: nil, settings: settings,
            settingsWindow: IFSettingsWindowController(settings: settings), secureInput: { false })!

        func insertClose(_ client: RecordingClient, expected: String, document: String, reads: Int = 1) {
            let mutations = client.mutations
            let requests = client.requests.count
            let anchor = client.mark.length > 0 ? client.mark.location : client.selection.location
            check(controller.handle(close, client: client))
            check(client.mutations == mutations + ["insert:" + expected] && client.document == document,
                  "Expected \(document) after a single close, got \(client.mutations)")
            check(client.requests.count == requests + reads && client.lengthReads == 0)
            if reads == 1 {
                check(client.requests.last == NSRange(location: max(0, anchor - 16), length: min(anchor, 16)))
            }
            check(controller.candidates(nil).isEmpty)
        }

        let limit = String(repeating: "字", count: 15)
        for (text, expected) in [("call(中文", ")"), ("方案（API", "）"), ("call(😀", ")"),
                                 ("https://a/b(c", ")"), ("(（a(b)）", ")"), ("（(a)", "）"),
                                 ("(a)（b）", "）"), ("无括号", "）"), ("(a\nb", "）"), ("(a\u{2028}b", "）"),
                                 ("((a）", "）"), ("(" + limit, ")"), ("(" + limit + "字", "）")] {
            let client = RecordingClient(document: text)
            insertClose(client, expected: expected, document: text + expected)
            check(client.selectedRangeReads == 1 && client.markedRangeReads == 1)
        }

        let expanded = "(" + limit + "字"
        let overlong = RecordingClient(document: expanded)
        overlong.substringResponse = { _ in (expanded, NSRange(location: 0, length: 17)) }
        insertClose(overlong, expected: "）", document: expanded + "）")

        let nested = RecordingClient(document: "call(方案（API")
        check(controller.handle(modifierEvent(56, .shift), client: nested))
        insertClose(nested, expected: "）", document: "call(方案（API）")
        insertClose(nested, expected: ")", document: "call(方案（API）)")
        check(!controller.handle(modifierEvent(56), client: nested) && !controller.engine!.asciiMode)

        let selected = RecordingClient(document: "f(字（尾")
        selected.selection = NSRange(location: 3, length: 1)
        insertClose(selected, expected: ")", document: "f(字)尾")
        check(selected.selection == NSRange(location: 4, length: 0))

        let unreadable = RecordingClient(document: "f(字")
        unreadable.contextAvailable = false
        insertClose(unreadable, expected: "）", document: "f(字）")
        let malformed = RecordingClient(document: "f(字")
        malformed.substringResponse = { _ in ("f(字", NSRange(location: 0, length: 2)) }
        insertClose(malformed, expected: "）", document: "f(字）")
        let foreign = RecordingClient(document: "f(字")
        foreign.mark = NSRange(location: 2, length: 1)
        insertClose(foreign, expected: "）", document: "f(）", reads: 0)
        let secure = RecordingClient(document: "f(密")
        var isSecure = true
        controller.secureInput = { isSecure }
        insertClose(secure, expected: "）", document: "f(密）", reads: 0)
        check(secure.selectedRangeReads == 0 && secure.markedRangeReads == 0)
        let transition = RecordingClient(document: "f(变")
        isSecure = false
        transition.substringResponse = { range in
            isSecure = true
            return ("f(变", range)
        }
        insertClose(transition, expected: "）", document: "f(变）")
        isSecure = false

        let first = RecordingClient(document: "f(字")
        let second = RecordingClient(document: "（字")
        first.insertionCallback = {
            insertClose(second, expected: "）", document: "（字）")
        }
        insertClose(first, expected: ")", document: "f(字)")
        first.insertionCallback = nil
        controller.commitComposition(second)
        check(second.mutations == ["insert:）"] && first.mutations == ["insert:)"])

        let source = RecordingClient(document: "f(字")
        let other = RecordingClient(document: "B")
        source.testBundleIdentifierProvider = {
            if source.bundleIdentifierReads == 2 {
                source.testBundleIdentifierProvider = nil
                controller.commitComposition(other)
            }
            return source.testBundleID
        }
        insertClose(source, expected: ")", document: "f(字)")
        source.testBundleIdentifierProvider = nil
        check(source.bundleIdentifierReads == 1 && other.document == "B" && other.mutations.isEmpty,
              "No second identity lookup can route an undelivered close to another client")

        let protected = RecordingClient(document: "f(密")
        protected.testBundleIdentifierProvider = {
            if protected.bundleIdentifierReads == 2 { isSecure = true }
            return protected.testBundleID
        }
        insertClose(protected, expected: ")", document: "f(密)")
        protected.testBundleIdentifierProvider = nil
        check(!isSecure && protected.bundleIdentifierReads == 1)

        let late = RecordingClient(document: "f(晚")
        controller.secureInput = {
            let current = isSecure
            if !late.requests.isEmpty { isSecure = true }
            return current
        }
        insertClose(late, expected: "）", document: "f(晚）")
        check(isSecure)
        controller.secureInput = { false }

        let composing = RecordingClient(document: "f(")
        for letter in "nihao" { check(controller.handle(keyEvent(0, String(letter)), client: composing)) }
        check(composing.requests.count == 1)
        insertClose(composing, expected: "你好)", document: "f(你好)")

        let modes = RecordingClient(document: "（字")
        IFEngine.personalDataSuspended = true
        check(!controller.handle(close, client: modes) && modes.requests.isEmpty && modes.mutations.isEmpty)
        IFEngine.personalDataSuspended = false
        for modifier in [NSEvent.ModifierFlags.command, .control, .option] {
            check(!controller.handle(keyEvent(29, ")", [.shift, modifier]), client: modes))
        }
        controller.toggleInputMode(nil)
        check(!controller.handle(close, client: modes) && modes.mutations.isEmpty)
        controller.toggleInputMode(nil)
        controller.toggleEnglishPunctuation(nil)
        defer { controller.toggleEnglishPunctuation(nil) }
        let handled = controller.handle(close, client: modes)
        if !handled { modes.insertText(")", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        check(modes.document == "（字)" && modes.mutations == ["insert:)"])
        print("PASS controller closing parentheses: nesting, bounded reads, selection, secure input, clients and modes")
    }
}
