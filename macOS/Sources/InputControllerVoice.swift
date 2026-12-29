import InkFlowRime
import InkFlowDomain
@preconcurrency import InputMethodKit
import Carbon
import Combine

extension VoicePolishFormat {
    init(_ options: InputPreferences) {
        self.init(traditional: options[.traditional], englishPunctuation: options[.englishPunctuation],
                  cornerQuotes: options[.cornerQuotes])
    }
}

struct VoiceForeground: Equatable {
    let bundleID: String
    let pid: pid_t
    @MainActor static func current() -> Self? {
        guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier else { return nil }
        return Self(bundleID: bundle, pid: app.processIdentifier)
    }
}

@MainActor
final class IFInputControllerVoice {
    typealias CorrectionOverride = @MainActor (VoicePolishInput, VoicePolishPrompt.Style,
                                               VoicePolishFormat) async throws -> VoicePolishDecision
    private struct Target {
        let client: IMKTextInput
        let proxy: ObjectIdentifier
        let app: VoiceForeground
        func sameIdentity(_ other: Self) -> Bool {
            proxy == other.proxy && app == other.app
        }
    }
    private static weak var activeOwner: IFInputControllerVoice?
    static var personalDataIdle: Bool { activeOwner == nil }
    private weak var controller: IFInputControllerShell?
    private var target: Target?
    private var cleanupPending: Target?
    private var cleanupLeavesMarkedText = false
    private var epoch: UInt64 = 0
    private var token: UUID?
    private var session: VoiceSession?
    private var startTask: Task<Void, Never>?
    private var ownsVoiceMark = false
    private var selectedTextTransaction = false
    private var held = false
    private var stopped = false
    private var pendingStop: UUID?
    private var starting = false
    private var deliveryDepth = 0
    private var deliveryEngine: IFEngine?
    private var nativeGeneration: UInt64 = 0
    private let learning = VoiceLearningCoordinator()
    private var learningTarget: Target?
    private var learningReadTask: Task<Void, Never>?
    private var learningExpiryTask: Task<Void, Never>?
    private var learningPersistenceTask: Task<Void, Never>?
    private var learningReadBarrier = false
    private var rejectionLimiter = VoiceDiagnostics.StartRejectionLimiter()
    var reportStartRejection: (VoiceDiagnostics.StartRejection) -> Void = VoiceDiagnostics.rejectStart
    var foreground: @MainActor () -> VoiceForeground? = VoiceForeground.current
    var currentClient: (() -> IMKTextInput?)?
    var lexicon: () -> VoiceLexiconSnapshot = { IFEngine.voiceLexicon.snapshot }
    var aliasLexicon: (() -> VoiceAliasSnapshot)?
    var learnCorrection: ((VoiceLearnedCorrection) -> Bool)?
    var recordEffectiveness: ((QualityEffectivenessEvent) -> Void)?
    var learningObservationDelay: Duration {
        get { learning.observationDelay }
        set { learning.observationDelay = newValue }
    }
    var learningUndoGrace: Duration {
        get { learning.undoGrace }
        set { learning.undoGrace = newValue }
    }
    var hasPendingCorrection: Bool { learning.hasPendingCorrection }
    var hasLearningObservation: Bool { learning.hasObservation }
    var correctionOverride: CorrectionOverride?
    var sessionLimits = VoiceSession.Limits()
    var isActive: Bool { token != nil || starting }
    var isDelivering: Bool { deliveryDepth > 0 }
    var blocksRime: Bool { isActive || isDelivering }

