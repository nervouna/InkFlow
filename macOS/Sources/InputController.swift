import InkFlowRime
import InkFlowDomain
@preconcurrency import InputMethodKit
import Carbon
import InkFlowNative

@MainActor
class IFInputControllerShell: IMKInputController, @unchecked Sendable {
    var engine: IFEngine?
    var panel: IMKCandidates?
    let candidateLevels = CandidateWindowLevels()
    var strings: [String] = []
    var updating = false
    var ownsMarkedText = false
    var qualityInsertionDepth = 0
    var injectedQualityStore: QualityStore?
    let qualityClock: QualityClock
    var qualityVisibilityTimer: Timer?
    let settings: IFSettings
    let settingsWindow: IFSettingsWindowController
    var secureInput: () -> Bool = { IsSecureEventInputEnabled() }
    var candidatePresentation: (any CandidatePresentation)?
    var aiPresentation: (any AISuggestionPresentation)?
    var statusPresentation: (any InputStatusPresenting)? = nil
    var thunderPresentation: (any ThunderPresenting)? = nil
    var inputRevision: UInt64 = 0
    var deliveredPreedit = ""
    weak var rankingClient: AnyObject?
    let ai: IFInputControllerAI
    let voice: IFInputControllerVoice
    let inputDiagnostics: IFInputLifecycleDiagnostics

