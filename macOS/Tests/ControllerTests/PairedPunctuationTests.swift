import AppKit
@testable import InkFlowDomain
@testable import InkFlowCore
@testable import InkFlowRime
import InkFlowTestSupport

extension ControllerTests {
    @MainActor private static func imkEditing(settings: IFSettings) {
        let unavailable = NSRange(location: NSNotFound, length: NSNotFound)
        let client = RecordingClient(document: "f(文")
        let controller = InkFlowInputController(server: nil, delegate: nil, client: client, settings: settings,
            settingsWindow: IFSettingsWindowController(settings: settings), secureInput: { false })!
        for (key, code) in [(")", 29), ("{", 33), ("{", 33), ("}", 30), ("}", 30)] {
            client.mark = unavailable
            check(controller.handle(keyEvent(UInt16(code), key, .shift), client: client))
        }
        check(client.insertions.count == 5)
        let delimiters = client.document ?? ""
        client.mark = unavailable
        for letter in "nihao" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
        client.reportedSelection = client.mark
        check(controller.handle(keyEvent(51, "\u{7f}", .option), client: client))
        let state = controller.engine!.snapshot()
        check(delimiters == "f(文)「『』」" && state.preedit == "ni",
              "IMK delimiters \(delimiters), preedit \(state.preedit)")
        check(client.document == delimiters + "ni" && client.insertions.count == 5)
        check(controller.handle(keyEvent(53, ""), client: client))
    }