    private var shortcutChanges: AnyCancellable?
    func configure(_ controller: IFInputControllerShell) {
        self.controller = controller
        shortcutChanges = controller.settings.shortcuts.$revision.dropFirst().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel(.editing) }
        }
    }


    func controllerActivated() {
        if let owner = Self.activeOwner, owner !== self { owner.cancel(.deactivated) }
        cancel(.deactivated)
    }

    func controllerDeactivated(_ sender: IMKTextInput?) {
        guard !isDelivering, ownsVoiceMark, let target, let sender,
              target.proxy == ObjectIdentifier(sender as AnyObject), controller?.secureInput() == false else {
            cancel(.deactivated); return
        }
        let capturedEpoch = epoch
        beginDelivery()
        defer { endDelivery() }
        guard epoch == capturedEpoch else { return }
        let hadSelectedText = selectedTextTransaction
        cancel(.deactivated)
        guard !hadSelectedText else { return }
        guard epoch == capturedEpoch &+ 1, controller?.secureInput() == false else { return }
        sender.setMarkedText("", selectionRange: NSRange(location: 0, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    private var pressedModifiers: Set<UInt16> = []
    private var gestureBinding: ShortcutBinding?
    private var firstTapBinding: ShortcutBinding?
    private var gestureGeneration: UInt64 = 0
    private var rightDownAt: TimeInterval?
    private var firstTapDown: TimeInterval?
    private var secondTap = false
    private var cancelHold: (() -> Void)?
    var gestureTime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var scheduleHold: (@escaping @MainActor () -> Void) -> (() -> Void) = { fire in
        let task = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            fire()
        }
        return { task.cancel() }
    }

    private func resetGesture() {
        gestureGeneration &+= 1
        cancelHold?(); cancelHold = nil
        rightDownAt = nil; firstTapDown = nil; secondTap = false
        gestureBinding = nil; firstTapBinding = nil
    }

    private func gestureDown(_ binding: ShortcutBinding, holdBinding: ShortcutBinding,
                             toggleBinding: ShortcutBinding, client: IMKTextInput?) -> Bool {
        if rightDownAt != nil { return gestureBinding == binding }
        guard !isDelivering || ownsVoiceMark else { return false }
        let now = gestureTime()
        secondTap = binding == toggleBinding && firstTapBinding == binding && (firstTapDown.map { now - $0 <= 0.350 } ?? false)
        rightDownAt = now; gestureBinding = binding
        gestureGeneration &+= 1
        let generation = gestureGeneration, expected = epoch, app = foreground()
        if !isActive {
            if let owner = Self.activeOwner, owner !== self { owner.cancel(.deactivated) }
            Self.activeOwner = self
        }
        if binding == holdBinding {
            cancelHold = scheduleHold { [weak self] in
                guard let self, self.epoch == expected, self.gestureGeneration == generation,
                      self.rightDownAt == now, self.controller?.settings.shortcuts.binding(for: .voiceHold) == binding else { return }
                self.firstTapDown = nil; self.firstTapBinding = nil; self.secondTap = false
                guard !self.isActive, !self.isDelivering else { return }
                let current = self.currentClient.map { $0() } ?? self.controller?.client()
                guard let client, let current, ObjectIdentifier(client as AnyObject) == ObjectIdentifier(current as AnyObject),
                      self.foreground() == app else { self.resetGesture(); return }
                self.held = true; self.start(client: client)
                if !self.isActive { self.held = false }
            }
        }
        return true
    }

    private func gestureUp(_ binding: ShortcutBinding, toggleBinding: ShortcutBinding, client: IMKTextInput?) -> Bool {
        guard gestureBinding == binding, let down = rightDownAt else { return false }
        cancelHold?(); cancelHold = nil; rightDownAt = nil; gestureBinding = nil
        if held {
            firstTapDown = nil; firstTapBinding = nil; secondTap = false; held = false; stop(); return true
        }
        guard gestureTime() - down < 0.250 else { firstTapDown = nil; firstTapBinding = nil; secondTap = false; return true }
        if secondTap && binding == toggleBinding {
            firstTapDown = nil; firstTapBinding = nil; secondTap = false
            if isActive { stop() }
            else if !isDelivering { start(client: client) }
        } else if binding == toggleBinding { firstTapDown = down; firstTapBinding = binding }
        return true
    }

    func handle(_ event: NSEvent, client: IMKTextInput?) -> Bool {
        learningReadBarrier = false
        considerLearningEvent(event, client: client)
        let flags = event.modifierFlags.intersection(ShortcutBinding.relevantFlags)
        let holdBinding = controller?.settings.shortcuts.binding(for: .voiceHold) ?? .rightShift
        let toggleBinding = controller?.settings.shortcuts.binding(for: .voiceToggle) ?? .rightShift
        if event.type == .flagsChanged {
            if flags.isEmpty { pressedModifiers.removeAll() }
            if let changed = ShortcutBinding.allCases.first(where: { $0.keyCode == event.keyCode }) {
                if changed.modifierIsDown(event) { pressedModifiers.insert(event.keyCode) }
                else { pressedModifiers.remove(event.keyCode) }
            }
            if let binding = gestureBinding, !binding.isModifier {
                if flags == binding.flags { return false }
                if !flags.isSubset(of: binding.flags) {
                    cancel(.editing)
                    return false
                }
                let wasHeld = held
                held = false; resetGesture()
                if wasHeld { stop() }
                return false
            }
            if let binding = [holdBinding,toggleBinding].first(where: { $0.isModifier && $0.keyCode == event.keyCode }),
               pressedModifiers.count <= 1, !event.modifierFlags.contains(.function), flags.isSubset(of: binding.flags) {
                if binding.modifierIsDown(event) {
                    return gestureDown(binding, holdBinding: holdBinding, toggleBinding: toggleBinding, client: client)
                }
                return gestureUp(binding, toggleBinding: toggleBinding, client: client)
            }
            if let binding = firstTapBinding, !binding.isModifier, flags.isSubset(of: binding.flags) { return false }
            resetGesture()
            if held { cancel(.editing) }
            return false
        }
        if event.type == .keyUp, let binding = gestureBinding, !binding.isModifier, event.keyCode == binding.keyCode {
            return gestureUp(binding, toggleBinding: toggleBinding, client: client)
        }
        if event.type == .keyDown {
            if let binding = [holdBinding,toggleBinding].first(where: { $0.matches(event) }) {
                if event.isARepeat { return gestureBinding == binding }
                if gestureBinding != nil && gestureBinding != binding {
                    resetGesture()
                    if held { cancel(.editing) }
                }
                return gestureDown(binding, holdBinding: holdBinding, toggleBinding: toggleBinding, client: client)
            }
            if !isDelivering || !held { resetGesture() }
            guard isActive else { return false }
            if event.keyCode == UInt16(kVK_Escape) {
                let passesToSelectedTextHost = selectedTextTransaction
                cancel(.escape)
                return !passesToSelectedTextHost
            }
            if !isDelivering { cancel(.editing) }
        }
        return false
    }

    func consumeLearningReadBarrier() -> Bool {
        defer { learningReadBarrier = false }
        return learningReadBarrier
    }

    private func start(client: IMKTextInput?) {
        let entryEpoch = epoch
        discardLearningObservation(reason: .cancelled)
        guard epoch == entryEpoch else { return }
        func reject(_ reason: VoiceDiagnostics.StartRejection) {
            if rejectionLimiter.admit(reason) { reportStartRejection(reason) }
        }
        guard let controller, let engine = controller.engine, engine.available else {
            reject(.engine); return
        }
        guard engine.snapshot().preedit.isEmpty, !controller.ownsMarkedText else {
            reject(.busy); return
        }
        let secureInput = controller.secureInput()
        guard !secureInput else {
            reject(.secure); return
        }
        guard IFEngine.allSessionsIdle else {
            reject(.busy); return
        }
        guard controller.settings.voice.service.isReady else { show(.voiceNotReady, client: client); return }
        let snapshot = lexicon()
        let aliasSnapshot = aliasLexicon?() ?? engine.readVoiceAliases(generation: snapshot.generation,
                                                                       revision: snapshot.revision)
        guard Self.activeOwner?.isDelivering != true else { reject(.busy); return }
        if let owner = Self.activeOwner, owner !== self { owner.cancel(.deactivated) }
        epoch &+= 1; let expected = epoch
        starting = true; beginDelivery()
        Self.activeOwner = self
        defer { starting = false; endDelivery() }
        guard let captured = readTarget(epoch: expected, onReject: reject) else { return }
        guard let client else { reject(.client); return }
        guard captured.proxy == ObjectIdentifier(client as AnyObject) else {
            reject(.proxy); return
        }
        let selection = captured.client.selectedRange()
        guard epoch == expected else { reject(.stale); return }
        guard !controller.secureInput() else { reject(.secure); return }
        let unknownSelection = selection.location == NSNotFound && (selection.length == NSNotFound || selection.length == 0)
        guard unknownSelection || AIClientAnchor.valid(selection) else {
            reject(.selection); return
        }
        guard epoch == expected else { reject(.stale); return }
        target = captured
        selectedTextTransaction = !unknownSelection && selection.length > 0
        nativeGeneration = snapshot.generation; stopped = false; ownsVoiceMark = false
        let correct = correction(settings: controller.settings, app: captured.app, epoch: expected)
        var showingCorrection: Bool?
        let updateStoppedStatus = { [weak self] in
            guard let self, self.epoch == expected, self.stopped, let session = self.session else { return }
            let pending = session.hasPendingCorrection
            guard showingCorrection != pending else { return }
            showingCorrection = pending
            if pending { self.show(.voiceCorrecting) }
            else { self.controller?.statusPresentation?.hide() }
        }
        let model = VoiceSession(limits: sessionLimits, aliases: aliasSnapshot, onAliasHit: { [weak self] count in
            self?.emitEffectiveness(.init(source: .voiceAlias, event: .hit, count: count))
        }, correct: correct,
            onPreview: { [weak self] text in self?.preview(text, epoch: expected) },
            onCommit: { [weak self] commit in
                updateStoppedStatus()
                self?.commit(commit, epoch: expected)
            },
            onRequestFinalize: { [weak self] id in
                guard let self, self.epoch == expected else { return }
                self.stopped = true
                VoiceDiagnostics.emit(.tail, id: id)
                updateStoppedStatus()
                guard self.epoch == expected else { return }
                self.controller?.settings.voice.service.stop(id: id)
            }, onFinish: { [weak self] outcome in
                self?.finish(outcome, epoch: expected)
            })
        session = model
        let id = model.start(continuous: !held)
        token = id
        controller.ai.invalidate(.commit)
        guard token == id, epoch == expected else { return }
        controller.candidatePresentation?.hideCandidates()
        guard token == id, epoch == expected else { return }
        let meter = VoiceLevelMeter()
        show(held ? .voiceRecordingHold(meter) : .voiceRecordingToggle(meter))
        guard token == id, epoch == expected else { return }
        let phrases = controller.settings.customPhrases
        startTask = Task { @MainActor [weak self] in
            guard let self, self.epoch == expected, self.validate() else { return }
            let callbacks = AppleVoiceRecognizer.Callbacks(
                onFinal: { [weak self] text in
                    guard let self, self.epoch == expected, self.validate() else { return }
                    self.session?.receiveFinal(text, id: id)
                    updateStoppedStatus()
                }, onVolatile: { [weak self] text in
                    guard let self, self.epoch == expected, self.validate() else { return }
                    self.session?.receiveVolatile(text, id: id)
                }, onFinalized: { [weak self] in
                    guard let self, self.epoch == expected, self.validate() else { return }
                    self.session?.finalized(id: id)
                }, onFailure: { [weak self] in
                    guard let self, self.epoch == expected else { return }
                    self.session?.recognitionFailed(id: id)
                }, meter: meter)
            self.controller?.settings.voice.service.start(id: id, snapshot: snapshot.includingCustomPhrases(phrases), callbacks: callbacks)
            if self.epoch == expected, self.stopped { self.controller?.settings.voice.service.stop(id: id) }
        }
    }

    private func correction(settings: IFSettings, app: VoiceForeground, epoch expected: UInt64)
        -> VoiceSession.Correction? {
        guard settings.voicePolishEnabled, !(settings.voice.service is VoiceRecognitionFixture) else { return nil }
        let configuration = settings.smart.configuration
        let style: VoicePolishPrompt.Style
        if let rule = settings.enabledVoicePolishRule(for: app.bundleID) {
            style = .custom(rule.prompt)
        } else {
            style = .defaultStyle
        }
        let format = VoicePolishFormat(settings.inputPreferences)
        let correctionOverride = correctionOverride
        var sequence = 0
        return { [weak self] input in
            guard let self, self.epoch == expected, let id = self.token else { throw CancellationError() }
            sequence += 1
            let index = sequence
            let started = ContinuousClock.now
            VoiceDiagnostics.emit(.correcting, id: id, sequence: index)
            do {
                let result: VoicePolishDecision
                if let correctionOverride {
                    result = try await correctionOverride(input, style, format)
                } else {
                    result = try await VoiceCorrectionClient().correct(input: input, style: style, format: format,
                                                                        configuration: configuration)
                }
                try Task.checkCancellation()
                let duration = started.duration(to: .now).components
                let ms = duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000
                VoiceDiagnostics.emit(.corrected, id: id, milliseconds: Int(ms), sequence: index)
                return result
            } catch {
                VoiceDiagnostics.emit(Task.isCancelled || error is CancellationError ? .cancelled : .fallback,
                    id: id, reason: .correction, sequence: index, error: error)
                throw error
            }
        }
    }

    func stop() {
        guard let token, !stopped else { return }
        if isDelivering { pendingStop = token; return }
        stopped = true; session?.stop(id: token)
    }

    func clientRequestedCommit(_ sender: IMKTextInput?) {
        guard isActive else { return }
        VoiceDiagnostics.clientCommit()
        guard !isDelivering else { return }
        guard let sender, let target, target.proxy == ObjectIdentifier(sender as AnyObject) else {
            cancel(.deactivated); return
        }
        cancel(.editing)
    }

    @discardableResult func validate() -> Bool {
        guard let expected = target, token != nil else { return false }
        guard controller?.engine?.available == true, lexicon().generation == nativeGeneration,
              let actual = readTarget(epoch: epoch), expected.sameIdentity(actual) else {
            cancel(controller?.secureInput() == true ? .secureInput : .targetChanged); return false
        }
        return true
    }

    private func preview(_ text: String, epoch expected: UInt64) {
        guard epoch == expected, !isDelivering, validate(), let owned = target else { return }
        let count = text.utf16.count
        guard count <= 16_000 else { cancel(.invalidRange); return }
        beginDelivery()
        defer { endDelivery() }
        ownsVoiceMark = count > 0
        owned.client.setMarkedText(text, selectionRange: NSRange(location: count, length: 0),
                                   replacementRange: NSRange(location: NSNotFound, length: 0))
        guard epoch == expected else { return }
        _ = validate()
    }

    func cancel(_ reason: VoiceDiagnostics.Reason = .deactivated) {
        let entryEpoch = epoch
        discardLearningObservation(reason: effectivenessReason(reason))
        guard epoch == entryEpoch else { return }
        if reason == .deactivated { pressedModifiers.removeAll() }
        resetGesture()
        held = false
        guard isActive || isDelivering else {
            if reason == .deactivated || reason == .targetChanged || reason == .secureInput {
                epoch &+= 1; cleanupPending = nil; cleanupLeavesMarkedText = false
            }
            return
        }
        let oldToken = token, oldModel = session, oldTarget = ownsVoiceMark ? target : nil
        let oldSelectedTextTransaction = selectedTextTransaction
        epoch &+= 1; token = nil; session = nil; target = nil; starting = false; held = false
        let cancellationEpoch = epoch
        ownsVoiceMark = false
        selectedTextTransaction = false
        pendingStop = nil
        startTask?.cancel(); startTask = nil
        let lostTarget = reason == .deactivated || reason == .targetChanged || reason == .secureInput
        if lostTarget { cleanupPending = nil; cleanupLeavesMarkedText = false }
        if let oldToken {
            oldModel?.cancel(id: oldToken)
            controller?.settings.voice.service.cancel()
            VoiceDiagnostics.emit(.cancelled, id: oldToken, reason: reason, sequence: oldModel?.committedCount)
        }
        if !isDelivering, token == nil, Self.activeOwner === self { Self.activeOwner = nil }
        guard epoch == cancellationEpoch else { return }
        controller?.statusPresentation?.hide()
        if !lostTarget, epoch == cancellationEpoch, let oldTarget {
            if isDelivering {
                cleanupPending = oldTarget
                cleanupLeavesMarkedText = oldSelectedTextTransaction
            }
            else if oldSelectedTextTransaction { return }
            else { clearMark(oldTarget) }
        }
    }

    private func commit(_ commit: VoiceSession.Commit, epoch expected: UInt64) {
        guard epoch == expected, let id = token, validate(), let owned = target else { return }
        beginDelivery()
        defer { endDelivery() }
        discardLearningObservation()
        let insertionStart = selectedTextTransaction ? nil :
            ownedInsertionStart(owned.client, expected: owned, revision: expected)
        guard epoch == expected, validate() else { return }
        VoiceDiagnostics.emit(.submitted, id: id, sequence: commit.sequence)
        guard epoch == expected, validate() else { return }
        ownsVoiceMark = false
        selectedTextTransaction = false
        owned.client.insertText(commit.text, replacementRange: NSRange(location: NSNotFound, length: 0))
        VoiceDiagnostics.emit(.insertionReturned, id: id, sequence: commit.sequence)
        let retained = commit.segment.aliases.retainedHitCount(in: commit.text)
        if retained > 0 {
            emitEffectiveness(.init(source: .voiceAlias, event: .laterReuse, count: retained))
        }
        guard epoch == expected, let insertionStart else { return }
        let observation = VoiceCorrectionObservation.capture(
            operationID: UUID(), client: owned.client, sessionRevision: expected,
            insertionRange: NSRange(location: insertionStart, length: commit.text.utf16.count),
            rawFinal: commit.segment.raw, insertedFinal: commit.text,
            validateTarget: {
                self.currentLearningTarget(owned.client, expected: owned, revision: expected)
            })
        if let observation {
            learningTarget = owned
            scheduleLearningExpiry(learning.begin(observation))
        }
    }

    private func finish(_ outcome: VoiceSession.Outcome, epoch expected: UInt64) {
        guard epoch == expected, token != nil else { return }
        switch outcome {
        case .cancelled: cancel(.deactivated)
        case .failed:
            cancel(.recognition)
            guard epoch == expected &+ 1 else { return }
            show(.voiceFailed)
        case .completed(let fallback):
            emitEffectiveness(.init(source: .voiceSession, event: .finalized))
            guard epoch == expected, validate(), let owned = target else { return }
            if session?.committedCount == 0 {
                cancel(.none)
                return
            }
            beginDelivery()
            defer { endDelivery() }
            cleanupPending = ownsVoiceMark ? owned : nil
            resetGesture()
            token = nil
            session = nil
            target = nil
            held = false
            ownsVoiceMark = false
            selectedTextTransaction = false
            pendingStop = nil
            startTask?.cancel()
            startTask = nil
            controller?.settings.voice.service.cancel()
            guard epoch == expected else { return }
            controller?.statusPresentation?.hide()
            if fallback, let actual = readTarget(epoch: expected), owned.sameIdentity(actual) {
                show(.voiceFallback, client: owned.client)
            }
        }
    }

    private func beginDelivery() {
        if deliveryDepth == 0 { deliveryEngine = controller?.engine; deliveryEngine?.beginDelivery() }
        deliveryDepth += 1
    }

    private func ownedInsertionStart(_ client: IMKTextInput, expected: Target, revision: UInt64) -> Int? {
        guard currentLearningTarget(client, expected: expected, revision: revision) else { return nil }
        let mark = client.markedRange()
        guard currentLearningTarget(client, expected: expected, revision: revision) else { return nil }
        if AIClientAnchor.valid(mark), mark.length > 0 { return mark.location }
        let selection = client.selectedRange()
        guard currentLearningTarget(client, expected: expected, revision: revision),
              AIClientAnchor.valid(selection), selection.length == 0 else { return nil }
        return selection.location
    }

    private func considerLearningEvent(_ event: NSEvent, client: IMKTextInput?) {
        guard event.type == .keyDown else { return }
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        let undo = flags == .command && event.keyCode == UInt16(kVK_ANSI_Z)
        let paste = flags == .command && event.keyCode == UInt16(kVK_ANSI_V)
        let deletion = flags.isEmpty && (event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete))
        let directText = flags.isEmpty && !(event.charactersIgnoringModifiers ?? "").isEmpty &&
            event.keyCode != UInt16(kVK_Return) && event.keyCode != UInt16(kVK_Tab) && event.keyCode != UInt16(kVK_Escape)
        let transition = learning.receiveKey(undo ? .undo : (paste || deletion || directText ? .edit : .otherKey))
        guard case .selection(let ticket) = transition else {
            applyLearningTransition(transition, client: client); return
        }
        guard let client, let observation = learning.observation(for: ticket),
              currentLearningTarget(client, observation: observation, revision: observation.sessionRevision) else {
            learningReadBarrier = true
            if learning.isCurrent(ticket) { discardLearningObservation(reason: .unrelatedEdit) }
            return
        }
        guard let evidence = observation.editEvidence(client: client, sessionRevision: observation.sessionRevision,
            secure: controller?.secureInput() ?? true, validateTarget: {
                self.learning.isCurrent(ticket) && self.currentLearningTarget(client, observation: observation,
                                                                             revision: observation.sessionRevision)
            }) else {
            learningReadBarrier = true
            if learning.isCurrent(ticket) { discardLearningObservation(reason: .unrelatedEdit) }
            return
        }
        applyLearningTransition(learning.attribute(selection: evidence.selection, target: evidence.target,
                                                   ticket: ticket), client: client)
    }

    private func scheduleLearningRead(_ ticket: VoiceLearningCoordinator.Ticket, client: IMKTextInput?, persistence: Bool) {
        guard learning.isCurrent(ticket) else { return }
        let task = Task { @MainActor [weak self, weak client] in
            do { try await Self.waitForLearningWake(ticket) } catch { return }
            guard let self, self.learning.isCurrent(ticket) else { return }
            guard let client, let observation = self.learning.observation(for: ticket),
                  self.currentLearningTarget(client, revision: observation.sessionRevision) else {
                self.applyLearningTransition(self.learning.completeRead(ticket, evidence: nil), client: client); return
            }
            let evidence = observation.readEvidence(client: client, sessionRevision: observation.sessionRevision,
                secure: self.controller?.secureInput() ?? true, validateTarget: {
                    self.learning.isCurrent(ticket) && self.currentLearningTarget(client, observation: observation,
                                                                                 revision: observation.sessionRevision)
                })
            guard self.learning.isCurrent(ticket) else { return }
            let finalEvidence = evidence != nil && self.currentLearningTarget(client, observation: observation,
                revision: observation.sessionRevision) ? evidence : nil
            self.applyLearningTransition(self.learning.completeRead(ticket, evidence: finalEvidence), client: client)
        }
        if persistence { learningPersistenceTask?.cancel(); learningPersistenceTask = task }
        else { learningReadTask?.cancel(); learningReadTask = task }
    }

    private func scheduleLearningExpiry(_ ticket: VoiceLearningCoordinator.Ticket) {
        learningExpiryTask?.cancel()
        learningExpiryTask = Task { @MainActor [weak self] in
            do { try await Self.waitForLearningWake(ticket) } catch { return }
            guard let self else { return }
            self.applyLearningTransition(self.learning.expire(ticket))
        }
    }

    private static func waitForLearningWake(_ ticket: VoiceLearningCoordinator.Ticket) async throws {
        while ContinuousClock.now < ticket.deadline {
            try await Task.sleep(for: ContinuousClock.now.duration(to: ticket.deadline))
        }
        try Task.checkCancellation()
    }

    private func applyLearningTransition(_ transition: VoiceLearningCoordinator.Transition, client: IMKTextInput? = nil) {
        switch transition {
        case .ignored, .selection: break
        case .read(let ticket): scheduleLearningRead(ticket, client: client, persistence: false)
        case .detected(let ticket, let milliseconds):
            emitEffectiveness(.init(source: .voiceCorrection, event: .detected, milliseconds: milliseconds))
            scheduleLearningRead(ticket, client: client, persistence: true)
        case .ended(let reason):
            clearLearningTasks()
            if let reason {
                emitEffectiveness(.init(source: .voiceCorrection, event: .rejected, reason: qualityReason(reason)))
            }
        case .ready(let action):
            clearLearningTasks()
            guard let correction = learning.takeLearningAction(action) else { return }
            let learned = learnCorrection?(correction) ?? controller?.engine?.learnVoiceCorrection(correction) ?? false
            emitEffectiveness(.init(source: .voiceCorrection, event: learned ? .learned : .rejected,
                                    reason: learned ? nil : .storageFailure))
        }
    }

    private func currentLearningTarget(_ client: IMKTextInput, revision: UInt64) -> Bool {
        guard let learningTarget else { return false }
        return currentLearningTarget(client, expected: learningTarget, revision: revision)
    }

    private func currentLearningTarget(_ client: IMKTextInput, expected: Target,
                                       revision: UInt64) -> Bool {
        guard let current = readTarget(epoch: revision) else { return false }
        return expected.sameIdentity(current) && current.proxy == ObjectIdentifier(client as AnyObject)
    }

    private func currentLearningTarget(_ client: IMKTextInput,
                                       observation: VoiceCorrectionObservation,
                                       revision: UInt64) -> Bool {
        guard currentLearningTarget(client, revision: revision),
              observation.matchesTarget(client: client, sessionRevision: revision) else { return false }
        return currentLearningTarget(client, revision: revision)
    }

    private func discardLearningObservation(reason: VoiceLearningCoordinator.Reason? = nil) {
        applyLearningTransition(learning.cancel(reason: reason))
    }

    private func clearLearningTasks() {
        learningReadTask?.cancel(); learningReadTask = nil
        learningExpiryTask?.cancel(); learningExpiryTask = nil
        learningPersistenceTask?.cancel(); learningPersistenceTask = nil
        learningTarget = nil
    }

    private func emitEffectiveness(_ event: QualityEffectivenessEvent) {
        if let recordEffectiveness { recordEffectiveness(event) }
        else { controller?.engine?.qualityRecorder?.recordEffectiveness(event) }
    }

    private func effectivenessReason(_ reason: VoiceDiagnostics.Reason) -> VoiceLearningCoordinator.Reason {
        switch reason {
        case .deactivated: .deactivated
        case .secureInput: .secure
        case .targetChanged: .clientDrift
        case .invalidRange: .invalidRange
        case .editing: .unrelatedEdit
        default: .cancelled
        }
    }

    private func qualityReason(_ reason: VoiceLearningCoordinator.Reason) -> QualityEffectivenessReason {
        switch reason {
        case .immediateUndo: .immediateUndo
        case .unrelatedEdit: .unrelatedEdit
        case .timeout: .timeout
        case .unavailable: .unavailable
        case .clientDrift: .clientDrift
        case .cancelled: .cancelled
        case .deactivated: .deactivated
        case .secure: .secure
        case .invalidRange: .invalidRange
        }
    }

    private func endDelivery() {
        deliveryDepth = max(0, deliveryDepth - 1)
        if deliveryDepth == 0 { deliveryEngine?.endDelivery(); deliveryEngine = nil }
        if deliveryDepth == 0, let pending = cleanupPending {
            let leaveMarkedText = cleanupLeavesMarkedText
            cleanupPending = nil; cleanupLeavesMarkedText = false
            if leaveMarkedText { }
            else { clearMark(pending) }
        }
        if deliveryDepth == 0, let pending = pendingStop {
            pendingStop = nil
            if token == pending { stop() }
        }
        if deliveryDepth == 0, token == nil, Self.activeOwner === self { Self.activeOwner = nil }
    }

    private func clearMark(_ owned: Target) {
        guard let actual = readTarget(epoch: epoch), owned.sameIdentity(actual) else { return }
        beginDelivery()
        defer { endDelivery() }
        owned.client.setMarkedText("", selectionRange: NSRange(location: 0, length: 0),
                                   replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    private func readTarget(epoch expected: UInt64,
                            onReject: ((VoiceDiagnostics.StartRejection) -> Void)? = nil) -> Target? {
        func reject(_ reason: VoiceDiagnostics.StartRejection) -> Bool {
            onReject?(reason)
            return false
        }
        guard let controller else { onReject?(.engine); return nil }

        func secureCheckpoint() -> Bool {
            guard epoch == expected else { return reject(.stale) }
            let secure = controller.secureInput()
            guard epoch == expected else { return reject(.stale) }
            return !secure || reject(.secure)
        }

        func focusedClient() -> IMKTextInput? {
            guard secureCheckpoint() else { return nil }
            let value = currentClient.map { $0() } ?? controller.client()
            guard epoch == expected else { onReject?(.stale); return nil }
            guard secureCheckpoint() else { return nil }
            guard let value else { onReject?(.client); return nil }
            return value
        }

        func stable(_ client: IMKTextInput, app expectedApp: VoiceForeground? = nil) -> Bool {
            guard secureCheckpoint(), let focused = focusedClient() else { return false }
            guard ObjectIdentifier(focused as AnyObject) == ObjectIdentifier(client as AnyObject) else {
                return reject(.proxy)
            }
            if let expectedApp {
                let actualApp = foreground()
                guard epoch == expected else { return reject(.stale) }
                guard secureCheckpoint(), actualApp == expectedApp else { return reject(.foreground) }
            }
            return true
        }

        guard let client = focusedClient(), stable(client) else { return nil }
        let bundle = client.bundleIdentifier()
        guard stable(client), let bundle, !bundle.isEmpty else { onReject?(.bundle); return nil }
        let app = foreground()
        guard epoch == expected, secureCheckpoint(), let app,
              app.bundleID == bundle, app.pid > 0, stable(client, app: app) else {
            onReject?(.foreground); return nil
        }
        let finalBundle = client.bundleIdentifier()
        guard stable(client, app: app), finalBundle == bundle else { onReject?(.bundle); return nil }
        return Target(client: client, proxy: ObjectIdentifier(client as AnyObject), app: app)
    }

    private func show(_ status: InputStatus, client: IMKTextInput? = nil) {
        let expected = epoch
        let recipient = client ?? target?.client ?? controller?.client()
        guard epoch == expected else { return }
        controller?.statusPresentation?.present(status, client: recipient, characterIndex: 0)
    }
}
