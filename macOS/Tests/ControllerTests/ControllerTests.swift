@testable import InkFlowRime
@testable import InkFlowDomain
import InputMethodKit
@testable import InkFlowCore
import InkFlowNativeTestSupport
import InkFlowTestSupport

@MainActor
private final class RecordingInputStatusPresentation: InputStatusPresenting {
    private(set) var records: [(InputStatus, ObjectIdentifier?, Int)] = []
    private(set) var hideCount = 0

    func present(_ status: InputStatus, client: IMKTextInput?, characterIndex: Int) {
        records.append((status, client.map { ObjectIdentifier($0 as AnyObject) }, characterIndex))
    }

    func hide() { hideCount += 1 }
}

@MainActor
private final class RecordingThunderPresentation: ThunderPresenting {
    private(set) var records: [(ThunderBurst, ObjectIdentifier?, Int)] = []
    private(set) var hideCount = 0

    func burst(_ burst: ThunderBurst, client: IMKTextInput?, characterIndex: Int) {
        records.append((burst, client.map { ObjectIdentifier($0 as AnyObject) }, characterIndex))
    }

    func hide() { hideCount += 1 }
}

@MainActor
private final class RecordingThunderPanel: ThunderPanelPresenting {
    private(set) var bursts: [ThunderBurst] = []
    private(set) var caretRects: [NSRect] = []
    private(set) var hideCount = 0

    func burst(_ burst: ThunderBurst, at caretRect: NSRect) {
        bursts.append(burst)
        caretRects.append(caretRect)
    }

    func hide() { hideCount += 1 }
}

final class InputDiagnosticCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [InputDiagnosticRecord] = []
    func append(_ record: InputDiagnosticRecord) { lock.withLock { storage.append(record) } }
    var records: [InputDiagnosticRecord] { lock.withLock { storage } }
}

@main
struct ControllerTests {
    @MainActor static func main() throws {
        check(CommandLine.arguments.count == 3)
        let isolated = IsolatedSettings()
        defer { isolated.cleanup() }
        try IFEngine.start(shared: CommandLine.arguments[1], user: CommandLine.arguments[2])
        IFStubHeadlessControllerFramework()
        candidateWindowLevels(settings: isolated.settings)
        contextReading()
        closingParentheses(settings: isolated.settings)
        try documentContext(settings: isolated.settings)
        runCases(settings: isolated.settings)
        feedbackMenu(settings: isolated.settings)
        inputSettings(settings: isolated.settings)
        leftShiftSwitching(settings: isolated.settings)
        controlShortcuts(settings: isolated.settings)
        thunderMode(settings: isolated.settings)
        statusPanelPositioning()
        outsideCompositionClick(settings: isolated.settings)
        rawProtection(settings: isolated.settings)
        try customPhrases(settings: isolated.settings)
        try customPhraseFailure(settings: isolated.settings, user: CommandLine.arguments[2])
        contextReranking(settings: isolated.settings)
        compositionKeys()
        forgetCandidate()
        deleteSyllable()
        try pairedPunctuation()
        try deliveryAndRecovery(settings: isolated.settings, shared: CommandLine.arguments[1], user: CommandLine.arguments[2])
        try inputLifecycleDiagnostics(settings: isolated.settings, shared: CommandLine.arguments[1], user: CommandLine.arguments[2])
        IFEngine.stop()
        print("PASS controller: idle client unchanged, Escape clears owned mark once, commit inserts once without empty replacement, consecutive quotes and shifted punctuation")
    }