    override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
        settings = MainActor.assumeIsolated { .sharedSettings }
        settingsWindow = MainActor.assumeIsolated { .sharedController }
        qualityClock = MainActor.assumeIsolated { QualityClock() }
        ai = MainActor.assumeIsolated { IFInputControllerAI() }
        voice = MainActor.assumeIsolated { IFInputControllerVoice() }
        inputDiagnostics = MainActor.assumeIsolated { IFInputLifecycleDiagnostics() }
        super.init(server: server, delegate: delegate, client: inputClient)
        nonisolated(unsafe) let callbackServer = server
        MainActor.assumeIsolated { configure(server: callbackServer) }
    }

    init!(server: IMKServer!, delegate: Any!, client inputClient: Any!,
          settings: IFSettings, settingsWindow: IFSettingsWindowController, qualityStore: QualityStore? = nil,
          qualityClock: QualityClock = QualityClock(),
          smartService: any AISuggestionServing = AIChatCompletionsClient(),
          secureInput: @escaping () -> Bool = { IsSecureEventInputEnabled() },
          presentation: (any AIInputPresentation)? = nil,
          statusPresentation: (any InputStatusPresenting)? = nil,
          thunderPresentation: (any ThunderPresenting)? = nil) {
        injectedQualityStore = qualityStore
        self.qualityClock = qualityClock
        self.settings = settings
        self.settingsWindow = settingsWindow
        ai = IFInputControllerAI(service: smartService)
        voice = IFInputControllerVoice()
        inputDiagnostics = IFInputLifecycleDiagnostics()
        self.secureInput = secureInput
        candidatePresentation = presentation
        aiPresentation = presentation
        self.statusPresentation = statusPresentation
        self.thunderPresentation = thunderPresentation
        super.init(server: server, delegate: delegate, client: inputClient)
        configure(server: server)
    }

    private func configure(server: IMKServer?) {
        inputDiagnostics.controllerCreated()
        if statusPresentation == nil, server != nil { statusPresentation = NativeInputStatusPresentation() }
        if thunderPresentation == nil, server != nil { thunderPresentation = NativeThunderPresentation() }
        engine = IFEngine(qualityStore: injectedQualityStore, qualityClock: qualityClock)
        if candidatePresentation == nil, let server {
            panel = IMKCandidates(server: server, panelType: kIMKSingleRowSteppingCandidatePanel)
            panel?.setDismissesAutomatically(false)
            if let panel {
                NativeCandidateLifetime.retainLatest(panel, server: server)
                candidatePresentation = NativeCandidatePresentation(panel: panel, levels: candidateLevels)
                aiPresentation = ai.makePresentation(panel)
            }
        }
        ai.configure(self)
        voice.configure(self)
        applySettings()
        NotificationCenter.default.addObserver(self, selector: #selector(engineChanged(_:)),
                                               name: .engineAvailabilityDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged(_:)),
                                               name: .settingsDidChange, object: settings)
        NotificationCenter.default.addObserver(self, selector: #selector(smartSettingsChanged(_:)),
                                               name: .smartSettingsDidChange, object: settings.smart)
        for name in [NSWorkspace.didDeactivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(workspaceChanged(_:)), name: name, object: nil)
        }
    }

    isolated deinit {
        inputDiagnostics.controllerReleased()
        qualityVisibilityTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        ai.teardown()
        voice.cancel(.deactivated)
        statusPresentation?.hide()
        thunderPresentation?.hide()
        panel?.hide()
        candidateLevels.reset()
        panel?.setCandidateData([])
        candidatePresentation = nil
        aiPresentation = nil
        statusPresentation = nil
        thunderPresentation = nil
        panel = nil
    }

    nonisolated override func menu() -> NSMenu! {
        nonisolated(unsafe) var result: NSMenu?
        MainActor.assumeIsolated {
            let menu = NSMenu(title: "InkFlow")
            menu.autoenablesItems = false
            let ascii = engine?.requestedASCIIMode ?? false
            let mode = menu.addItem(withTitle: ascii ? "切换到中文输入" : "切换到英文输入",
                                    action: #selector(toggleInputMode(_:)), keyEquivalent: settings.shortcuts.binding(for: .inputMode).menuEquivalent)
            mode.target = self
            mode.keyEquivalentModifierMask = settings.shortcuts.binding(for: .inputMode).flags
            mode.allowsAutomaticKeyEquivalentLocalization = false
            mode.indentationLevel = 0
            let punctuation = menu.addItem(withTitle: "英文标点", action: #selector(toggleEnglishPunctuation(_:)), keyEquivalent: settings.shortcuts.binding(for: .punctuation).menuEquivalent)
            punctuation.target = self
            punctuation.keyEquivalentModifierMask = settings.shortcuts.binding(for: .punctuation).flags
            punctuation.indentationLevel = 0
            punctuation.state = settings.inputPreferences[.englishPunctuation] ? .on : .off
            let traditional = menu.addItem(withTitle: "繁体输入", action: #selector(toggleTraditional(_:)), keyEquivalent: settings.shortcuts.binding(for: .script).menuEquivalent)
            traditional.target = self
            traditional.keyEquivalentModifierMask = settings.shortcuts.binding(for: .script).flags
            traditional.indentationLevel = 0
            traditional.state = settings.inputPreferences[.traditional] ? .on : .off
            if settings.personalDataWriteBlocked {
                punctuation.action = nil; punctuation.isEnabled = false
                traditional.action = nil; traditional.isEnabled = false
            }
            menu.addItem(.separator())
            let checkForUpdates = menu.addItem(withTitle: "检查更新…", action: #selector(checkForUpdates(_:)), keyEquivalent: "")
            checkForUpdates.target = self
            checkForUpdates.isEnabled = settingsWindow.updaterAccess?.canCheckForUpdates ?? false
            let feedback = menu.addItem(withTitle: "反馈问题…", action: #selector(reportProblem(_:)), keyEquivalent: "")
            feedback.target = self
            menu.addItem(withTitle: "打开设置", action: #selector(showPreferences(_:)), keyEquivalent: "").target = self
            ai.addMenuItem(to: menu, target: self, action: #selector(toggleSmartPrediction(_:)))
            for item in menu.items where !item.isSeparatorItem { item.indentationLevel = 0 }
            result = menu
        }
        return result
    }

    nonisolated override func showPreferences(_ sender: Any!) {
        MainActor.assumeIsolated { settingsWindow.present() }
    }

    @objc nonisolated func reportProblem(_ sender: Any?) {
        MainActor.assumeIsolated {
            let reporter = settingsWindow.feedbackReporter
            guard !reporter.open(reporter.prepareWithoutLogs()) else { return }
            let alert = NSAlert()
            alert.messageText = FeedbackReporter.openFailure
            alert.runModal()
        }
    }

    @objc nonisolated func checkForUpdates(_ sender: Any?) {
        MainActor.assumeIsolated { settingsWindow.updaterAccess?.checkForUpdates() }
    }

    @objc nonisolated func toggleSmartPrediction(_ sender: Any!) {
        MainActor.assumeIsolated { ai.toggle() }
    }

    @objc nonisolated func toggleInputMode(_ sender: Any?) {
        MainActor.assumeIsolated { engine?.asciiMode = !(engine?.requestedASCIIMode ?? false) }
    }

    @objc nonisolated func toggleEnglishPunctuation(_ sender: Any?) {
        MainActor.assumeIsolated {
            toggleInputOption(.englishPunctuation, enabledStatus: .englishPunctuation,
                              disabledStatus: .chinesePunctuation, client: client())
        }
    }

    @objc nonisolated func toggleTraditional(_ sender: Any?) {
        MainActor.assumeIsolated {
            toggleInputOption(.traditional, enabledStatus: .traditional,
                              disabledStatus: .simplified, client: client())
        }
    }

    func toggleInputOption(_ option: InputOption, enabledStatus: InputStatus,
                           disabledStatus: InputStatus, client: IMKTextInput?) {
        guard !settings.personalDataWriteBlocked else { return }
        let enabled = !settings.inputPreferences[option]
        settings.setInputOption(option, enabled: enabled)
        let state = engine?.snapshot() ?? EngineSnapshot()
        statusPresentation?.present(enabled ? enabledStatus : disabledStatus, client: client,
                                    characterIndex: state.preedit.isEmpty ? 0 : state.cursor)
    }

    func applySettings() {}

    func applyPresentationSettings() {
        engine?.setQualityPresentation(fontSize: settings.fontSize, vertical: settings.vertical)
        let wasUpdating = updating
        updating = true
        defer { updating = wasUpdating }
        guard let panel else { return }
        panel.setPanelType(settings.vertical ? kIMKSingleColumnScrollingCandidatePanel : kIMKSingleRowSteppingCandidatePanel)
        panel.setAttributes([IMKCandidatesSendServerKeyEventFirst: true,
                             NSAttributedString.Key.font: NSFont.systemFont(ofSize: CGFloat(settings.fontSize))])
        IFApplyCandidateFont(panel, Double(settings.fontSize))
        IFApplyMinimumVerticalWidth(panel)
    }

    @objc private func settingsChanged(_ notification: Notification) {
        voice.cancel(.settingsChanged)
        applySettings()
        if !settings.thunderMode { thunderPresentation?.hide() }
        if let engine, !engine.snapshot().preedit.isEmpty, let client = client() {
            refresh(client)
        }
    }

    @objc private func engineChanged(_ notification: Notification) {
        voice.cancel(.engineChanged)
        ai.invalidate(.engineChanged)
        if engine == nil, IFEngine.ready { engine = IFEngine(qualityStore: injectedQualityStore, qualityClock: qualityClock) }
        applySettings()
    }

    func refresh(_ client: IMKTextInput?) {}

    func didPresentCandidates() {
        if let engine {
            engine.qualityRecorder?.presented(engine.qualitySnapshot(), revision: engine.qualityRevision,
                                              panelShowIssued: candidatePresentation != nil && !strings.isEmpty)
        }
        observeQualityVisibility()
    }

    func observeQualityVisibility(at monotonicTime: TimeInterval? = nil) {
        guard let recorder = engine?.qualityRecorder else { return }
        recorder.setTimingCaptureEnabled(!secureInput())
        guard recorder.activeCompositionID != nil, recorder.timingSnapshot != nil else {
            qualityVisibilityTimer?.invalidate()
            qualityVisibilityTimer = nil
            return
        }
        if let candidatePresentation {
            recorder.observeCandidateVisibility(candidatePresentation.candidatesVisible, at: monotonicTime)
        }
        if qualityVisibilityTimer == nil, candidatePresentation != nil {
            let timer = Timer(timeInterval: QualityLimits.visibilityObservationInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.observeQualityVisibility() }
            }
            qualityVisibilityTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func associateQualityClient(_ client: IMKTextInput?) {
        let app = client?.bundleIdentifier()
        engine?.qualityRecorder?.associateClient(client.map { $0 as AnyObject },
            id: client?.uniqueClientIdentifierString(), app: app)
    }

    nonisolated override func activateServer(_ sender: Any!) {
        nonisolated(unsafe) let callbackClient = sender
        let revision = MainActor.assumeIsolated {
            inputRevision &+= 1
            let revision = inputRevision
            candidateLevels.reset()
            rankingClient = nil
            engine?.endDocumentContext()
            inputDiagnostics.beginActivation()
            voice.controllerActivated()
            return revision
        }
        let span = IFStartupDiagnostics.shared.begin(.activation, source: .client)
        super.activateServer(sender)
        MainActor.assumeIsolated {
            guard revision == inputRevision, let client = callbackClient as? IMKTextInput else { return }
            let level = Int(client.windowLevel())
            guard revision == inputRevision else { return }
            let bundleID = client.bundleIdentifier()
            guard revision == inputRevision else { return }
            candidateLevels.configure(level: level, bundleID: bundleID)
        }
        let available = MainActor.assumeIsolated { engine?.available == true }
        IFStartupDiagnostics.shared.end(span, available ? .ready : .skipped)
        MainActor.assumeIsolated { inputDiagnostics.finishActivation(engineAvailable: available) }
    }

    nonisolated override func deactivateServer(_ sender: Any!) {
        nonisolated(unsafe) let callbackClient = sender
        let span = IFStartupDiagnostics.shared.begin(.deactivation, source: .client)
        MainActor.assumeIsolated {
            inputRevision &+= 1
            candidateLevels.reset()
            inputDiagnostics.deactivationEntered()
        }
        defer {
            MainActor.assumeIsolated { inputDiagnostics.deactivationFinished() }
            IFStartupDiagnostics.shared.end(span)
        }
        MainActor.assumeIsolated {
            voice.controllerDeactivated(callbackClient as? IMKTextInput)
            ai.deactivateEntered()
            statusPresentation?.hide()
            thunderPresentation?.hide()
        }
        commitComposition(sender)
        MainActor.assumeIsolated { engine?.qualityRecorder?.closePostCommitWindow(.deactivated) }
        MainActor.assumeIsolated { ai.deactivateCommitted() }
        MainActor.assumeIsolated { inputDiagnostics.deactivationBeforeSuper() }
        super.deactivateServer(sender)
        MainActor.assumeIsolated { inputDiagnostics.deactivationAfterSuper() }
        MainActor.assumeIsolated { ai.deactivateFinished() }
    }

    nonisolated override func hidePalettes() {
        MainActor.assumeIsolated {
            voice.cancel(.deactivated)
            ai.invalidate(.hidePalettes)
            statusPresentation?.hide()
            thunderPresentation?.hide()
            observeQualityVisibility()
            candidatePresentation?.hideCandidates()
            observeQualityVisibility()
        }
        super.hidePalettes()
    }

    @objc private func workspaceChanged(_ notification: Notification) {
        voice.cancel(.targetChanged)
        ai.invalidate(.workspaceChanged)
        statusPresentation?.hide()
        thunderPresentation?.hide()
        observeQualityVisibility()
    }

    @objc private func smartSettingsChanged(_ notification: Notification) {
        voice.cancel(.settingsChanged)
        ai.settingsChanged()
    }

    static func candidateScreenFrame(_ panel: IMKCandidates) -> NSRect? {
        IFInputControllerAI.candidateScreenFrame(panel)
    }
}
