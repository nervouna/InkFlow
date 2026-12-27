import InkFlowRime
@preconcurrency import InputMethodKit
import Carbon

@MainActor
@objc(InkFlowInputController)
final class InkFlowInputController: IFInputControllerShell, @unchecked Sendable {
    private static let selectionKeyLayout: TISInputSource? = {
        let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout.US"] as CFDictionary
        return (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource])?.first
    }()
    private var modeModifierArmed: ShortcutBinding?
    private var selectionKeyCount: Int?
    private var syllableDeletePress: NSEvent?

    nonisolated override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask(arrayLiteral: .keyDown, .keyUp, .flagsChanged).rawValue)
    }

    nonisolated override func mouseDown(onCharacterIndex index: Int, coordinate point: NSPoint,
                                        withModifier flags: Int,
                                        continueTracking keepTracking: UnsafeMutablePointer<ObjCBool>!,
                                        client sender: Any!) -> Bool {
        keepTracking?.pointee = false
        nonisolated(unsafe) let callbackClient = sender
        let shouldCommit = MainActor.assumeIsolated {
            voice.cancel(.editing)
            modeModifierArmed = nil
            guard !ai.isAccepting, ownsMarkedText, index >= 0, index != NSNotFound,
                  let activeClient = callbackClient as? IMKTextInput else { return false }
            let markedRange = activeClient.markedRange()
            guard markedRange.location >= 0, markedRange.location != NSNotFound, markedRange.length > 0,
                  markedRange.location <= Int.max - markedRange.length else { return false }
            return index < markedRange.location || index >= markedRange.location + markedRange.length
        }
        if shouldCommit { commitComposition(callbackClient) }
        return false
    }

    private func toggleConfiguredMode(client: IMKTextInput?, capturedAt: TimeInterval) {
        if let engine, engine.toggleASCIIMode(capturedAt: capturedAt) {
            let state = engine.snapshot()
            statusPresentation?.present(engine.requestedASCIIMode ? .english : .chinese, client: client,
                                        characterIndex: state.preedit.isEmpty ? 0 : state.cursor)
        }
    }

    private func handleModeShift(_ event: NSEvent, client: IMKTextInput?, capturedAt: TimeInterval) -> Bool {
        let binding = settings.shortcuts.binding(for: .inputMode)
        guard binding.isModifier, event.type == .flagsChanged, event.keyCode == binding.keyCode,
              !event.modifierFlags.contains(.function) else {
            modeModifierArmed = nil
            return false
        }
        if binding.modifierIsDown(event) {
            let alone = event.modifierFlags.intersection(ShortcutBinding.relevantFlags) == binding.flags
            modeModifierArmed = alone ? binding : nil
            return alone
        }
        let shouldToggle = modeModifierArmed == binding && event.modifierFlags.intersection(ShortcutBinding.relevantFlags).isEmpty
        modeModifierArmed = nil
        guard shouldToggle else { return false }
        toggleConfiguredMode(client: client, capturedAt: capturedAt)
        return true
    }

    private func handleControlShortcut(_ event: NSEvent, client: IMKTextInput?, capturedAt: TimeInterval) -> Bool {
        guard let action = [ShortcutAction.inputMode, .punctuation, .script].first(where: {
            settings.shortcuts.binding(for: $0).matches(event)
        }) else { return false }
        if event.isARepeat { return true }
        switch action {
        case .inputMode: toggleConfiguredMode(client: client, capturedAt: capturedAt)
        case .script:
            toggleInputOption(.traditional, enabledStatus: .traditional,
                              disabledStatus: .simplified, client: client)
        case .punctuation:
            toggleInputOption(.englishPunctuation, enabledStatus: .englishPunctuation,
                              disabledStatus: .chinesePunctuation, client: client)
        default: return false
        }
        return true
    }

    private func deleteSyllable(_ event: NSEvent, client sender: IMKTextInput?, capturedAt: TimeInterval,
                                attempt: IFInputLifecycleDiagnostics.SyllableDeleteAttempt) -> Bool {
        func consume(_ reason: InputDiagnosticReason) -> Bool {
            attempt.reason = reason
            return true
        }
        guard ownsMarkedText else {
            let held = syllableDeletePress != nil
            attempt.reason = held ? .heldRepeat : .idle
            return held
        }
        guard let sender else { return consume(.clientMissing) }
        guard sender as AnyObject === client() as AnyObject? else { return consume(.clientMismatch) }
        if !event.isARepeat { syllableDeletePress = event }
        let revision = inputRevision
        guard let press = syllableDeletePress else { return consume(.unarmedRepeat) }
        guard !secureInput() else { return consume(.secureInput) }
        guard let engine else { return consume(.engineMissing) }
        guard engine.available else { return consume(.engineUnavailable) }
        let state = engine.snapshot()
        guard state.cursor > 0 else { return consume(.noPreviousSpan) }
        guard !state.candidates.isEmpty else { return consume(.noCandidate) }
        guard state.preedit == deliveredPreedit else { return consume(.stalePreedit) }
        func skipEdit(_ reason: InputDiagnosticReason) -> Bool {
            attempt.reason = reason
            return false
        }
        func stillOwned() -> Bool {
            guard inputRevision == revision else { return skipEdit(.reentered) }
            guard syllableDeletePress === press, ownsMarkedText, self.engine === engine else {
                return skipEdit(.ownershipLost)
            }
            guard engine.available else { return skipEdit(.engineUnavailable) }
            guard !secureInput() else { return skipEdit(.secureInput) }
            return true
        }
        let mark = sender.markedRange()
        guard stillOwned() else { return true }
        guard mark.length == state.preedit.utf16.count, mark.location >= 0,
              mark.location < Int.max - mark.length else { return consume(.invalidMark) }
        let caret = NSRange(location: mark.location + state.cursor, length: 0)
        let selection = sender.selectedRange()
        guard stillOwned() else { return true }
        guard selection == caret || selection == mark else { return consume(.selectionMismatch) }
        func rangesMatch() -> Bool {
            guard stillOwned() else { return false }
            guard sender.selectedRange() == selection else { return skipEdit(.selectionChanged) }
            guard stillOwned() else { return false }
            guard sender.markedRange() == mark else { return skipEdit(.markChanged) }
            return stillOwned()
        }
        attempt.reason = .voiceBlocked
        let delivery = refreshWithInputDiagnostics(sender) {
            guard rangesMatch() else { return false }
            var path = InputDiagnosticReason.caret
            if selection == mark {
                var actual = mark
                let text = sender.string(from: mark, actualRange: &actual)
                guard rangesMatch() else { return false }
                if let text {
                    guard actual == mark, text.utf16.elementsEqual(state.preedit.utf16) else {
                        return skipEdit(.markTextConflict)
                    }
                    path = .verifiedSelection
                } else {
                    guard actual == NSRange(location: 0, length: 0) else { return skipEdit(.markTextUnavailable) }
                    guard self.rankingClient === sender as AnyObject else { return skipEdit(.clientBindingLost) }
                    path = .omittedComposition
                }
            }
            guard engine.snapshot() == state else { return skipEdit(.stateChanged) }
            attempt.path = path
            guard engine.input(0xff08, modifiers: 8, isRepeat: event.isARepeat, capturedAt: capturedAt) else {
                return skipEdit(.rimeDeclined)
            }
            attempt.reason = .deliveryInterrupted
            return true
        }
        attempt.delivery = delivery
        if delivery.markedTextClear { return consume(.clearIssued) }
        if delivery.markedTextUpdate {
            return consume(deliveredPreedit == state.preedit ? .rimeUnchanged : .markIssued)
        }
        return true
    }

    override func applySettings() {
        engine?.setConfiguration(candidateCount: settings.candidateCount, customPhrases: settings.customPhrases,
                                 inputPreferences: settings.inputPreferences)
        applyPresentationSettings()
        selectionKeyCount = nil
        syncAppliedSettings()
    }

    private func syncAppliedSettings() {
        if settings.inputSettingsError != engine?.configurationError {
            settings.inputSettingsError = engine?.configurationError
        }
        let count = engine?.candidateCount ?? 5
        guard count != selectionKeyCount else { return }
        selectionKeyCount = count
        if let selectionKeyLayout = Self.selectionKeyLayout { panel?.setSelectionKeysKeylayout(selectionKeyLayout) }
        let keys = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        panel?.setSelectionKeys(Array(keys.prefix(count)))
    }

    override func refresh(_ client: IMKTextInput?) {
        _ = refreshWithInputDiagnostics(client)
    }

    private func refreshWithInputDiagnostics(_ client: IMKTextInput?, fromKey: Bool = false,
                                             punctuation: PairedPunctuation? = nil,
                                             syllableEdit: (() -> Bool)? = nil) -> InputDeliveryDiagnostic {
        var delivery = InputDeliveryDiagnostic(clientPresent: client != nil, commitInsertion: false,
                                               markedTextUpdate: false, markedTextClear: false)
        guard !voice.blocksRime else { return delivery }
        let revision = inputRevision
        let previousPreeditCount = deliveredPreedit.count
        observeQualityVisibility()
        ai.beginRefresh(client: client)
        defer { ai.endRefresh() }
        let deliveringEngine = engine
        deliveringEngine?.beginDelivery()
        defer { deliveringEngine?.endDelivery() }
        if !fromKey { associateQualityClient(client) }
        guard revision == inputRevision else { return delivery }
        var commit: String
        if let syllableEdit {
            guard syllableEdit() else { return delivery }
            commit = ""
        } else {
            commit = engine?.takeCommit(recordQuality: false) ?? ""
        }
        if let punctuation, !commit.isEmpty, !secureInput() {
            commit = punctuation.replacingDelimiter(in: commit)
        }
        if !commit.isEmpty {
            let insertion = inputDiagnostics.insertionBegan(clientPresent: client != nil)
            ownsMarkedText = false
            qualityInsertionDepth += 1
            defer { qualityInsertionDepth -= 1 }
            delivery = InputDeliveryDiagnostic(clientPresent: client != nil, commitInsertion: client != nil,
                                               markedTextUpdate: false, markedTextClear: false)
            client?.insertText(commit, replacementRange: NSRange(location: NSNotFound, length: 0))
            inputDiagnostics.insertionFinished(insertion, clientPresent: client != nil)
            guard revision == inputRevision else { return delivery }
        }
        if !commit.isEmpty || qualityInsertionDepth == 0 {
            engine?.qualityRecorder?.commitDrained(commit, insertionIssued: !commit.isEmpty && client != nil,
                                                  clientID: syllableEdit == nil
                                                      ? client?.uniqueClientIdentifierString() : nil)
        }
        guard revision == inputRevision else { return delivery }
        let state = engine?.snapshot() ?? EngineSnapshot()
        if state.preedit.isEmpty, previousPreeditCount > 0 { engine?.applyConfigurationIfIdle() }
        if !state.preedit.isEmpty {
            inputDiagnostics.beginComposition()
            ownsMarkedText = true
            delivery = InputDeliveryDiagnostic(clientPresent: client != nil,
                                               commitInsertion: delivery.commitInsertion,
                                               markedTextUpdate: client != nil, markedTextClear: false)
            client?.setMarkedText(state.preedit, selectionRange: NSRange(location: state.cursor, length: 0),
                                  replacementRange: NSRange(location: NSNotFound, length: 0))
        } else if ownsMarkedText {
            inputDiagnostics.endComposition(.cleared)
            ownsMarkedText = false
            delivery = InputDeliveryDiagnostic(clientPresent: client != nil,
                                               commitInsertion: delivery.commitInsertion,
                                               markedTextUpdate: false, markedTextClear: client != nil)
            client?.setMarkedText("", selectionRange: NSRange(location: 0, length: 0),
                                  replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        guard revision == inputRevision else { return delivery }
        if settings.thunderMode {
            if !commit.isEmpty {
                thunderPresentation?.burst(.commit, client: client, characterIndex: 0)
            } else if state.preedit.count > previousPreeditCount {
                thunderPresentation?.burst(.preedit, client: client, characterIndex: max(state.cursor - 1, 0))
            }
        }
        deliveredPreedit = state.preedit
        strings = state.candidates
        syncAppliedSettings()
        updating = true
        candidatePresentation?.refreshCandidates(strings, highlight: state.highlight)
        updating = false
        didPresentCandidates()
        return delivery
    }

    nonisolated override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        nonisolated(unsafe) let callbackEvent = event
        nonisolated(unsafe) let callbackClient = sender
        return MainActor.assumeIsolated {
            let keyDown = callbackEvent?.type == .keyDown
            if keyDown { inputRevision &+= 1 }
            let revision = inputRevision
            let firstKey = keyDown ? inputDiagnostics.beginFirstKey() : nil
            let deletion: IFInputLifecycleDiagnostics.SyllableDeleteAttempt?
            if keyDown, let event = callbackEvent, event.keyCode == kVK_Delete,
               event.modifierFlags.intersection([.shift, .control, .option, .command, .function]) == .option {
                deletion = inputDiagnostics.beginSyllableDelete(isRepeat: event.isARepeat, firstKey: firstKey)
            } else {
                deletion = nil
            }
            @MainActor func finishFirstKey(_ handled: Bool, _ reason: InputDiagnosticReason,
                                           delivery: InputDeliveryDiagnostic? = nil) -> Bool {
                inputDiagnostics.finishFirstKey(firstKey, outcome: handled ? .handled : .passThrough,
                                                reason: reason, delivery: delivery)
                deletion?.finish(handled: handled, route: reason)
                return handled
            }
            if let deletion, revision != inputRevision {
                deletion.reason = .reentered
                return finishFirstKey(true, .rime)
            }
            if syllableDeletePress != nil, let event = callbackEvent,
               (event.type == .keyUp && event.keyCode == kVK_Delete) || (event.type == .keyDown && !event.isARepeat) {
                syllableDeletePress = nil
            }
            if let event = callbackEvent, event.type == .flagsChanged {
                VoiceDiagnostics.modifierArrival(keyCode: event.keyCode, flags: event.modifierFlags.rawValue)
            }
            if voice.isDelivering {
                let handled = callbackEvent.map { voice.handle($0, client: callbackClient as? IMKTextInput) } ?? false
                if voice.consumeLearningReadBarrier() {
                    return finishFirstKey(false, .voiceDeliveringPassThrough)
                }
                return finishFirstKey(handled, handled ? .voiceDeliveringHandled : .voiceDeliveringPassThrough)
            }
            guard !ai.isAccepting else {
                modeModifierArmed = nil
                return finishFirstKey(false, .aiAccepting)
            }
            if let callbackEvent {
                let handled = voice.handle(callbackEvent, client: callbackClient as? IMKTextInput)
                if voice.consumeLearningReadBarrier() {
                    modeModifierArmed = nil
                    return finishFirstKey(false, .voiceDeliveringPassThrough)
                }
                if handled {
                    modeModifierArmed = nil
                    return finishFirstKey(true, .voiceHandled)
                }
            }
            let entered = qualityClock.monotonic()
            let secureInput = secureInput()
            validateRankingContext(client: callbackClient as? IMKTextInput, secure: secureInput)
            if let callbackEvent, callbackEvent.type == .flagsChanged {
                associateQualityClient(callbackClient as? IMKTextInput)
                engine?.qualityRecorder?.setTimingCaptureEnabled(!secureInput)
                return handleModeShift(callbackEvent, client: callbackClient as? IMKTextInput, capturedAt: entered)
            }
            modeModifierArmed = nil
            observeQualityVisibility(at: entered)
            ai.validate()
            if let callbackEvent, handleControlShortcut(callbackEvent, client: callbackClient as? IMKTextInput, capturedAt: entered) {
                return finishFirstKey(true, .controlShortcut)
            }
            if let deletion, let event = callbackEvent {
                let handled = deleteSyllable(event, client: callbackClient as? IMKTextInput, capturedAt: entered,
                                             attempt: deletion)
                if revision != inputRevision {
                    deletion.reason = deletion.path == nil ? .reentered : .deliveryInterrupted
                }
                return finishFirstKey(handled, .rime)
            }
            if syllableDeletePress != nil, keyDown, let event = callbackEvent,
               event.keyCode == kVK_Delete, event.isARepeat {
                return finishFirstKey(true, .rime)
            }
            if let callbackEvent, callbackEvent.type == .keyDown, callbackEvent.keyCode == 48, callbackEvent.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
               ai.acceptSuggestion(callbackEvent, client: callbackClient as? IMKTextInput, entered: entered) {
                return finishFirstKey(true, .aiSuggestionAccepted)
            }
            if engine == nil, IFEngine.ready {
                engine = IFEngine(qualityStore: injectedQualityStore, qualityClock: qualityClock)
                applySettings()
            }
            guard let engine else {
                inputDiagnostics.engineAvailability(false, reason: .engineMissing)
                inputDiagnostics.finishFirstKey(firstKey, outcome: .skipped, reason: .engineMissing)
                return false
            }
            guard engine.available else {
                inputDiagnostics.engineAvailability(false)
                inputDiagnostics.finishFirstKey(firstKey, outcome: .skipped, reason: .engineUnavailable)
                return false
            }
            guard let callbackEvent, callbackEvent.type == .keyDown else { return false }
            inputDiagnostics.checkpointFirstKey(firstKey, stage: .routing)
            inputDiagnostics.engineAvailability(true)
            let client = callbackClient as? IMKTextInput
            associateQualityClient(client)
            guard revision == inputRevision else { return finishFirstKey(true, .rime) }
            engine.qualityRecorder?.setTimingCaptureEnabled(!secureInput)
            let punctuation = secureInput ? nil : prepareRankingContext(engine, client: client, event: callbackEvent)
            guard revision == inputRevision else { return finishFirstKey(true, .rime) }
            inputDiagnostics.checkpointFirstKey(firstKey, stage: .context)
            let handled = engine.event(callbackEvent, capturedAt: entered)
            inputDiagnostics.checkpointFirstKey(firstKey, stage: .rime)
            if !handled && !engine.snapshot().preedit.isEmpty { engine.commit(capturedAt: entered) }
            inputDiagnostics.checkpointFirstKey(firstKey, stage: .commit)
            let delivery = refreshWithInputDiagnostics(client, fromKey: true, punctuation: handled ? punctuation : nil)
            inputDiagnostics.checkpointFirstKey(firstKey, stage: .refresh)
            return finishFirstKey(handled, .rime, delivery: delivery)
        }
    }

    nonisolated override func deactivateServer(_ sender: Any!) {
        MainActor.assumeIsolated {
            modeModifierArmed = nil
            syllableDeletePress = nil
        }
        super.deactivateServer(sender)
    }

    nonisolated override func candidates(_ sender: Any!) -> [Any]! {
        MainActor.assumeIsolated { strings }
    }

    nonisolated override func candidateSelected(_ candidate: NSAttributedString!) {
        let text = candidate?.string
        MainActor.assumeIsolated {
            guard !voice.blocksRime, !ai.isAccepting, !updating, let text, let index = strings.firstIndex(of: text) else { return }
            let entered = qualityClock.monotonic()
            let activeClient = client()
            validateRankingContext(client: activeClient, secure: secureInput())
            associateQualityClient(activeClient)
            observeQualityVisibility(at: entered)
            engine?.select(index, trigger: .panel, ambiguousText: strings.filter { $0 == text }.count > 1,
                           capturedAt: entered)
            refresh(client())
        }
    }

    nonisolated override func candidateSelectionChanged(_ candidate: NSAttributedString!) {
        let text = candidate?.string
        MainActor.assumeIsolated {
            guard !voice.blocksRime, !ai.isAccepting, !updating, let text, let index = strings.firstIndex(of: text) else { return }
            let activeClient = client()
            validateRankingContext(client: activeClient, secure: secureInput())
            observeQualityVisibility()
            engine?.highlight(index)
            refresh(activeClient)
        }
    }

    nonisolated override func commitComposition(_ sender: Any!) {
        nonisolated(unsafe) let callbackClient = sender
        MainActor.assumeIsolated {
            if voice.blocksRime {
                voice.clientRequestedCommit(callbackClient as? IMKTextInput)
                return
            }
            guard !ai.isAccepting else { return }
            let entered = qualityClock.monotonic()
            ai.invalidate(.commit)
            let activeClient = (callbackClient as? IMKTextInput) ?? client()
            validateRankingContext(client: activeClient, secure: secureInput())
            associateQualityClient(activeClient)
            observeQualityVisibility(at: entered)
            engine?.commit(capturedAt: entered)
            refresh(activeClient)
            candidatePresentation?.hideCandidates()
            observeQualityVisibility()
        }
    }
}