    @MainActor static func inputLifecycleDiagnostics(settings: IFSettings, shared: String, user: String) throws {
        let capture = InputDiagnosticCapture()
        let client = RecordingClient(document: "sentinel-private-input 拼音秘密 候选秘密")
        var reactivatedController: UUID?
        var deactivatedController: UUID?
        try InputDiagnostics.$observe.withValue({ capture.append($0) }) {
            let controller = InkFlowInputController(server: nil, delegate: nil, client: client,
                settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
            controller.activateServer(client)
            check(controller.handle(keyEvent(0, "n"), client: client))
            check(controller.handle(keyEvent(0, "i"), client: client))
            controller.commitComposition(client)
            check(controller.handle(keyEvent(0, "h"), client: client))
            check(controller.handle(keyEvent(0, "a"), client: client))
            controller.commitComposition(client)
            controller.deactivateServer(client)

            controller.activateServer(client)
            check(!controller.handle(keyEvent(123, ""), client: client))

            controller.activateServer(client)
            IFEngine.stop()
            check(!controller.handle(keyEvent(0, "sentinel-private-input"), client: client))
            check(!controller.handle(keyEvent(0, "sentinel-private-input"), client: client))
            try IFEngine.start(shared: shared, user: user)

            let reentrantClient = RecordingClient(document: "")
            let reentrant = InkFlowInputController(server: nil, delegate: nil, client: reentrantClient,
                settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
            reactivatedController = reentrant.inputDiagnostics.controller
            reentrant.activateServer(reentrantClient)
            var reactivated = false
            reentrantClient.onMutation = {
                guard !reactivated else { return }
                reactivated = true
                reentrantClient.onMutation = nil
                reentrant.deactivateServer(reentrantClient)
                reentrant.activateServer(reentrantClient)
                check(reentrant.handle(keyEvent(0, "i"), client: reentrantClient))
            }
            check(reentrant.handle(keyEvent(0, "n"), client: reentrantClient))
            reentrant.commitComposition(reentrantClient)

            let interruptClient = RecordingClient(document: "")
            let interrupted = InkFlowInputController(server: nil, delegate: nil, client: interruptClient,
                settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
            deactivatedController = interrupted.inputDiagnostics.controller
            interrupted.activateServer(interruptClient)
            var deactivated = false
            interruptClient.onMutation = {
                guard !deactivated else { return }
                deactivated = true
                interruptClient.onMutation = nil
                interrupted.deactivateServer(interruptClient)
            }
            check(interrupted.handle(keyEvent(0, "n"), client: interruptClient))
        }
        let records = capture.records
        let compositionStarts = records.filter { $0.event == .compositionBegan }
        let insertionStarts = records.filter { $0.event == .insertionIssued }
        let insertionReturns = records.filter { $0.event == .insertionReturned }
        check(compositionStarts.count >= 2 && insertionStarts.count >= 2,
              "Later ordinary compositions must remain visible after the first key")
        check(insertionStarts.count == insertionReturns.count)
        for issued in insertionStarts {
            check(insertionReturns.contains { $0.composition == issued.composition && $0.activation == issued.activation },
                  "Every returned insertion retains its original composition and activation")
        }
        check(records.filter { $0.event == .engineUnavailable }.count == 1,
              "Repeated unavailable keys cannot flood diagnostics")
        let arrivals = records.filter { $0.event == .firstKeyEntered }
        let completions = records.filter { $0.event == .firstKeyCompleted }
        let initialCompletions = Array(completions.prefix(3))
        check(initialCompletions.count == 3, "Each activation must retain exactly one first keyDown completion")
        check(initialCompletions[0].outcome == .handled && initialCompletions[0].reason == .rime &&
              initialCompletions[0].clientPresent == true && initialCompletions[0].markedTextUpdate == true,
              "Handled Rime input must report the editor delivery attempted by refresh")
        check(initialCompletions[1].outcome == .passThrough && initialCompletions[1].reason == .rime,
              "An unhandled Rime key must be distinguishable from missing callbacks")
        check(initialCompletions[2].outcome == .skipped && initialCompletions[2].reason == .engineUnavailable,
              "A received key while the existing engine session is unavailable must retain its gate")
        check(Set(initialCompletions.compactMap(\.activation)).count == 3,
              "Reactivation must reset first-key deduplication with a fresh correlation ID")
        let firstRimeCheckpoints = records.filter { $0.event == .firstKeyCheckpoint &&
            $0.key == initialCompletions[0].key }
        check(firstRimeCheckpoints.map(\.stage) == [.routing, .context, .rime, .commit, .refresh] &&
              firstRimeCheckpoints.allSatisfy { $0.activation == initialCompletions[0].activation &&
                  $0.elapsedMilliseconds != nil },
              "Handled Rime input must retain content-free timings for each synchronous boundary")

        let reactivationRecords = records.filter { $0.controller == reactivatedController }
        let reactivationArrivals = reactivationRecords.filter { $0.event == .firstKeyEntered }
        let reactivationCompletions = reactivationRecords.filter { $0.event == .firstKeyCompleted }
        check(reactivationArrivals.count == 2 && reactivationCompletions.count == 2,
              "Synchronous reactivation must retain one pair for both activations")
        check(Set(reactivationArrivals.compactMap(\.activation)) == Set(reactivationCompletions.compactMap(\.activation)) &&
              reactivationArrivals[0].activation != reactivationArrivals[1].activation,
              "The old completion must keep activation A while activation B records its own first key")
        check(Set(reactivationArrivals.compactMap(\.key)) == Set(reactivationCompletions.compactMap(\.key)),
              "Every completion must retain its arrival correlation across synchronous reentry")

        let interruptionRecords = records.filter { $0.controller == deactivatedController }
        let arrivalIndex = interruptionRecords.firstIndex { $0.event == .firstKeyEntered }
        let deactivationIndex = interruptionRecords.firstIndex { $0.event == .deactivationEntered }
        let completionIndex = interruptionRecords.firstIndex { $0.event == .firstKeyCompleted }
        check(arrivalIndex != nil && deactivationIndex != nil && completionIndex != nil &&
              arrivalIndex! < deactivationIndex! && deactivationIndex! < completionIndex!,
              "Arrival must survive before synchronous deactivation and completion may follow it")
        check(interruptionRecords[arrivalIndex!].activation == interruptionRecords[completionIndex!].activation &&
              interruptionRecords[arrivalIndex!].key == interruptionRecords[completionIndex!].key,
              "A completion after deactivation must retain the original activation and key IDs")
        check(arrivals.count == completions.count,
              "Every deterministic controller first-key callback must complete in this fixture")
        let messages = records.map(\.message).joined(separator: "\n")
        for sentinel in ["sentinel-private-input", "拼音秘密", "候选秘密"] {
            check(!messages.contains(sentinel), "Input diagnostics must never retain input or document content")
        }
        print("PASS input lifecycle diagnostics: arrival/completion, reentrant reactivation, unavailable gate, handled refresh delivery")
    }

    @MainActor static func feedbackMenu(settings: IFSettings) {
        let client = RecordingClient()
        let controller = InkFlowInputController(server: nil, delegate: nil, client: client,
            settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
        check(controller.handle(keyEvent(0, "n"), client: client))
        let before = controller.engine!.snapshot()
        check(!before.preedit.isEmpty)
        client.mutations.removeAll()
        let menu = controller.menu()!
        let feedbackItems = menu.items.filter { $0.title == "反馈问题…" }
        check(feedbackItems.count == 1, "Expose feedback exactly once on the input-source menu")
        let feedback = feedbackItems[0]
        check(feedback.isEnabled && feedback.keyEquivalent.isEmpty)
        check(controller.settingsWindow.window == nil, "The feedback fixture starts without a Settings window")
        var opened: [URL] = []
        let reporter = FeedbackReporter(
            metadata: FeedbackMetadata(version: "1", build: "2", operatingSystem: "test"),
            readSecureInput: { true },
            collectLogs: { preconditionFailure("The menu must never collect logs") },
            openURL: { url in
                opened.append(url)
                return true
            }
        )
        controller.settingsWindow.feedbackReporter = reporter
        check(feedback.target === controller)
        controller.doCommand(by: feedback.action, command: [kIMKCommandMenuItemName: feedback])
        check(opened == [reporter.prepareWithoutLogs().url], "Menu opens the default Settings report exactly once")
        check(controller.settingsWindow.window == nil, "Menu feedback must not open Settings")
        check(controller.engine!.snapshot() == before, "Feedback must leave the composition alone")
        check(client.mutations.isEmpty, "Feedback must not touch the client")
        print("PASS feedback menu: IMK dispatch opens the default report once without logs or Settings")
    }

    @MainActor static func inputSettings(settings: IFSettings) {
        let client = RecordingClient()
        let controller = InkFlowInputController(server: nil, delegate: nil, client: client,
            settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
        let other = InkFlowInputController(server: nil, delegate: nil, client: RecordingClient(),
            settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
        let engine = controller.engine!
        for letter in "hulianwang" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
        let before = engine.snapshot()
        client.mutations.removeAll()
        controller.toggleTraditional(nil)
        controller.toggleEnglishPunctuation(nil)
        controller.toggleInputMode(nil)
        check(engine.snapshot() == before && !engine.asciiMode && engine.requestedASCIIMode)
        check(!client.mutations.contains { $0.hasPrefix("insert:") }, "Menu changes must not commit live composition")
        check(other.engine!.inputPreferences?[.traditional] == true && !other.engine!.asciiMode,
              "Traditional and punctuation are global; ASCII remains per session")
        let menu = controller.menu()!
        guard let modeItem = menu.items.first(where: { $0.title == "切换到中文输入" }) else {
            check(false, "Input menu must expose the mode toggle")
            return
        }
        let punctuationItem = menu.items.first { $0.title == "英文标点" }!
        let traditionalItem = menu.items.first { $0.title == "繁体输入" }!
        check(modeItem.keyEquivalent.isEmpty && !modeItem.allowsAutomaticKeyEquivalentLocalization,
              "A standalone modifier has no fabricated native menu key equivalent")
        check(traditionalItem.keyEquivalent.isEmpty && punctuationItem.keyEquivalent.isEmpty,
              "Unassigned punctuation and script commands have no hidden default key equivalents")
        check(menu.items.filter { !$0.isSeparatorItem }.allSatisfy { $0.indentationLevel == 0 },
              "Every menu item must stay at the menu's root indentation level")
        check(menu.index(of: punctuationItem) < menu.index(of: traditionalItem),
              "Adding shortcut annotations must preserve the existing state-item order")
        check(punctuationItem.state == .on)
        check(traditionalItem.state == .on)
        client.mutations.removeAll()
        check(controller.handle(keyEvent(49, " "), client: client))
        check(client.mutations == ["insert:互联网"] && engine.asciiMode)
        check(!controller.handle(keyEvent(33, "{", .shift), client: client))
        controller.toggleInputMode(nil)
        for letter in "hulianwang" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
        check(engine.snapshot().candidates.first == "互聯網")
        client.mutations.removeAll()
        check(controller.handle(modifierEvent(56, .shift), client: client))
        check(controller.handle(modifierEvent(56), client: client))
        check(client.mutations.allSatisfy { !$0.hasPrefix("insert:") } && !engine.asciiMode)
        check(controller.handle(keyEvent(53, ""), client: client))
        check(engine.asciiMode)
        controller.toggleInputMode(nil)
        settings.setInputOption(.traditional, enabled: false)
        settings.setInputOption(.englishPunctuation, enabled: false)
        check(controller.menu()!.items.first { $0.title == "繁体输入" }?.state == .off)
        print("PASS controller input preferences: menu/UI global synchronization, session ASCII scope, deferred menu and shortcut, one old commit and cancellation")
    }

    @MainActor static func leftShiftSwitching(settings: IFSettings) {
        let client = RecordingClient(document: "")
        let status = RecordingInputStatusPresentation()
        let controller = InkFlowInputController(server: nil, delegate: nil, client: client,
            settings: settings, settingsWindow: IFSettingsWindowController(settings: settings),
            statusPresentation: status)!
        let engine = controller.engine!
        let masks = NSEvent.EventTypeMask(rawValue: UInt64(controller.recognizedEvents(client)))
        check(masks.contains(.keyDown) && masks.contains(.flagsChanged),
              "Input controller must request key-down and modifier-change events")

        check(controller.handle(modifierEvent(56, .shift), client: client))
        check(!engine.requestedASCIIMode, "Left Shift press arms without switching early")
        check(controller.handle(modifierEvent(56), client: client))
        check(engine.asciiMode, "A standalone left Shift press-release toggles English mode")
        check(status.records.map(\.0) == [.english] && status.records[0].1 == ObjectIdentifier(client) &&
              status.records[0].2 == 0,
              "Left Shift must present the resulting English state for the active client")
        controller.hidePalettes()
        check(status.hideCount == 1, "Hiding input palettes must immediately dismiss status feedback")

        check(controller.handle(modifierEvent(60, .shift), client: client))
        check(controller.handle(modifierEvent(60), client: client))
        check(engine.asciiMode, "Right Shift does not toggle input mode")

        check(!controller.handle(modifierEvent(56, [.shift, .function]), client: client))
        check(!controller.handle(modifierEvent(56, .function), client: client))
        check(engine.asciiMode, "Function-modified left Shift does not toggle input mode")

        check(!controller.handle(keyEvent(49, " ", [.control, .shift]), client: client))
        check(engine.asciiMode, "The replaced Control-Shift-Space shortcut no longer toggles")

        controller.toggleInputMode(nil)
        check(controller.handle(modifierEvent(56, .shift), client: client))
        check(controller.handle(keyEvent(0, "A", .shift), client: client))
        check(!controller.handle(modifierEvent(56), client: client))
        check(!engine.requestedASCIIMode && engine.qualitySnapshot().rawInput == "A",
              "Left Shift used as a letter modifier preserves uppercase input without toggling")
        engine.clear()
        controller.refresh(client)

        for letter in "nihao" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
        let composing = engine.snapshot()
        check(controller.handle(modifierEvent(56, .shift), client: client))
        check(controller.handle(modifierEvent(56), client: client))
        check(engine.requestedASCIIMode && !engine.asciiMode && engine.snapshot() == composing,
              "Left Shift defers mode changes until the current composition finishes")
        check(status.records.map(\.0) == [.english, .english] && status.records[1].2 == composing.cursor,
              "Deferred left Shift must present the requested state at the active composition cursor")
        check(controller.handle(keyEvent(49, " "), client: client))
        check(client.document == "你好" && engine.asciiMode,
              "Deferred left Shift commits the old composition once before switching: \(String(describing: client.document)), ascii=\(engine.asciiMode)")
        check(controller.handle(modifierEvent(56, .shift), client: client))
        check(controller.handle(modifierEvent(56), client: client))
        check(!engine.asciiMode && status.records.map(\.0) == [.english, .english, .chinese] &&
              status.records[2].2 == 0,
              "Left Shift must also present the resulting Chinese state at the idle insertion point")
        print("PASS left Shift switching: recognized events, left-only toggle, right/modified/legacy exclusions, deferred composition")
    }

    @MainActor static func controlShortcuts(settings: IFSettings) {
        settings.shortcuts.restoreDefaults()
        defer { settings.shortcuts.restoreDefaults() }

        settings.setInputOption(.traditional, enabled: false)
        settings.setInputOption(.englishPunctuation, enabled: false)
        let client = RecordingClient(document: "")
        let status = RecordingInputStatusPresentation()
        let controller = InkFlowInputController(server: nil, delegate: nil, client: client,
            settings: settings, settingsWindow: IFSettingsWindowController(settings: settings),
            statusPresentation: status)!

        check(!controller.handle(keyEvent(3, "f", .control), client: client) &&
              !settings.inputPreferences[.traditional] && status.records.isEmpty,
              "Control-F must pass through without toggling or presenting status")
        _ = controller.handle(keyEvent(3, "f", [.control, .shift]), client: client)
        _ = controller.handle(keyEvent(47, ".", .control), client: client)
        check(!settings.inputPreferences[.traditional] && !settings.inputPreferences[.englishPunctuation],
              "Former hardcoded chords do not toggle options while unassigned")
        check(settings.shortcuts.set(ShortcutBinding.recorded(from: keyEvent(3, "f", [.control, .shift]))!, for: .script))
        check(settings.shortcuts.set(ShortcutBinding.recorded(from: keyEvent(47, ".", .control))!, for: .punctuation))
        let configuredMenu = controller.menu()!
        check(configuredMenu.items.first { $0.title == "繁体输入" }?.keyEquivalent == "f"
              && configuredMenu.items.first { $0.title == "繁体输入" }?.keyEquivalentModifierMask == [.control, .shift])
        check(configuredMenu.items.first { $0.title == "英文标点" }?.keyEquivalent == "."
              && configuredMenu.items.first { $0.title == "英文标点" }?.keyEquivalentModifierMask == .control,
              "Native menu equivalents reflect explicitly assigned commands")
        for letter in "ni" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
        let composing = controller.engine!.snapshot()
        check(controller.handle(keyEvent(3, "f", [.control, .shift]), client: client))
        check(settings.inputPreferences[.traditional] && controller.engine?.inputPreferences?[.traditional] == false &&
              controller.engine?.snapshot() == composing,
              "Control-Shift-F must be consumed and defer the requested traditional state while composing")
        check(status.records.map(\.0) == [.traditional] && status.records[0].2 == composing.cursor,
              "Control-Shift-F must present the requested traditional state at the composition cursor")
        check(controller.handle(keyEvent(3, "f", [.control, .shift], repeated: true), client: client))
        check(settings.inputPreferences[.traditional] && status.records.map(\.0) == [.traditional],
              "A repeated Control-Shift-F event must be consumed without toggling or presenting again")

        check(controller.handle(keyEvent(47, ".", .control), client: client))
        check(settings.inputPreferences[.englishPunctuation] && controller.engine?.inputPreferences?[.englishPunctuation] == false &&
              controller.engine?.snapshot() == composing,
              "Control-period must be consumed and defer application of the requested punctuation state while composing")
        check(status.records.map(\.0) == [.traditional, .englishPunctuation] && status.records[1].2 == composing.cursor,
              "Control-period must present the requested punctuation state at the composition cursor")
        let requestedMenu = controller.menu()!
        check(requestedMenu.items.first { $0.title == "繁体输入" }?.state == .on &&
              requestedMenu.items.first { $0.title == "英文标点" }?.state == .on,
              "Menu state must follow the requested shortcut state while engine application is deferred")
        check(controller.handle(keyEvent(53, ""), client: client))
        check(controller.engine?.inputPreferences?[.traditional] == true &&
              controller.engine?.inputPreferences?[.englishPunctuation] == true,
              "Deferred Control shortcut states must apply when composition becomes idle")

        check(!controller.handle(keyEvent(3, "f", [.control, .shift, .option]), client: client))
        check(!controller.handle(keyEvent(47, ".", [.control, .option]), client: client))
        check(settings.inputPreferences[.traditional] && settings.inputPreferences[.englishPunctuation],
              "Control shortcuts with additional modifiers must pass through without changing state")

        check(controller.handle(keyEvent(3, "f", [.control, .shift, .capsLock]), client: client))
        check(controller.handle(keyEvent(47, ".", [.control, .capsLock]), client: client))
        check(!settings.inputPreferences[.traditional] && !settings.inputPreferences[.englishPunctuation] &&
              status.records.map(\.0) == [.traditional, .englishPunctuation, .simplified, .chinesePunctuation],
              "Caps Lock must not prevent exact Control shortcuts from toggling to the resulting states")

        controller.toggleTraditional(nil)
        controller.toggleEnglishPunctuation(nil)
        check(status.records.suffix(2).map(\.0) == [.traditional, .englishPunctuation] &&
              status.records.suffix(2).allSatisfy {
                  $0.1 == ObjectIdentifier(client) && $0.2 == 0
              },
              "Menu-dispatched Control shortcuts must present their resulting states at the active caret")
        settings.setInputOption(.traditional, enabled: false)
        settings.setInputOption(.englishPunctuation, enabled: false)

        print("PASS Control shortcuts: consumed exact chords, synchronized requested settings and status presentation, rejected extra modifiers")
    }

    @MainActor static func statusPanelPositioning() {
        check(InputStatusLayout.fontSize == 10 && InputStatusLayout.padding == 4,
              "Status panel typography and padding must match the compact UI specification")
        check(InputStatusLayout.panelSize(for: NSSize(width: 20.25, height: 11.5)) ==
              NSSize(width: 29, height: 20) &&
              InputStatusLayout.panelSize(for: NSSize(width: 40.25, height: 15.5)) ==
              NSSize(width: 49, height: 24),
              "Status panel width and height must adapt to the measured label size")
        check(InputStatusLayout.contentFrame(in: NSSize(width: 29, height: 20)) ==
              NSRect(x: 4, y: 4, width: 21, height: 12),
              "Status panel must apply four points of padding on every edge")
        let screen = NSRect(x: 0, y: 0, width: 600, height: 400)
        let size = NSSize(width: 100, height: 40)
        check(InputStatusPanel.position(caretRect: NSRect(x: 250, y: 180, width: 2, height: 20),
                                        panelSize: size, screens: [screen]) ==
              NSRect(x: 201, y: 208, width: 100, height: 40),
              "Status panel must center above the insertion caret")
        check(InputStatusPanel.position(caretRect: NSRect(x: 2, y: 360, width: 2, height: 20),
                                        panelSize: size, screens: [screen]) ==
              NSRect(x: 0, y: 312, width: 100, height: 40),
              "Status panel must fall below the caret and clamp to the visible screen when above does not fit")
        check(InputStatusPanel.position(caretRect: .zero, panelSize: size, screens: [screen]) == nil,
              "Invalid caret geometry must suppress status presentation")
        let client = RecordingClient()
        client.caretRect = NSRect(x: 80, y: 90, width: 1, height: 18)
        check(NativeInputStatusPresentation.caretRect(for: client, characterIndex: 4) == client.caretRect &&
              client.attributeIndexes == [4],
              "Caret resolution must query the controller-provided composition cursor index")
        client.caretRect = .zero
        check(NativeInputStatusPresentation.caretRect(for: client, characterIndex: 0) == nil,
              "Caret resolution must reject an invalid client rectangle")
        let leftScreen = NSRect(x: -600, y: 0, width: 600, height: 400)
        check(ThunderPanel.screen(for: NSRect(x: -120, y: 90, width: 1, height: 18),
                                  screens: [screen, leftScreen]) == leftScreen,
              "Thunder overlay must select the screen containing the caret")
        check(ThunderPanel.screen(for: .zero, screens: [screen]) == nil,
              "Thunder overlay must reject invalid caret geometry")
        let reducedMotionClient = RecordingClient()
        let reducedMotion = NativeThunderPresentation(reduceMotion: { true })
        reducedMotion.burst(.commit, client: reducedMotionClient, characterIndex: 0)
        check(reducedMotionClient.attributeIndexes.isEmpty,
              "Reduce Motion must suppress decorative work before querying caret geometry")
        let thunderPanel = RecordingThunderPanel()
        var deferred: [@MainActor () -> Void] = []
        let uninterrupted = NativeThunderPresentation(reduceMotion: { false },
            scheduleAfterClientLayout: { deferred.append($0) }, panelFactory: { thunderPanel })
        let commitClient = RecordingClient(document: "你好")
        commitClient.caretRect = NSRect(x: 20, y: 90, width: 1, height: 18)
        uninterrupted.burst(.commit, client: commitClient, characterIndex: 0)
        check(thunderPanel.bursts.isEmpty && commitClient.attributeIndexes.isEmpty && deferred.count == 1,
              "Commit feedback must wait for the client to finish its text layout")
        commitClient.caretRect = NSRect(x: 80, y: 90, width: 1, height: 18)
        deferred.removeFirst()()
        reducedMotionClient.caretRect = .zero
        uninterrupted.burst(.preedit, client: reducedMotionClient, characterIndex: 0)
        check(thunderPanel.bursts == [.commit] && thunderPanel.caretRects == [NSRect(x: 80, y: 90, width: 1, height: 18)] &&
              commitClient.attributeIndexes == [0] &&
              thunderPanel.hideCount == 0,
              "Commit feedback must use the post-layout current selection and a later failed lookup must not interrupt it")
        let cancelledPanel = RecordingThunderPanel()
        var cancelledDeferred: [@MainActor () -> Void] = []
        let cancelled = NativeThunderPresentation(reduceMotion: { false },
            scheduleAfterClientLayout: { cancelledDeferred.append($0) }, panelFactory: { cancelledPanel })
        reducedMotionClient.caretRect = NSRect(x: 100, y: 90, width: 1, height: 18)
        cancelled.burst(.commit, client: reducedMotionClient, characterIndex: 0)
        cancelled.hide()
        cancelledDeferred.removeFirst()()
        check(cancelledPanel.bursts.isEmpty,
              "Hiding feedback must cancel a commit burst that is still waiting for client layout")
        print("PASS status panel positioning: above-caret placement, visible-screen fallback and invalid-caret suppression")
    }

    @MainActor static func thunderMode(settings: IFSettings) {
        settings.thunderMode = false
        let client = RecordingClient(document: "")
        let thunder = RecordingThunderPresentation()
        let controller = InkFlowInputController(server: nil, delegate: nil, client: client,
            settings: settings, settingsWindow: IFSettingsWindowController(settings: settings),
            thunderPresentation: thunder)!

        check(controller.handle(keyEvent(45, "n"), client: client))
        check(thunder.records.isEmpty, "Thunder mode must remain inert by default")
        settings.thunderMode = true
        check(controller.handle(keyEvent(34, "i"), client: client))
        check(thunder.records.map(\.0) == [.preedit] && thunder.records[0].1 == ObjectIdentifier(client) &&
              thunder.records[0].2 == 1,
              "Adding preedit text must query the last valid character before the composition cursor")
        check(controller.handle(keyEvent(51, "\u{8}"), client: client))
        check(thunder.records.count == 1, "Deleting preedit text must not burst")
        check(controller.handle(keyEvent(0, "a"), client: client))
        check(thunder.records.map(\.0) == [.preedit, .preedit])
        check(controller.handle(keyEvent(49, " "), client: client))
        check(thunder.records.map(\.0) == [.preedit, .preedit, .commit] && thunder.records.last?.2 == 0,
              "A composition commit must request the post-layout current selection")
        check(controller.handle(keyEvent(39, "\"", .shift), client: client))
        check(thunder.records.map(\.0).suffix(2) == [.commit, .commit],
              "Direct punctuation insertion must count as text reaching the client")

        let lifecycleClient = RecordingClient(document: "")
        let lifecyclePanel = RecordingThunderPanel()
        var lifecycleDeferred: [@MainActor () -> Void] = []
        let lifecycleThunder = NativeThunderPresentation(reduceMotion: { false },
            scheduleAfterClientLayout: { lifecycleDeferred.append($0) }, panelFactory: { lifecyclePanel })
        let lifecycleController = InkFlowInputController(server: nil, delegate: nil, client: lifecycleClient,
            settings: settings, settingsWindow: IFSettingsWindowController(settings: settings),
            thunderPresentation: lifecycleThunder)!
        check(lifecycleController.handle(keyEvent(45, "n"), client: lifecycleClient))
        let preeditBursts = lifecyclePanel.bursts.count
        lifecycleController.deactivateServer(lifecycleClient)
        check(lifecycleDeferred.count == 1, "Deactivation commit must exercise the deferred presentation path")
        lifecycleDeferred.removeFirst()()
        check(lifecyclePanel.bursts.count == preeditBursts,
              "Deactivation must cancel commit feedback scheduled by its forced composition commit")

        settings.thunderMode = false
        check(controller.handle(keyEvent(45, "n"), client: client))
        check(thunder.records.count == 4, "Disabling Thunder mode must take effect immediately")
        settings.thunderMode = false
        print("PASS Thunder mode triggers: default-off, preedit growth and commit bursts, deletion suppression, live disable")
    }

    @MainActor static func outsideCompositionClick(settings: IFSettings) {
        let client = RecordingClient(document: "前")
        let controller = InkFlowInputController(server: nil, delegate: nil, client: client,
            settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
        for letter in "nihao" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
        let originalMark = client.markedRange()
        var tracking = ObjCBool(true)
        check(!IFSendMouseDown(controller, 0, client, &tracking))
        check(!tracking.boolValue && client.document == "前你好" && client.markedRange().location == NSNotFound,
              "Clicking outside the marked range must commit once and leave click handling to the client")
        check(client.insertions.count == 1 && client.insertions[0].markedRange == originalMark,
              "The outside click must commit at the original marked range exactly once")

        client.selection = NSRange(location: 0, length: 0)
        for letter in "wo" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
        check(controller.handle(keyEvent(49, " "), client: client))
        check(client.document == "我前你好", "Input after the click must start at the client's new insertion point")

        for letter in "ni" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
        let insideMark = client.markedRange(), before = client.document
        tracking = true
        check(!IFSendMouseDown(controller, UInt(insideMark.location), client, &tracking))
        check(!tracking.boolValue && client.document == before && client.markedRange() == insideMark,
              "Clicking inside the marked range must preserve the active composition")
        print("PASS native IMKMouseHandling callback: outside commit, original-range insertion, subsequent clicked input, inside preservation")
    }

    @MainActor static func rawProtection(settings: IFSettings) {
        for (raw, mustBeUnknown) in [("getUserName", false), ("InkFlowQuasar", true)] {
            let client = RecordingClient(document: "")
            let controller = InkFlowInputController(server: nil, delegate: nil, client: client,
                settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
            for character in raw {
                let text = String(character)
                let flags: NSEvent.ModifierFlags = character.isUppercase ? .shift : []
                check(controller.handle(keyEvent(0, text, flags), client: client), "Compose raw alphabetic input \(raw)")
            }
            check(controller.engine?.qualitySnapshot().rawInput == raw, "Raw identity must retain typed case for \(raw)")
            if mustBeUnknown {
                check(!(controller.candidates(nil) as? [String] ?? []).contains(raw), "Project word fixture must stay outside dictionaries")
            }
            client.mutations.removeAll()
            check(controller.handle(keyEvent(36, "\r"), client: client), "Return must commit raw input \(raw)")
            check(client.document == raw && client.mutations == ["insert:" + raw],
                  "Return must insert the original alphabetic bytes exactly once for \(raw)")
        }
        print("PASS raw protection: Return commits camel-case identifier and unknown project word exactly")
    }

    @MainActor static func deliveryAndRecovery(settings: IFSettings, shared: String, user: String) throws {
        for engine in IFEngine.liveSessions { engine.clear(); _ = engine.takeCommit() }
        check(IFEngine.allSessionsIdle, "Delivery fixture has no other composing or pending session")
        let client = RecordingClient()
        var controller: InkFlowInputController? = InkFlowInputController(server: nil, delegate: nil, client: client,
            settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
        var callbacks = 0
        client.onMutation = {
            callbacks += 1
            check(!IFEngine.allSessionsIdle, "Delivery lease blocks activation inside insert/mark callback")
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            check(!IFEngine.allSessionsIdle, "Lease remains owned across nested client run loop")
        }
        type(controller!.engine!, "nihao"); controller!.refresh(client)
        controller!.engine!.commit(); controller!.refresh(client)
        check(callbacks >= 2 && IFEngine.allSessionsIdle, "Lease ends after all client callbacks return")
        client.onMutation = nil; controller = nil
        IFEngine.stop()
        controller = InkFlowInputController(server: nil, delegate: nil, client: client,
            settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
        check(controller!.engine == nil, "Controller can be constructed while engine is unavailable")
        settings.candidateCount = 7
        _ = try settings.saveCustomPhrase(code: "hft", text: "恢复隔离短语")
        try IFEngine.start(shared: shared, user: user)
        check(controller!.engine?.available == true && controller!.engine?.candidateCount == 7, "Existing controller reacquires restored session and count")
        type(controller!.engine!, "hft")
        check(controller!.engine!.snapshot().candidates.first == "恢复隔离短语", "Reacquired session receives current custom phrases")
        controller!.engine!.clear()
        print("PASS controller activation: insert/mark nested-runloop delivery lease and unavailable-controller reacquisition")
    }

    @MainActor static func customPhraseFailure(settings: IFSettings, user: String) throws {
        let client = RecordingClient()
        let controller = InkFlowInputController(server: nil, delegate: nil, client: client,
                                                settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
        let engine = controller.engine!
        let files = FileManager.default
        let permissions = try files.attributesOfItem(atPath: user)[.posixPermissions]!
        let phrase: CustomPhrase, warning: String?, handled: Bool, retained: Bool
        do {
            try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: user)
            defer {
                do { try files.setAttributes([.posixPermissions: permissions], ofItemAtPath: user) }
                catch { check(false, "Cannot restore temporary directory permissions: \(error)") }
            }
            phrase = try settings.saveCustomPhrase(code: "dz", text: "警告恢复后的地址")
            warning = settings.inputSettingsError
            handled = controller.handle(keyEvent(0, "d"), client: client)
            retained = settings.inputSettingsError == warning && engine.configurationError == warning
        }
        check(warning != nil, "An unwritable phrase directory must produce a settings warning")
        check(handled && !engine.snapshot().preedit.isEmpty)
        check(retained, "CP-001: typing must retain the warning of a failed save")
        check(controller.handle(keyEvent(0, "z"), client: client))
        check(settings.inputSettingsError == warning, "Restored permissions alone must not clear the warning")
        check(controller.handle(keyEvent(53, ""), client: client))
        check(settings.inputSettingsError == warning && engine.configurationError == warning,
              "No key event retries a failed save: the file is written on the settings path only")
        let saved = try settings.saveCustomPhrase(id: phrase.id, code: phrase.code, text: "警告恢复后的新地址")
        check(settings.inputSettingsError == nil && engine.configurationError == nil, "A changed save writes the file and clears the warning")
        for letter in "dz" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
        check(engine.snapshot().candidates.first == saved.text)
        check(controller.handle(keyEvent(53, ""), client: client))

        let failedAgain: Bool, reverted: Bool
        do {
            try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: user)
            defer {
                do { try files.setAttributes([.posixPermissions: permissions], ofItemAtPath: user) }
                catch { check(false, "Cannot restore temporary directory permissions: \(error)") }
            }
            try settings.saveCustomPhrase(id: saved.id, code: saved.code, text: "尚未载入的修改")
            failedAgain = settings.inputSettingsError != nil
            try settings.saveCustomPhrase(id: saved.id, code: saved.code, text: saved.text)
            reverted = settings.inputSettingsError == nil && engine.configurationError == nil
        }
        check(failedAgain && reverted, "Returning to the already-applied configuration must clear the warning")
        try settings.deleteCustomPhrase(id: saved.id)
        print("PASS CP-001: write failure warning survives typing and restored permissions, clears after a new save or return to applied settings")
    }

    @MainActor static func customPhrases(settings: IFSettings) throws {
        for engine in IFEngine.liveSessions { engine.clear(); _ = engine.takeCommit() }
        let client = RecordingClient()
        let controller = InkFlowInputController(server: nil, delegate: nil, client: client,
                                                settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
        let engine = controller.engine!
        let phrase = try settings.saveCustomPhrase(code: "dz", text: "原地址")
        for letter in "dz" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
        check(controller.candidates(nil) as? [String] == engine.snapshot().candidates)
        check(engine.snapshot().candidates.first == "原地址")
        let old = engine.snapshot()
        client.mutations.removeAll()
        try settings.saveCustomPhrase(id: phrase.id, code: "dz", text: "新地址")
        settings.candidateCount = 3
        check(engine.snapshot() == old && engine.candidateCount == 5)
        check(!client.mutations.contains { $0.hasPrefix("insert:") }, "Settings must not commit composition")
        client.mutations.removeAll()
        check(controller.handle(keyEvent(18, "1"), client: client))
        check(client.mutations == ["insert:原地址"])
        check(engine.candidateCount == 3 && settings.inputSettingsError == nil)
        for letter in "dz" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
        check(engine.snapshot().candidates.first == "新地址")
        client.mutations.removeAll()
        controller.candidateSelected(NSAttributedString(string: "新地址"))
        check(client.mutations == ["insert:新地址"], "Native candidate callback inserts custom phrase exactly once")
        controller.commitComposition(client)
        check(client.mutations == ["insert:新地址"])
        try settings.deleteCustomPhrase(id: phrase.id)
        for letter in "dz" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
        check(!engine.snapshot().candidates.contains("新地址"))
        check(controller.handle(keyEvent(53, ""), client: client))
        settings.candidateCount = 5
        print("PASS custom phrase controller: settings notifications, deferred phrase/count reload, old composition commits once, updated next input, native click callback, deletion")
    }

    @MainActor static func contextReading() {
        func read(_ client: RecordingClient, owned: Bool = false) -> String {
            IFPrecedingText.read(from: client, ownsMarkedText: owned, secureInput: false)
        }
        let client = RecordingClient(document: "😀准备午被选中后文")
        client.selection = NSRange(location: 5, length: 3)
        check(read(client) == "😀准备午")
        check(client.requests.last == NSRange(location: 0, length: 5))
        client.updatesActualRange = false
        check(read(client) == "😀准备午", "Exact requests need no adjusted actualRange")
        client.mark = NSRange(location: 5, length: 3)
        client.selection = NSRange(location: 7, length: 0)
        check(read(client, owned: true) == "😀准备午")
        check(read(client).isEmpty, "A foreign mark is not preceding committed text")
        client.selection = NSRange(location: 9, length: 0)
        check(read(client, owned: true).isEmpty)
        client.mark = NSRange(location: NSNotFound, length: 0)
        for invalid in [NSRange(location: NSNotFound, length: 0), NSRange(location: 0, length: NSNotFound),
                        NSRange(location: -1, length: 0), NSRange(location: Int.max - 1, length: 4)] {
            client.selection = invalid; check(read(client).isEmpty)
        }
        let bounded = RecordingClient(document: "😀" + String(repeating: "前", count: 12) + "准备午")
        bounded.substringResponse = { request in
            check(request == NSRange(location: 1, length: 16))
            return (bounded.document, NSRange(location: 0, length: 17))
        }
        check(read(bounded) == bounded.document, "Expanded surrogate pair at the prefix start")
        bounded.substringResponse = { _ in ("准备午", NSRange(location: 14, length: 3)) }
        check(read(bounded) == "准备午", "Shorter available prefix ending exactly at the caret")
        for response in [("准备午", NSRange(location: 14, length: 2)),
                         ("准备午", NSRange(location: 13, length: 3)),
                         ("准备午", NSRange(location: NSNotFound, length: 3)),
                         ("准备午", NSRange(location: Int.max - 1, length: 3))] {
            bounded.substringResponse = { _ in response }; check(read(bounded).isEmpty)
        }
        let split = RecordingClient(document: "前😀")
        split.selection = NSRange(location: 2, length: 0)
        split.substringResponse = { _ in ("前😀", NSRange(location: 0, length: 3)) }
        check(read(split).isEmpty, "Never cut a surrogate pair at the caret")
        let requests = client.requests.count
        check(IFPrecedingText.read(from: client, ownsMarkedText: false, secureInput: true).isEmpty)
        check(client.requests.count == requests, "Secure event input must not request document text")
        check(IFPrecedingText.read(from: nil, ownsMarkedText: false, secureInput: false).isEmpty)
        client.contextAvailable = false; client.selection = NSRange(location: 5, length: 0)
        check(read(client).isEmpty)
        let reentrant = RecordingClient(document: "前缀")
        var secure = false
        reentrant.onSelectedRange = { secure = true }
        check(IFPrecedingText.read(from: reentrant, ownsMarkedText: false,
                                   secureInput: { secure }) == nil)
        check(reentrant.markedRangeReads == 0 && reentrant.requests.isEmpty,
              "A secure transition in selectedRange blocks later marked-range and string reads")
        secure = false; reentrant.onSelectedRange = nil
        reentrant.onMarkedRange = { secure = true }
        check(IFPrecedingText.read(from: reentrant, ownsMarkedText: false,
                                   secureInput: { secure }) == nil)
        check(reentrant.requests.isEmpty,
              "A secure transition in markedRange blocks the later string read")
        secure = false; reentrant.onMarkedRange = nil
        reentrant.substringResponse = { range in
            secure = true
            return ("前缀", range)
        }
        check(IFPrecedingText.read(from: reentrant, ownsMarkedText: false,
                                   secureInput: { secure }) == nil,
              "Text returned while secure input activates is discarded")
        print("PASS context reading: bounded UTF-16, emoji, selection, owned/foreign marks, adjusted/unmodified/malformed ranges, nil/unavailable/secure clients")
    }

    @MainActor static func contextReranking(settings: IFSettings) {
        func prepared(_ prefix: String = "准备午") -> (InkFlowInputController, RecordingClient) {
            let client = RecordingClient(document: prefix)
            let controller = InkFlowInputController(server: nil, delegate: nil, client: client,
                                                    settings: settings, settingsWindow: IFSettingsWindowController(settings: settings),
                                                    secureInput: { false })!
            for character in "can" { check(controller.handle(keyEvent(0, String(character)), client: client)) }
            check(client.requests.count == 1, "Context is read once, at composition start")
            return (controller, client)
        }
        let actions = ["space", "digit", "click", "arrow", "panel-highlight", "comma", "return", "shortcut", "undo",
                       "paste", "toggle", "commit", "deactivate"]
        for action in actions {
            let (controller, client) = prepared()
            let candidates = controller.candidates(nil) as! [String]
            check(candidates.first == "餐", "action=\(action) secure=\(controller.secureInput()) preceding=\(controller.engine!.qualitySnapshot().precedingContext) candidates=\(candidates)")
            check(client.mark.location == 3 && client.document == "准备午can")
            client.mutations.removeAll()
            var expected = "餐"
            switch action {
            case "space": check(controller.handle(keyEvent(49, " "), client: client))
            case "digit": check(controller.handle(keyEvent(18, "1"), client: client))
            case "click": controller.candidateSelected(NSAttributedString(string: candidates[1])); expected = candidates[1]
            case "arrow":
                check(controller.handle(keyEvent(125, ""), client: client))
                check(controller.engine?.snapshot().highlight == 1)
                check(controller.handle(keyEvent(49, " "), client: client)); expected = candidates[1]
            case "panel-highlight":
                controller.candidateSelectionChanged(NSAttributedString(string: candidates[1]))
                check(controller.engine?.snapshot().highlight == 1)
                check(controller.handle(keyEvent(49, " "), client: client)); expected = candidates[1]
            case "comma": check(controller.handle(keyEvent(43, ","), client: client)); expected = "餐，"
            case "return": check(controller.handle(keyEvent(36, "\r"), client: client)); expected = "can"
            case "shortcut": check(!controller.handle(keyEvent(0, "a", .command), client: client))
            case "undo": check(!controller.handle(keyEvent(6, "z", .command), client: client))
            case "paste": check(!controller.handle(keyEvent(9, "v", .command), client: client))
            case "toggle":
                let before = controller.engine!.snapshot()
                check(controller.handle(modifierEvent(56, .shift), client: client))
                check(controller.handle(modifierEvent(56), client: client))
                check(controller.engine!.snapshot() == before && controller.candidates(nil) as! [String] == candidates)
                check(client.document == "准备午can" && !client.mutations.contains { $0.hasPrefix("insert:") },
                      "A deferred mode toggle preserves the context-ranked composition")
                check(controller.handle(keyEvent(49, " "), client: client))
            case "commit": controller.commitComposition(client)
            default: controller.deactivateServer(client)
            }
            check(client.document == "准备午" + expected, action)
            check(client.mutations.filter { $0.hasPrefix("insert:") } == ["insert:" + expected], action)
            check(!client.mutations.contains("mark:"), "No empty replacement after committing")
            controller.commitComposition(client); controller.deactivateServer(client)
            check(client.document == "准备午" + expected)
        }
        for action in ["space", "digit", "commit"] {
            for moveSelection in [false, true] {
                let (controller, client) = prepared()
                if moveSelection { client.selection = NSRange(location: 0, length: 0) }
                else { client.contextAvailable = false }
                switch action {
                case "space": check(controller.handle(keyEvent(49, " "), client: client))
                case "digit": check(controller.handle(keyEvent(18, "1"), client: client))
                default: controller.commitComposition(client)
                }
                check(client.document == "准备午餐", "A changed/unreadable client must not silently change the displayed selection")
            }
        }
        let (controller, client) = prepared()
        check(controller.handle(keyEvent(125, ""), client: client))
        let before = controller.engine!.snapshot()
        settings.fontSize = 18; settings.vertical = true; settings.candidateCount = 9
        check(controller.engine!.snapshot() == before)
        controller.commitComposition(client)
        check(client.document == "准备午" + before.candidates[before.highlight])
        settings.fontSize = 14; settings.vertical = false; settings.candidateCount = 5
        let (unrelated, _) = prepared("完全无关")
        let baseline = IFEngine()!; type(baseline, "can")
        check(unrelated.engine?.snapshot().candidates == baseline.snapshot().candidates, "Controllers must not share document context")
        print("PASS context controller: actual marked-document edits, digits/click/arrows/panel highlight/default/flush, raw Return, unreadable/moved selection, settings and client isolation")
    }

    @MainActor static func runCases(settings: IFSettings) {
        let controller = InkFlowInputController(server: nil, delegate: nil, client: nil,
                                                settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
        check(controller.engine != nil)
        let client = RecordingClient()
        check(!controller.handle(keyEvent(123, ""), client: client)); check(client.mutations.isEmpty)
        check(!controller.handle(keyEvent(0, "a", .command), client: client)); check(client.mutations.isEmpty)
        check(!controller.handle(keyEvent(6, "z", .command), client: client))
        check(client.mutations.isEmpty)
        check(!controller.handle(keyEvent(9, "v", .command), client: client))
        check(client.mutations.isEmpty)
        check(controller.handle(modifierEvent(56, .shift), client: client))
        check(controller.handle(modifierEvent(56), client: client)); check(client.mutations.isEmpty)
        check(!controller.handle(keyEvent(0, "a"), client: client))
        controller.commitComposition(client); controller.deactivateServer(client); check(client.mutations.isEmpty)
        check(controller.handle(modifierEvent(56, .shift), client: client))
        check(controller.handle(modifierEvent(56), client: client))
        check(controller.handle(keyEvent(45, "n"), client: client)); check(client.mutations == ["mark:n"])
        check(controller.handle(keyEvent(53, ""), client: client)); check(client.mutations == ["mark:n", "mark:"])
        controller.commitComposition(client); controller.deactivateServer(client); check(client.mutations.count == 2)
        client.mutations.removeAll()
        for letter in "nihao" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
        client.mutations.removeAll()
        check(controller.handle(keyEvent(49, " "), client: client)); check(client.mutations == ["insert:你好"])
        controller.commitComposition(client); controller.deactivateServer(client); check(client.mutations == ["insert:你好"])
        for (input, expected) in [("hello", "hello"), ("comput", "computer"),
                                  ("compute", "computer"), ("comm", "community"),
                                  ("zhefenoffer", "这份offer"), ("wofaleemail", "我发了email")] {
            for letter in input { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
            let candidates = controller.candidates(nil) as! [String]
            guard let index = candidates.firstIndex(of: expected) else {
                check(false, "English word missing from controller candidates"); return
            }
            client.mutations.removeAll()
            let digitCodes: [UInt16] = [18, 19, 20, 21, 23]
            check(controller.handle(keyEvent(digitCodes[index], String(index + 1)), client: client))
            check(client.mutations == ["insert:\(expected)"])
            controller.commitComposition(client); controller.deactivateServer(client)
            check(client.mutations == ["insert:\(expected)"], "Commit English exactly once")
        }
        client.mutations.removeAll()
        for _ in 0..<4 { check(controller.handle(keyEvent(39, "\"", .shift), client: client)) }
        let quotes = ["insert:“", "insert:”", "insert:“", "insert:”"]
        check(client.mutations == quotes)
        controller.commitComposition(client); controller.deactivateServer(client); check(client.mutations == quotes)
        let punctuation: [(UInt16, String, String)] = [(39, "\"", "“"), (33, "{", "「"), (30, "}", "」"), (22, "^", "……"), (27, "_", "——")]
        for (code, input, output) in punctuation {
            for letter in "nihao" { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
            client.mutations.removeAll()
            check(controller.handle(keyEvent(code, input, .shift), client: client))
            let expected = ["insert:你好\(output)"]
            check(client.mutations == expected)
            controller.commitComposition(client); controller.deactivateServer(client); check(client.mutations == expected)
        }
        for (input, emoji) in [("aixin", "❤️"), ("zhongguo", "🇨🇳"), ("yisheng", "👨‍⚕️")] {
            for letter in input { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
            var selected = false
            for _ in 0..<10 {
                let candidates = controller.candidates(nil) as! [String]
                if let index = candidates.firstIndex(of: emoji) {
                    client.mutations.removeAll()
                    let keys: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
                    check(controller.handle(keyEvent(keys[index], String(index + 1)), client: client))
                    check(client.mutations == ["insert:\(emoji)"], "Insert whole emoji once: \(input)")
                    check(controller.candidates(nil).isEmpty)
                    controller.commitComposition(client); controller.deactivateServer(client)
                    check(client.mutations == ["insert:\(emoji)"])
                    selected = true
                    break
                }
                let page = controller.engine!.snapshot().page
                check(controller.handle(keyEvent(121, ""), client: client))
                if controller.engine!.snapshot().page == page { break }
            }
            check(selected, "Controller must expose \(emoji)")
        }
        print("PASS controller emoji: candidate bridge, paging, variation selector / flag / ZWJ sequences inserted once, composition cleared")

        for (input, expected) in [("hzidao", "知道"), ("nnihao", "你好")] {
            client.mutations.removeAll()
            for letter in input { check(controller.handle(keyEvent(0, String(letter)), client: client)) }
            check(client.mutations.allSatisfy { $0.hasPrefix("mark:") }, "Typing must only update marked text")
            check((controller.candidates(nil) as? [String])?.first == expected)
            client.mutations.removeAll()
            check(controller.handle(keyEvent(18, "1"), client: client))
            check(client.mutations == ["insert:\(expected)"])
            controller.commitComposition(client)
            check(client.mutations == ["insert:\(expected)"])
        }
        print("PASS controller spelling correction: preedit-only updates, corrected candidates, single digit-key commit")
    }

    @MainActor static func compositionKeys() {
        let isolated = IsolatedSettings()
        defer { isolated.cleanup() }
        let settings = isolated.settings
        func session() -> (controller: InkFlowInputController, client: RecordingClient) {
            let client = RecordingClient(document: "")
            let controller = InkFlowInputController(server: nil, delegate: nil, client: client,
                settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
            return (controller, client)
        }
        func typeKeys(_ controller: InkFlowInputController, _ client: RecordingClient, _ text: String, row: String) {
            for character in text {
                let shifted = character.isUppercase || "~!@#$%^&*()_+{}|:\"<>?".contains(character)
                check(controller.handle(keyEvent(0, String(character), shifted ? .shift : []), client: client),
                      "\(row): \(character) of \(text) is consumed by the input method")
            }
        }
        func tapLeftShift(_ controller: InkFlowInputController, _ client: RecordingClient, row: String) {
            check(controller.handle(modifierEvent(56, .shift), client: client) && controller.handle(modifierEvent(56), client: client),
                  "\(row): a standalone left Shift tap is consumed")
        }
        let space = keyEvent(49, " "), enter = keyEvent(36, "\r"), escape = keyEvent(53, "\u{1b}")
        let url = "www.example.com", mail = "name@example.com"

        do {
            let (idle, idleClient) = session()
            tapLeftShift(idle, idleClient, row: "shift-tap idle")
            check(idle.engine!.asciiMode && idleClient.mutations.isEmpty, "shift-tap idle: toggles the mode at once")
            for (label, text, committed) in [("composing", "nihao", "你好"), ("match", url, url)] {
                let (controller, client) = session()
                typeKeys(controller, client, text, row: "shift-tap \(label)")
                let before = controller.engine!.snapshot(), marks = client.mutations
                tapLeftShift(controller, client, row: "shift-tap \(label)")
                check(controller.engine!.requestedASCIIMode && !controller.engine!.asciiMode
                      && controller.engine!.snapshot() == before && client.mutations == marks,
                      "shift-tap \(label): the mode waits and the composition is untouched")
                check(controller.handle(space, client: client) && client.document == committed && controller.engine!.asciiMode,
                      "shift-tap \(label): the composition commits \(committed), then the mode switches")
            }
        }
        do {
            for (name, flags) in [("Command", NSEvent.ModifierFlags.command), ("Control", .control), ("Option", .option)] {
                let (idle, idleClient) = session()
                check(!idle.handle(keyEvent(0, "a", flags), client: idleClient) && idleClient.mutations.isEmpty,
                      "chords idle: \(name) chord passes through")
                for (label, text, committed) in [("composing", "nihao", "你好"), ("match", url, url)] {
                    let (controller, client) = session()
                    typeKeys(controller, client, text, row: "chords \(label)")
                    client.mutations.removeAll()
                    check(!controller.handle(keyEvent(0, "a", flags), client: client)
                          && client.mutations == ["insert:\(committed)"] && controller.engine!.snapshot().preedit.isEmpty,
                          "chords \(label): \(name) chord commits \(committed) and passes through")
                }
            }
            for (name, code, text) in [("Cmd+Z", UInt16(6), "z"), ("Cmd+V", UInt16(9), "v")] {
                let (idle, idleClient) = session()
                check(!idle.handle(keyEvent(code, text, .command), client: idleClient) && idleClient.mutations.isEmpty,
                      "chords idle: \(name) passes through")
                let (controller, client) = session()
                typeKeys(controller, client, "nihao", row: "chords \(name)")
                client.mutations.removeAll()
                check(!controller.handle(keyEvent(code, text, .command), client: client)
                      && client.mutations == ["insert:你好"] && controller.engine!.snapshot().preedit.isEmpty,
                      "chords composing: \(name) commits 你好 and passes through")
            }
        }
        do {
            for (text, key, label) in [(url, space, "space"), (mail, enter, "return")] {
                let (controller, client) = session()
                typeKeys(controller, client, text, row: "recognizer-url-email")
                check(client.mutations.last == "mark:\(text)" && (controller.candidates(nil) as? [String])?.isEmpty == true,
                      "recognizer-url-email: \(text) shows as raw marked text without candidates")
                client.mutations.removeAll()
                check(controller.handle(key, client: client) && client.mutations == ["insert:\(text)"] && client.document == text,
                      "recognizer-url-email: \(label) inserts \(text) literally once")
                controller.commitComposition(client)
                check(client.mutations == ["insert:\(text)"], "recognizer-url-email: nothing is committed twice")
            }
            let (controller, client) = session()
            typeKeys(controller, client, mail, row: "recognizer-url-email")
            check(controller.handle(escape, client: client) && client.document == "" && controller.engine!.snapshot().preedit.isEmpty,
                  "recognizer-url-email: Escape cancels the address")
        }
        print("PASS controller composition keys: shift-tap, chords, recognizer-url-email")
    }
    @MainActor static func forgetCandidate() {
        let isolated = IsolatedSettings()
        defer { isolated.cleanup() }
        let settings = isolated.settings
        func session() -> (controller: InkFlowInputController, client: RecordingClient) {
            let client = RecordingClient(document: "")
            let controller = InkFlowInputController(server: nil, delegate: nil, client: client,
                settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
            return (controller, client)
        }
        func typeKeys(_ controller: InkFlowInputController, _ client: RecordingClient, _ text: String) {
            for character in text { check(controller.handle(keyEvent(0, String(character)), client: client)) }
        }
        let shiftBackspace = keyEvent(51, "\u{8}", .shift), backspace = keyEvent(51, "\u{8}")

        let (idle, idleClient) = session()
        check(!idle.handle(shiftBackspace, client: idleClient) && idleClient.mutations.isEmpty, "forget idle: passes through")
        check(idle.handle(modifierEvent(56, .shift), client: idleClient))
        check(!idle.handle(shiftBackspace, client: idleClient), "forget idle chord: the key passes through")
        check(!idle.handle(modifierEvent(56), client: idleClient) && !idle.engine!.requestedASCIIMode && idleClient.mutations.isEmpty,
              "forget idle chord: releasing Shift does not toggle the mode")

        let (controller, client) = session()
        let engine = controller.engine!
        typeKeys(controller, client, "tianqi")
        let native = engine.snapshot().candidates
        check(controller.handle(keyEvent(0, "3"), client: client) && client.document == native[2], "forget fixture: learn \(native[2])")
        check(controller.handle(keyEvent(48, "\t"), client: client) == false, "forget fixture: Tab ends the undo window")
        typeKeys(controller, client, "tianqi")
        check(engine.snapshot().candidates.first == native[2], "forget fixture: the learned candidate leads")
        client.mutations.removeAll()
        let document = client.document
        check(controller.handle(modifierEvent(56, .shift), client: client))
        check(controller.handle(shiftBackspace, client: client), "forget composing: the key is consumed")
        check(!controller.handle(modifierEvent(56), client: client) && !engine.requestedASCIIMode,
              "forget composing chord: releasing Shift does not toggle the mode")
        check(engine.snapshot().candidates == native && engine.qualitySnapshot().rawInput == "tianqi",
              "forget composing: the candidate returns to its native position and the input stays: \(engine.snapshot())")
        check(client.document == document && !client.mutations.contains { $0.hasPrefix("insert:") },
              "forget composing: nothing is committed: \(client.mutations)")
        check((controller.candidates(nil) as? [String]) == native, "forget composing: the panel lists the refreshed candidates")

        for (name, shiftCode, raw, released) in [("left Shift", UInt16(56), UInt(0x20102), UInt(0)),
                                                  ("right Shift", 60, 0x20104, 0), ("Caps Lock", 56, 0x30102, 0x10000)] {
            let flags = NSEvent.ModifierFlags(rawValue: raw)
            engine.clear()
            controller.refresh(client)
            typeKeys(controller, client, "tianqi")
            client.mutations.removeAll()
            check(controller.handle(keyEvent(0, "3"), client: client) && client.mutations.contains("insert:\(native[2])"),
                  "forget \(name) fixture: learn \(native[2])")
            check(controller.handle(keyEvent(48, "\t"), client: client) == false, "forget \(name) fixture: Tab ends the undo window")
            typeKeys(controller, client, "tianqi")
            check(engine.snapshot().candidates.first == native[2], "forget \(name) fixture: the learned candidate leads")
            client.mutations.removeAll()
            _ = controller.handle(modifierEvent(shiftCode, flags), client: client)
            check(controller.handle(keyEvent(51, "\u{7f}", flags), client: client), "forget \(name): the key is consumed")
            check(!controller.handle(modifierEvent(shiftCode, NSEvent.ModifierFlags(rawValue: released)), client: client)
                  && !engine.requestedASCIIMode, "forget \(name): releasing Shift does not toggle the mode")
            check(engine.snapshot().candidates == native && engine.qualitySnapshot().rawInput == "tianqi"
                  && !client.mutations.contains { $0.hasPrefix("insert:") },
                  "forget \(name): the candidate returns to its native position without a commit: \(engine.snapshot())")
        }

        check(controller.handle(backspace, client: client) && engine.qualitySnapshot().rawInput == "tianq", "forget: plain Backspace deletes a letter")
        for (name, flags) in [("Control", NSEvent.ModifierFlags.control), ("Command", .command),
                              ("Shift-Option", [.shift, .option]),
                              ("Shift-Control", [.shift, .control])] {
            let (chord, chordClient) = session()
            typeKeys(chord, chordClient, "tianqi")
            let first = chord.engine!.snapshot().candidates[0]
            check(!chord.handle(keyEvent(51, "\u{8}", flags), client: chordClient)
                  && chordClient.mutations.last == "insert:\(first)" && chord.engine!.snapshot().preedit.isEmpty,
                  "forget: \(name)-Backspace commits \(first) and passes through: \(chordClient.mutations)")
        }
        engine.clear()
        controller.refresh(client)
        print("PASS controller forget candidate: idle passthrough, consumed while composing, learned candidate forgotten without commit, Shift chord never toggles the mode, other Backspace chords unchanged")
    }
}