    @MainActor static func pairedPunctuation() throws {
        for engine in IFEngine.liveSessions {
            engine.clear()
            _ = engine.takeCommit()
        }
        let isolated = IsolatedSettings()
        defer { isolated.cleanup() }
        let settings = isolated.settings
        imkEditing(settings: settings)
        reentrantPunctuation(settings: settings)
        quoteReuse(settings: settings)
        let controller = InkFlowInputController(server: nil, delegate: nil, client: nil, settings: settings,
            settingsWindow: IFSettingsWindowController(settings: settings), secureInput: { false })!
        let engine = controller.engine!

        func press(_ client: RecordingClient, _ key: String, _ expected: String) {
            let event: NSEvent = switch key {
            case ")": keyEvent(29, key, .shift)
            case "]": keyEvent(30, key)
            case "{": keyEvent(33, key, .shift)
            case "}": keyEvent(30, key, .shift)
            case ">": keyEvent(47, key, .shift)
            case "\"": keyEvent(39, key, .shift)
            case "'": keyEvent(39, key)
            default: preconditionFailure(key)
            }
            let start = client.mutations.count
            let before = client.document ?? ""
            check(controller.handle(event, client: client))
            let changes = Array(client.mutations.dropFirst(start))
            check(changes.count == 1 && changes[0].unicodeScalars.elementsEqual(("insert:" + expected).unicodeScalars),
                  "Expected \(expected) after \(before) on \(key), got \(changes)")
            check(client.mark.location == NSNotFound && engine.snapshot().preedit.isEmpty)
        }
        func insert(_ prefix: String, _ key: String, _ expected: String) {
            let client = RecordingClient(document: prefix)
            press(client, key, expected)
            check(client.document == prefix + expected && client.insertions.count == 1)
            check(client.selection == NSRange(location: (prefix + expected).utf16.count, length: 0))
        }

        let unavailable = NSRange(location: NSNotFound, length: NSNotFound)
        for (text, key, result) in [("「外", "{", "『"), ("f(文", ")", ")")] {
            let pasted = RecordingClient(document: text)
            pasted.mark = unavailable
            press(pasted, key, result)
            check(pasted.document == text + result)
            check(pasted.requests == [NSRange(location: 0, length: text.utf16.count)])
        }
        let malformed = RecordingClient(document: "f(")
        for mark in [NSRange(location: NSNotFound, length: 1), NSRange(location: 1, length: NSNotFound),
                     NSRange(location: -1, length: 0)] {
            malformed.mark = mark
            check(IFPrecedingText.read(from: malformed, ownsMarkedText: false, secureInput: false).isEmpty)
        }
        check(malformed.requests.isEmpty)

        let pairs = [
            (")", "()（）﹙﹚︵︶｟｠⁽⁾₍₎❨❩❪❫⟮⟯⦅⦆⸨⸩⹙⹚⹛⹜⹢⹣༺༻༼༽﴾﴿"),
            ("]", "[]［］【】〔〕〖〗〘〙〚〛﹝﹞︗︘︹︺︻︼﹇﹈⁅⁆⌈⌉⌊⌋❲❳⟦⟧⟬⟭⦇⦈⦉⦊⦋⦌⦍⦐⦏⦎⦗⦘⸢⸣⸤⸥⸦⸧⹕⹖⹗⹘⸂⸃⸄⸅⸉⸊⸌⸍⸜⸝⸠⸡"),
            ("}", "{}｛｝「」『』｢｣﹛﹜︷︸﹁﹂﹃﹄❴❵⟅⟆⦃⦄⧘⧙⧚⧛"),
            (">", "<>＜＞﹤﹥《》〈〉«»‹›︽︾︿﹀᚛᚜〈〉❬❭❮❯❰❱⟨⟩⟪⟫⦑⦒⦓⦔⦕⦖⧼⧽"),
            ("\"", "\"\"＂＂“”〝〞❝❞„“‟”⹂”🙶🙷❠❝🙸🙶"),
            ("'", "''＇＇‘’❛❜‚‘‛’❟❛")
        ]
        var count = 0
        for (key, pairs) in pairs {
            var scalars = pairs.unicodeScalars.makeIterator()
            while let left = scalars.next() {
                let right = scalars.next()!
                count += 1
                insert(String(left) + "😀文", key, String(right))
            }
        }
        check(count == 105, "Checked \(count) pairs")
        for (left, right) in [("﴾", "﴿"), ("﴿", "﴾")] {
            let nested = RecordingClient(document: "f(" + left + "文")
            press(nested, ")", right)
            press(nested, ")", ")")
            check(nested.document == "f(" + left + "文" + right + ")" && nested.insertions.count == 2)
        }
        insert("『〝字〟", "}", "』")
        for (text, key, expected) in [
            ("他说\"你好", "\"", "\""), ("『他说‘好’后", "}", "』"), ("他说'API", "'", "'"),
            ("『使用‘Swift’开发", "}", "』"), ("『使用don’t测试", "}", "』"),
            ("『使用don't测试", "}", "』"), ("『身高5'10\"", "}", "』"),
            ("f(‘文’后", ")", ")"), ("「外『‘I’m’后", "}", "』"),
            ("f([x]", ")", ")"), ("f([x)", ")", "）"), ("f([x", ")", "）"), ("[【x】", "]", "]"),
            ("abc[字］", "]", "】"), ("〔foo〔bar〕", "]", "〕"), ("〈《字》", ">", "〉"), ("<x\n", ">", "》"),
            ("「『文』", "{", "『"), ("「『文』", "}", "」"), ("「『字」", "}", "」"), ("「外(字", "{", "『"),
            ("「外\u{2029}文", "{", "「"), ("『\u{2028}文", "}", "」"), ("｢文", "}", "｣"),
            ("「外『内』外」", "{", "「"), ("「外『中「内」中』外", "}", "」"),
            ("{it's", "}", "}"), ("(5'10\"", ")", ")"), ("<don’t", ">", ">"),
            ("\"don't", "\"", "\""), ("'don’t", "'", "'"), ("‘don't", "'", "’")
        ] {
            insert(text, key, expected)
        }
        for content in ["API > 0", "1>0", "if (a > b)", "x >= 1", "API < 10", "A>B", "f<T>",
                        "a=>b", "C++ -> Rust",
                        "A＜B", "0＜1", "3 ＞ 2", "3 ﹤ 4", "B﹥A", "List<T>", "Map<Key, V>", "<div>",
                        "users’ API", "5’11”高", "5'11\"高", "A <= B", "n < 5 && n > 2"] {
            insert("「外『" + content, "}", "』")
            insert("「" + content, "{", "『")
        }
        insert("「外『<abc", "}", "」")
        insert("「外『<abc》", "}", "」")
        for prefix in ["f<T", "List<T", "Map<Key, V", "<div"] {
            insert(prefix, ">", ">")
        }
        insert("f＜T", ">", "＞")
        insert("f﹤T", ">", "﹥")
        insert("「外『<word>", "}", "』")
        let quoted = RecordingClient(document: "「外")
        for (key, expected) in [("{", "『"), ("{", "「"), ("}", "」"), ("}", "』"),
                                ("{", "『"), ("}", "』"), ("}", "」")] {
            press(quoted, key, expected)
        }
        check(quoted.document == "「外『「」』『』」")
        let wrapped = RecordingClient(document: String(repeating: "段", count: 40))
        func append(_ text: String) {
            wrapped.document = (wrapped.document ?? "") + text
            wrapped.selection = NSRange(location: wrapped.document!.utf16.count, length: 0)
        }
        press(wrapped, "{", "「")
        append("外")
        press(wrapped, "{", "『")
        append("中")
        press(wrapped, "{", "「")
        append("内")
        press(wrapped, "}", "」")
        append("中")
        press(wrapped, "}", "』")
        append("外")
        press(wrapped, "}", "」")
        check(wrapped.document!.hasSuffix("「外『中「内」中』外」"))
        let outside = "「" + String(repeating: "文", count: 125)
        let nested = RecordingClient(document: outside)
        press(nested, "{", "『")
        nested.document! += String(repeating: "长", count: 120)
        nested.selection = NSRange(location: nested.document!.utf16.count, length: 0)
        press(nested, "}", "』")
        press(nested, "}", "」")
        check(nested.document == outside + "『" + String(repeating: "长", count: 120) + "』」")
        let protected = RecordingClient(document: "『字")
        var becameSecure = false
        protected.substringResponse = { range in
            becameSecure = true
            return ("『字", range)
        }
        controller.secureInput = { becameSecure }
        press(protected, "}", "」")
        check(engine.qualitySnapshot().precedingContext.isEmpty)
        controller.secureInput = { false }
        let edited = RecordingClient(document: "「外『内』外」")
        edited.selection = NSRange(location: 4, length: 1)
        press(edited, "}", "』")
        check(edited.document == "「外『内』外」")
        edited.document = "「外内』外」"
        edited.selection = NSRange(location: 2, length: 0)
        press(edited, "{", "『")
        check(edited.document == "「外『内』外」")
        let first = RecordingClient(document: "「")
        let second = RecordingClient(document: "{")
        first.insertionCallback = { press(second, "}", "}") }
        press(first, "{", "『")
        first.insertionCallback = nil
        check(first.document == "「『" && second.document == "{}")
        let fill = String(repeating: "长", count: 253)
        let long = RecordingClient(document: "『" + fill + "😀")
        press(long, "}", "』")
        check(long.requests == [NSRange(location: 0, length: 256)])
        check(engine.qualitySnapshot().precedingContext.utf16.count <= IFPrecedingText.limit)
        insert("『" + fill + "😀字", "}", "」")
        let expanded = RecordingClient(document: "『" + fill + "😀字")
        expanded.substringResponse = { request in
            check(request == NSRange(location: 1, length: 256))
            return ("『" + fill + "😀字", NSRange(location: 0, length: 257))
        }
        press(expanded, "}", "」")
        let hidden = RecordingClient(document: "「外")
        hidden.contextAvailable = false
        press(hidden, "{", "「")
        let secure = RecordingClient(document: "『内")
        controller.secureInput = { true }
        press(secure, "}", "」")
        check(secure.requests.isEmpty)
        controller.secureInput = { false }
        let foreign = RecordingClient(document: "『内字")
        foreign.mark = NSRange(location: 2, length: 1)
        press(foreign, "}", "」")
        check(foreign.requests.isEmpty)
        settings.setInputOption(.cornerQuotes, enabled: false)
        insert("「外", "{", "{")
        insert("『中", "}", "}")
        settings.setInputOption(.cornerQuotes, enabled: true)
        print("PASS 105 punctuation pairs: 106 openers, mixed nesting, editing, security and bounded reads")

        func type(_ client: RecordingClient, _ text: String) {
            for letter in text { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
        }
        let selectedMark = RecordingClient(document: "f(")
        selectedMark.mark = unavailable
        type(selectedMark, "nihao")
        selectedMark.reportedSelection = selectedMark.mark
        press(selectedMark, ")", "你好)")
        check(selectedMark.document == "f(你好)" && selectedMark.insertions.count == 1)
        let comparison = RecordingClient(document: "「外『API > 0")
        type(comparison, "nihao")
        press(comparison, "}", "你好』")
        let partial = RecordingClient(document: "「外『")
        type(partial, "nihao")
        let index = engine.snapshot().candidates.firstIndex(of: "你")!
        check(controller.handle(keyEvent(0, String(index + 1)), client: partial))
        check(engine.snapshot().hasSelectedPrefix && engine.snapshot().preedit == "你hao")
        press(partial, "}", "你好』")
        check(partial.document == "「外『你好』" && partial.insertions.count == 1)
        let mixed = RecordingClient(document: "「")
        type(mixed, "nihao")
        press(mixed, "{", "你好『")
        type(mixed, "nihao")
        press(mixed, "}", "你好』")
        type(mixed, "nihao")
        press(mixed, "}", "你好」")
        check(mixed.document == "「你好『你好』你好」")
        let phrase = try settings.saveCustomPhrase(code: "dz", text: "示例）")
        let custom = RecordingClient(document: "f(")
        type(custom, "dz")
        check(engine.snapshot().candidates.first == phrase.text,
              "Custom phrase not applied: \(engine.snapshot())")
        check(controller.handle(keyEvent(49, " "), client: custom))
        check(custom.document == "f(示例）" && custom.insertions.count == 1)
        type(custom, "dz")
        press(custom, ")", "示例））")
        let delimited = RecordingClient(document: "f(")
        type(delimited, "dz")
        press(delimited, ")", "示例）)")
        try settings.deleteCustomPhrase(id: phrase.id)
        let shortTail = String(repeating: "字", count: 13) + "😀"
        let longTail = String(repeating: "字", count: 253) + "😀"
        let comparisons = String(repeating: "a < b ", count: 512)
        for (prefix, text, key, delimiter) in [
            ("f(", "（示例", ")", "）"), ("f（", "(示例", ")", ")"), ("", "(示例", ")", ")"),
            ("f(（", "文）", ")", ")"), ("「", "『内", "}", "』"), ("「外『", "内』", "}", "」"),
            ("「外『API >", "0", "}", "』"), ("「外『API <", "10", "}", "』"), ("「外『API", ">0", "}", "』"),
            ("", "「外", "{", "『"), ("「", "『内", "{", "「"), ("f(\n", "示例", ")", "）"),
            ("(", shortTail, ")", ")"), ("(", shortTail + "字", ")", "）"),
            ("『", longTail, "}", "』"), ("『", longTail + "字", "}", "」"),
            ("(", "😀" + shortTail, ")", "）"), ("", "(" + shortTail, ")", ")"),
            ("", "『" + longTail + "字", "}", "」"), ("", comparisons + "『内", "}", "』")
        ] {
            let saved = try settings.saveCustomPhrase(code: "dz", text: text)
            let space = RecordingClient(document: prefix)
            type(space, "dz")
            check(engine.snapshot().candidates.first == text)
            check(controller.handle(keyEvent(49, " "), client: space))
            check(space.document == prefix + text && space.insertions.count == 1)
            let client = RecordingClient(document: prefix)
            type(client, "dz")
            let reads = client.requests.count
            press(client, key, text + delimiter)
            check(client.document == prefix + text + delimiter && client.insertions.count == 1)
            check(client.requests.count == reads + (prefix.isEmpty ? 0 : 1))
            try settings.deleteCustomPhrase(id: saved.id)
        }
        let opening = try settings.saveCustomPhrase(code: "ni", text: "(é")
        for mode in ["secure", "unreadable", "malformed", "foreign"] {
            let unknown = RecordingClient(document: mode == "secure" ? "" : "字")
            type(unknown, "ni")
            let reads = unknown.requests.count
            switch mode {
            case "secure": controller.secureInput = { true }
            case "unreadable": unknown.contextAvailable = false
            case "malformed": unknown.substringResponse = { _ in ("字", NSRange(location: 0, length: 2)) }
            default: unknown.mark.length -= 1
            }
            press(unknown, ")", "(é）")
            let requested = mode == "unreadable" || mode == "malformed"
            check(unknown.requests.count == reads + (requested ? 1 : 0))
            controller.secureInput = { false }
        }
        let changed = RecordingClient(document: "f(")
        type(changed, "ni")
        let match = controller.prepareRankingContext(engine, client: changed, event: keyEvent(29, ")", .shift))
        for commit in ["(e\u{301}）", "(é", "(é。", "其他）"] {
            check(match?.replacingDelimiter(in: commit).unicodeScalars.elementsEqual(commit.unicodeScalars) == true)
        }
        check(controller.handle(keyEvent(53, ""), client: changed))
        let selected = RecordingClient(document: "f（")
        type(selected, "nihao")
        check(controller.handle(keyEvent(123, ""), client: selected))
        check(engine.snapshot().candidates.first == opening.text, "Prefix choice: \(engine.snapshot())")
        check(controller.handle(keyEvent(18, "1"), client: selected))
        check(engine.aiInputIdentity()?.selectedPrefix == opening.text, "Selected prefix: \(engine.snapshot())")
        press(selected, ")", "(é好)")
        try settings.deleteCustomPhrase(id: opening.id)
        let apostrophe = RecordingClient(document: "'")
        type(apostrophe, "ni")
        check(controller.handle(keyEvent(39, "'"), client: apostrophe))
        check(engine.qualitySnapshot().rawInput == "ni'" && apostrophe.insertions.isEmpty)
        check(controller.handle(keyEvent(53, ""), client: apostrophe))
        let paging = RecordingClient(document: "[")
        type(paging, "shi")
        check(controller.handle(keyEvent(30, "]"), client: paging))
        check(engine.snapshot().page == 1 && paging.insertions.isEmpty && paging.requests.count == 1)
        check(controller.handle(keyEvent(53, ""), client: paging))
        settings.setInputOption(.bracketPaging, enabled: false)
        type(paging, "nihao")
        press(paging, "]", "你好]")
        settings.setInputOption(.bracketPaging, enabled: true)
        for address in ["name@example.com", "www.example.com"] {
            let raw = RecordingClient(document: "f(")
            type(raw, address)
            check(engine.snapshot().candidates.isEmpty)
            let reads = raw.requests.count
            let reference = IFEngine()!
            for letter in address { check(reference.event(keyEvent(0, String(letter)))) }
            let close = keyEvent(29, ")", .shift)
            let handled = reference.event(close)
            if !handled && !reference.snapshot().preedit.isEmpty { reference.commit() }
            check(controller.handle(close, client: raw) == handled)
            check(raw.requests.count == reads && engine.snapshot() == reference.snapshot())
            let commit = reference.takeCommit()
            check(raw.document == "f(" + commit + reference.snapshot().preedit)
            if !engine.snapshot().preedit.isEmpty { check(controller.handle(keyEvent(53, ""), client: raw)) }
        }
        settings.setInputOption(.englishPunctuation, enabled: true)
        let english = RecordingClient(document: "『外")
        if !controller.handle(keyEvent(30, "}", .shift), client: english) {
            english.insertText("}", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        check(english.document == "『外}" && english.insertions.count == 1)
        settings.setInputOption(.englishPunctuation, enabled: false)
        print("PASS active punctuation: corner quotes, custom phrases, pinyin, bracket paging and raw addresses")
        pairedEditing(settings: settings)
    }

    @MainActor private static func pairedEditing(settings: IFSettings) {
        for action in ["resume", "keyboard", "click"] {
            let source = action == "resume" ? "call(「『" : "call(「『非常感"
            let client = RecordingClient(document: source)
            let controller = InkFlowInputController(server: nil, delegate: nil, client: client, settings: settings,
                settingsWindow: IFSettingsWindowController(settings: settings), secureInput: { false })!
            let engine = controller.engine!
            func type(_ text: String) {
                for letter in text { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
            }
            type(action == "resume" ? "nihao" : "xiexie")
            check(controller.handle(keyEvent(51, "\u{7f}", .option), client: client))
            let selected: String
            if action == "resume" {
                check(engine.qualitySnapshot().rawInput == "ni")
                type("hao")
                check(controller.handle(keyEvent(49, " "), client: client))
                selected = "你好"
            } else {
                check(engine.qualitySnapshot().rawInput == "xie")
                check(engine.snapshot().candidates.prefix(2) == ["写", "谢"],
                      "\(action) candidates after delete: \(engine.snapshot())")
                check(controller.handle(keyEvent(121, ""), client: client))
                check(engine.snapshot().page == 1)
                selected = engine.snapshot().candidates[0]
                check(selected != "谢")
                if action == "keyboard" {
                    check(controller.handle(keyEvent(18, "1"), client: client))
                } else {
                    controller.candidateSelected(NSAttributedString(string: selected))
                }
            }
            check(client.document == source + selected && client.insertions.count == 1)
            check(client.requests.count == 1)
            if action == "keyboard" { engine.key(0xff08) }
            for key in ["}", "}", ")"] {
                check(controller.handle(keyEvent(key == ")" ? 29 : 30, key, .shift), client: client))
            }
            check(client.document == source + selected + "』」)" && client.insertions.count == 4)
            check(controller.candidates(nil).isEmpty && engine.snapshot().preedit.isEmpty)
        }
        print("PASS paired editing: syllable delete, second place, paging, digit or click and nested close")
    }

    @MainActor private static func reentrantPunctuation(settings: IFSettings) {
        for site in ["identifier", "selection", "mark", "text", "insertion"] {
            for mode in ["idle", "composing", "nested"] {
                let a = RecordingClient(document: "「甲『")
                let b = RecordingClient(document: "乙（")
                let controller = InkFlowInputController(server: nil, delegate: nil, client: a, settings: settings,
                    settingsWindow: IFSettingsWindowController(settings: settings), secureInput: { false })!
                let engine = controller.engine!
                controller.activateServer(a)
                if mode == "composing" {
                    for letter in "shi" { check(controller.handle(keyEvent(0, String(letter)), client: a)) }
                }
                var first: String?
                var second: String?
                func switchClient() {
                    a.testBundleIdentifierProvider = nil
                    a.onSelectedRange = nil
                    a.onMarkedRange = nil
                    a.substringResponse = nil
                    a.insertionCallback = nil
                    if mode != "nested" {
                        controller.deactivateServer(a)
                        controller.activateServer(b)
                    }
                    for letter in "nihao" { check(controller.handle(keyEvent(0, String(letter)), client: b)) }
                    first = a.document
                    second = b.document
                    check(engine.qualitySnapshot().rawInput == "nihao")
                }
                switch site {
                case "identifier":
                    a.testBundleIdentifierProvider = {
                        switchClient()
                        return a.testBundleID
                    }
                case "selection": a.onSelectedRange = switchClient
                case "mark": a.onMarkedRange = switchClient
                case "text":
                    a.substringResponse = { range in
                        switchClient()
                        return ("「甲『", range)
                    }
                default: a.insertionCallback = switchClient
                }
                check(controller.handle(keyEvent(30, "}", .shift), client: a))
                check(first != nil && a.document == first && second == b.document && b.insertions.isEmpty,
                      "Stale punctuation at \(site), mode: \(mode)")
                check(engine.qualitySnapshot().rawInput == "nihao")
                check(controller.handle(keyEvent(49, " "), client: b))
                check(a.document == first && b.document == "乙（你好" && b.insertions.count == 1)
            }
        }
        print("PASS punctuation reentry: a new client keeps its own composition and commits once")
    }

    @MainActor private static func quoteReuse(settings: IFSettings) {
        for (source, key, expected) in [("“文", "\"", "”“”"), ("‘字", "'", "’‘’"),
                                        ("他说\"文", "\"", "\"“”"), ("'API", "'", "'‘’"),
                                        ("", "\"", "“”“”"), ("", "'", "‘’‘’")] {
            let client = RecordingClient(document: source)
            let controller = InkFlowInputController(server: nil, delegate: nil, client: client, settings: settings,
                settingsWindow: IFSettingsWindowController(settings: settings), secureInput: { false })!
            for _ in expected {
                check(controller.handle(keyEvent(39, key, key == "'" ? [] : .shift), client: client))
            }
            check(client.document == source + expected && client.insertions.count == expected.count,
                  "Quote reuse \(source): \(client.document ?? "")")
        }
    }
}
