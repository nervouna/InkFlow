@testable import InkFlowCore
@testable import InkFlowRime
import InkFlowTestSupport
import InputMethodKit

extension ControllerTests {
    @MainActor static func deleteSyllable() {
        let isolated = IsolatedSettings()
        defer { isolated.cleanup() }
        let settings = isolated.settings
        let delete = keyEvent(51, "\u{7f}", .option)
        let repeated = keyEvent(51, "\u{7f}", .option, repeated: true)

        func session(_ text: String, store: QualityStore? = nil,
                     empty: Bool = false) -> (InkFlowInputController, RecordingClient) {
            let client = RecordingClient(document: empty ? "" : "A😀B")
            if !empty { client.selection = NSRange(location: 3, length: 0) }
            let controller = InkFlowInputController(server: nil, delegate: nil, client: client, settings: settings,
                settingsWindow: IFSettingsWindowController(settings: settings),
                qualityStore: store, secureInput: { false })!
            for letter in text { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
            return (controller, client)
        }

        func expect(_ controller: InkFlowInputController, _ client: RecordingClient, _ raw: String, caret: Int? = nil) {
            let state = controller.engine!.snapshot()
            let page = controller.engine!.qualitySnapshot()
            check(page.rawInput == raw && page.caret == (caret ?? raw.count),
                  "Expected \(raw), got \(page.rawInput) at \(page.caret): \(state)")
            check(client.document == "A😀\(state.preedit)B" && client.insertions.isEmpty)
            check(client.selection == NSRange(location: 3 + state.cursor, length: 0))
            check((controller.candidates(nil) as? [String]) == state.candidates)
        }

        let noText = NSRange(location: 0, length: 0)
        for empty in [true, false] {
            let (controller, client) = session("nihao", empty: empty)
            let mark = client.mark
            client.reportedSelection = mark
            client.substringResponse = { range in
                check(range == mark)
                return (nil, noText)
            }
            check(controller.handle(delete, client: client))
            check(controller.engine!.snapshot().preedit == "ni", "IMK omitted the selected composition at \(mark)")
            check(client.document == (empty ? "ni" : "A😀niB") && client.insertions.isEmpty)
        }
        for mode in ["partial", "unknown", "empty", "moved", "secure", "reentry", "switch", "reactivated"] {
            let (controller, client) = session("nihao")
            let previous = client.mutations
            client.reportedSelection = client.mark
            if mode == "reactivated" { controller.activateServer(client) }
            client.substringResponse = { range in
                switch mode {
                case "partial": return (nil, NSRange(location: range.location, length: 1))
                case "unknown": return (nil, NSRange(location: NSNotFound, length: 0))
                case "empty": return ("", noText)
                case "moved": client.mark.location += 1
                case "secure": controller.secureInput = { true }
                case "reentry": controller.activateServer(client)
                case "switch":
                    let other = RecordingClient(document: "other")
                    _ = controller.handle(modifierEvent(58, .option), client: other)
                    check(other.mutations.isEmpty)
                default: break
                }
                return (nil, noText)
            }
            check(controller.handle(delete, client: client))
            client.substringResponse = nil
            check(client.mutations == previous && client.insertions.isEmpty, mode)
            check(controller.engine!.qualitySnapshot().rawInput == "nihao")
        }
        print("PASS IMK omitted composition: stable selected mark only, with and without surrounding text")

        do {
            let (controller, client) = session("nihao")
            let other = RecordingClient(document: "other")
            check(controller.handle(delete, client: other))
            check(controller.handle(repeated, client: other))
            check(other.mutations.isEmpty)
            expect(controller, client, "nihao")
            let reads = client.requests.count
            client.reportedSelection = client.mark
            check(controller.handle(delete, client: client))
            check(client.requests.count == reads + 1 && client.requests.last == client.reportedSelection)
            expect(controller, client, "ni")
            client.reportedSelection = client.mark
            check(controller.handle(repeated, client: client))
            expect(controller, client, "")
            let mutations = client.mutations
            check(controller.handle(repeated, client: client))
            check(client.mutations == mutations && client.document == "A😀B")
        }
        do {
            let (controller, client) = session("nihaoma")
            check(controller.handle(keyEvent(123, ""), client: client))
            client.reportedSelection = client.mark
            check(controller.handle(delete, client: client))
            expect(controller, client, "nima", caret: 2)
        }
        for mode in ["partial", "unavailable", "foreign", "replaced", "unreadable", "moved", "secure",
                     "reentry", "adjusted"] {
            let (controller, client) = session("nihao")
            let previous = client.mutations
            let reads = client.requests.count
            client.reportedSelection = client.mark
            switch mode {
            case "partial": client.reportedSelection?.length -= 1
            case "unavailable": client.reportedSelection = NSRange(location: NSNotFound, length: NSNotFound)
            case "foreign": client.document = "A😀abcdefB"
            case "replaced":
                client.testBundleIdentifierProvider = {
                    client.testBundleIdentifierProvider = nil
                    client.document = "A😀abcdefB"
                    return client.testBundleID
                }
            case "unreadable": client.contextAvailable = false
            case "secure": controller.secureInput = { true }
            case "adjusted":
                client.substringResponse = { _ in ("ni hao", NSRange(location: 0, length: 6)) }
            default:
                client.substringResponse = { range in
                    if mode == "moved" {
                        client.reportedSelection = client.selection
                    } else {
                        controller.activateServer(client)
                    }
                    return ("ni hao", range)
                }
            }
            let expected = mode == "replaced" ? "A😀abcdefB" : client.document
            check(controller.handle(delete, client: client))
            client.substringResponse = nil
            check(client.document == expected && client.mutations == previous && client.insertions.isEmpty, mode)
            check(controller.engine!.qualitySnapshot().rawInput == "nihao")
            if mode == "secure" { check(client.requests.count == reads) }
        }
        print("PASS IMK selected preedit: caret, held delete, foreign mark, secure input and callback changes")

        do {
            let (controller, client) = session("nihao")
            let engine = controller.engine!
            let index = engine.snapshot().candidates.firstIndex(of: "你")!
            check(controller.handle(keyEvent(0, String(index + 1)), client: client))
            check(engine.snapshot().hasSelectedPrefix)
            check(engine.input(0xff08, modifiers: 4) && !engine.snapshot().hasSelectedPrefix)
            print("PASS native Control-Backspace reopens a selection")
        }
        do {
            let (controller, client) = session("nihaosh")
            let before = controller.engine!.snapshot()
            check(controller.handle(delete, client: client))
            let after = controller.engine!.snapshot()
            check(before.preedit == "ni hao s h" && after.preedit == "ni hao s")
            expect(controller, client, "nihaos")
        }
        do {
            let url = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("syllable.sqlite3")
            let store = QualityStore(url: url, engineVersion: IFEngine.version)
            let (controller, client) = session("nihaom", store: store)
            let engine = controller.engine!
            let before = engine.snapshot()
            expect(controller, client, "nihaom")
            check(before.preedit == "ni hao m")
            client.testIdentifierProvider = {
                check(engine.qualitySnapshot().rawInput == "nihaom", "No client lookup between edit and delivery")
                return client.testClientID
            }
            check(controller.handle(delete, client: client), "Option-Backspace must consume a partial tail")
            client.testIdentifierProvider = nil
            expect(controller, client, "nihao")
            let after = engine.snapshot()
            check(after.preedit == "ni hao" && after.candidates.first == "你好"
                  && after.candidates != before.candidates,
                  "Visible partial edit: \(before) -> \(after)")
            check(engine.qualityRecorder?.timingSnapshot?.keySamples.count == 7)
            check(controller.handle(delete, client: client))
            expect(controller, client, "ni")
            check(engine.snapshot().preedit == "ni" && engine.snapshot().candidates != after.candidates)
            check(engine.qualityRecorder?.timingSnapshot?.keySamples.count == 8)
            for letter in "hao" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
            check(controller.handle(keyEvent(49, " "), client: client))
            check(client.document == "A😀你好B" && client.insertions.count == 1)
            print("PASS Option-Backspace: \(before.preedit) -> \(after.preedit) -> ni, one key per edit")
        }
        do {
            let (controller, client) = session("nihao")
            controller.candidateSelectionChanged(NSAttributedString(string: "你"))
            let before = controller.engine!.snapshot()
            check(before.candidates[before.highlight] == "你")
            check(controller.handle(delete, client: client))
            expect(controller, client, "nihao")
            check(controller.engine!.snapshot() == before, "A prefix candidate cannot segment the remaining input")
        }
        do {
            let (controller, client) = session("ni'hao")
            check(controller.handle(delete, client: client))
            expect(controller, client, "ni'")
            check(controller.handle(keyEvent(51, "\u{8}"), client: client))
            expect(controller, client, "ni")
        }
        do {
            let (controller, client) = session("nihaoma")
            check(controller.handle(keyEvent(123, ""), client: client))
            expect(controller, client, "nihaoma", caret: 5)
            check(controller.handle(delete, client: client))
            expect(controller, client, "nima", caret: 2)
            check(controller.handle(repeated, client: client))
            expect(controller, client, "ma", caret: 0)
            check(controller.handle(repeated, client: client))
            expect(controller, client, "ma", caret: 0)
        }
        do {
            let (controller, client) = session("nihao")
            let engine = controller.engine!
            let index = engine.snapshot().candidates.firstIndex(of: "你")!
            check(controller.handle(keyEvent(0, String(index + 1)), client: client))
            let selected = engine.snapshot()
            check(selected.hasSelectedPrefix && selected.preedit.hasPrefix("你"))
            for letter in "ma" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
            check(controller.handle(delete, client: client))
            expect(controller, client, "nihao")
            check(engine.snapshot() == selected)
            for event in [delete, repeated] {
                check(controller.handle(event, client: client))
                expect(controller, client, "ni")
                check(engine.snapshot().preedit == "你" && engine.snapshot().hasSelectedPrefix)
            }
        }
        do {
            let (controller, client) = session("nihao")
            check(controller.handle(keyEvent(51, "\u{8}", .option), client: client))
            expect(controller, client, "ni")
            check(controller.handle(repeated, client: client))
            expect(controller, client, "")
            let marks = client.mutations
            check(controller.handle(repeated, client: client))
            check(controller.handle(keyEvent(51, "\u{7f}", repeated: true), client: client))
            check(!controller.handle(delete, client: client))
            check(!controller.handle(repeated, client: client))
            check(client.mutations == marks && client.document == "A😀B" && client.insertions.isEmpty)
        }
        do {
            let (controller, client) = session("nihao")
            let other = RecordingClient(document: "other")
            check(controller.handle(delete, client: client))
            let marks = client.mutations
            _ = controller.handle(repeated, client: other)
            check(other.mutations.isEmpty)
            let mark = client.mark
            client.mark = NSRange(location: NSNotFound, length: 0)
            check(controller.handle(delete, client: client))
            client.mark = mark
            controller.secureInput = { true }
            check(controller.handle(delete, client: client))
            controller.secureInput = { false }
            IFEngine.personalDataSuspended = true
            check(controller.handle(delete, client: client))
            IFEngine.personalDataSuspended = false
            check(client.mutations == marks)
            expect(controller, client, "ni")
            controller.deactivateServer(client)
            check(!controller.handle(repeated, client: client))
            check(!controller.handle(repeated, client: other) && other.mutations.isEmpty)
        }
        for changedRange in ["selection", "mark", "same-length mark"] {
            let (controller, client) = session("nihao")
            let original = client.document
            let mutations = client.mutations
            if changedRange == "mark" {
                client.onSelectedRange = {
                    client.onSelectedRange = nil
                    client.mark = NSRange(location: 0, length: 1)
                }
            } else {
                client.testBundleIdentifierProvider = {
                    client.testBundleIdentifierProvider = nil
                    if changedRange == "selection" {
                        client.mark = NSRange(location: NSNotFound, length: 0)
                        client.selection = NSRange(location: 0, length: 1)
                    } else {
                        client.mark.location = 0
                        client.selection.location = client.mark.length
                    }
                    return client.testBundleID
                }
            }
            check(controller.handle(delete, client: client))
            check(client.document == original && client.mutations == mutations && client.insertions.isEmpty,
                  "A changed \(changedRange) must prevent delivery: \(client.document ?? "")")
            check(controller.engine!.qualitySnapshot().rawInput == "nihao")
        }
        do {
            let (controller, client) = session("nihao")
            let other = RecordingClient(document: "other")
            client.testBundleIdentifierProvider = {
                client.testBundleIdentifierProvider = nil
                controller.deactivateServer(client)
                controller.activateServer(other)
                check(controller.handle(keyEvent(7, "x"), client: other))
                return client.testBundleID
            }
            check(controller.handle(delete, client: client))
            check(client.document == "A😀你好B" && other.document == "otherx")
            check(client.insertions.count == 1 && other.insertions.isEmpty)
            check(controller.engine!.qualitySnapshot().rawInput == "x")
        }
        print("PASS Option-Backspace: changed selection, replaced mark and reentrant client activation")
        do {
            let (controller, client) = session("nihao")
            check(settings.shortcuts.set(ShortcutBinding.recorded(from: delete)!, for: .inputMode))
            check(controller.handle(delete, client: client) && controller.engine!.requestedASCIIMode)
            expect(controller, client, "nihao")
        }
        print("PASS Option-Backspace: delimiter, caret, prefix, repeats, idle, focus, secure, disabled, shortcut")
    }
}
