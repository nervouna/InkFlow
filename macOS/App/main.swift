import InputMethodKit
import Sparkle
import InkFlowCore
import InkFlowRime
import InkFlowUpdate

private struct InkFlowUpdateHandOff: Error {}

private extension SUAppcastItem {
    var helperOffer: IFUpdateOffer? {
        guard let url = fileURL, let enclosure = propertiesDictionary["enclosure"] as? [String: Any],
              let signature = enclosure["sparkle:edSignature"] as? String else { return nil }
        return IFUpdateOffer(version: versionString, url: url, length: contentLength, signature: signature)
    }
}

@MainActor
private final class InkFlowSparkleUpdaterDelegate: NSObject, SPUUpdaterDelegate {
    var updates: IFHelperUpdates?
    private(set) var correlation = UUID()
    private var startedAt: TimeInterval?
    private var reportedTerminalOutcome = false
    private var handsOver = false

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        handsOver = updateCheck == .updatesInBackground && updater.automaticallyDownloadsUpdates
        correlation = UUID()
        startedAt = ProcessInfo.processInfo.systemUptime
        reportedTerminalOutcome = false
        record("sparkleCheck", outcome: .begin)
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        record("sparkleUpdate", outcome: .ready, reason: "available")
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        record("sparkleCheck", outcome: .completed, reason: "noUpdate")
        reportedTerminalOutcome = true
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        guard handsOver else { return }
        if let offer = updateItem.helperOffer {
            updates?.downloadInBackground(offer, correlation: correlation)
            record("sparkleCheck", outcome: .completed, reason: "download")
        } else {
            record("sparkleCheck", outcome: .failed, reason: "feedItem")
        }
        reportedTerminalOutcome = true
        throw InkFlowUpdateHandOff()
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        if !reportedTerminalOutcome { record("sparkleCheck", outcome: .failed, error: error) }
        reportedTerminalOutcome = true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
                 error: (any Error)?) {
        if !reportedTerminalOutcome {
            record("sparkleCheck", outcome: error == nil ? .completed : .failed, error: error)
        }
        startedAt = nil
        reportedTerminalOutcome = false
    }

    private func record(_ event: StaticString, outcome: LocalDiagnosticEvent.Outcome,
                        reason: StaticString? = nil, error: (any Error)? = nil) {
        let elapsedMilliseconds = startedAt.map { (ProcessInfo.processInfo.systemUptime - $0) * 1_000 }
        IFUpdateDiagnostics.record(event: event, outcome: outcome, reason: reason, correlation: correlation,
                                   elapsedMilliseconds: elapsedMilliseconds, error: error)
    }
}

@MainActor
private final class InkFlowUpdateUserDriver: SPUStandardUserDriver, IFUpdateWindow {
    var install: (@MainActor (SUAppcastItem) -> Void)?
    var skip: (@MainActor (SUAppcastItem) -> Void)?
    private(set) var busy = false

    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        super.showUpdateFound(with: appcastItem, state: state) { [weak self] choice in
            if choice == .skip { self?.skip?(appcastItem) }
            guard choice == .install, let self else { return reply(choice) }
            reply(.dismiss)
            busy = true
            install?(appcastItem)
        }
    }

    override func dismissUpdateInstallation() {
        if !busy { super.dismissUpdateInstallation() }
    }

    func downloadBegan(length: UInt64, cancel: @escaping @MainActor () -> Void) {
        busy = true
        showDownloadInitiated { cancel() }
        showDownloadDidReceiveExpectedContentLength(length)
    }

    func downloadReceived(_ bytes: UInt64) {
        showDownloadDidReceiveData(ofLength: bytes)
    }

    func downloadFinished() {
        showDownloadDidStartExtractingUpdate()
    }

    func fail(_ message: String) {
        busy = true
        let error = NSError(domain: IFUpdateProduction.name, code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        RunLoop.main.perform {
            MainActor.assumeIsolated { self.showUpdaterError(error) { self.dismiss() } }
        }
    }

    func dismiss() {
        busy = false
        super.dismissUpdateInstallation()
    }
}

@MainActor
private func askPrivilegedHelper(_ file: FileHandle, _ signature: String,
                                 _ completion: @escaping @MainActor (IFHelperReply) -> Void) {
    let connection = NSXPCConnection(machServiceName: IFUpdateProduction.name, options: .privileged)
    askHelper(connection, file, signature, completion)
}

@MainActor
private final class InkFlowSparkleUpdaterHost {
    let updater: SPUUpdater
    private let driver: InkFlowUpdateUserDriver
    private let delegate: InkFlowSparkleUpdaterDelegate
    private let updates: IFHelperUpdates

    init(problems: IFUpdateProblemStore) {
        let delegate = InkFlowSparkleUpdaterDelegate()
        let driver = InkFlowUpdateUserDriver(hostBundle: .main, delegate: nil)
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: delegate)
        let updates = IFHelperUpdates(
            environment: .init(autoInstall: { [weak updater] in updater?.automaticallyDownloadsUpdates ?? false },
                               install: askPrivilegedHelper, problems: problems),
            idle: IFUpdateIdleInstaller())
        driver.install = { [unowned driver] item in
            updates.installNow(item.helperOffer, correlation: delegate.correlation, window: driver)
        }
        driver.skip = { updates.skip(version: $0.versionString) }
        delegate.updates = updates
        self.delegate = delegate
        self.driver = driver
        self.updater = updater
        self.updates = updates
    }

    func start() {
        guard let publicKey = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              !publicKey.isEmpty else { return }
        do { try updater.start() } catch { driver.fail(error.localizedDescription) }
    }

    func check() {
        if driver.busy { return driver.showUpdateInFocus() }
        guard updater.canCheckForUpdates else { return }
        updater.checkForUpdates()
    }
}

@MainActor
private func makeSparkleUpdaterAccess() -> IFUpdaterAccess {
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    let problems = IFUpdateProblemStore(defaults: .standard, build: Int(build ?? "") ?? 0)
    let host = InkFlowSparkleUpdaterHost(problems: problems)
    let sparkleUpdater = host.updater
    let access = IFUpdaterAccess(
        readAutomaticChecks: { [host] in host.updater.automaticallyChecksForUpdates },
        writeAutomaticChecks: { [host] in host.updater.automaticallyChecksForUpdates = $0 },
        readAutomaticDownloads: { [host] in host.updater.automaticallyDownloadsUpdates },
        writeAutomaticDownloads: { [host] in host.updater.automaticallyDownloadsUpdates = $0 },
        readAllowsAutomaticUpdates: { [host] in host.updater.allowsAutomaticUpdates },
        readCanCheckForUpdates: { [host] in host.updater.canCheckForUpdates },
        readProblem: { [problems] in problems.current },
        performCheckForUpdates: { [host] in host.check() },
        performStartUpdater: { [host] in host.start() }
    )
    problems.onChange = { [weak access] in access?.updaterPreferencesDidChange() }
    for observation in [
        sparkleUpdater.observe(\.automaticallyChecksForUpdates, options: [.new]) { [weak access] _, _ in
            Task { @MainActor [weak access] in access?.updaterPreferencesDidChange() }
        },
        sparkleUpdater.observe(\.automaticallyDownloadsUpdates, options: [.new]) { [weak access] _, _ in
            Task { @MainActor [weak access] in access?.updaterPreferencesDidChange() }
        },
        sparkleUpdater.observe(\.allowsAutomaticUpdates, options: [.new]) { [weak access] _, _ in
            Task { @MainActor [weak access] in access?.updaterPreferencesDidChange() }
        },
        sparkleUpdater.observe(\.canCheckForUpdates, options: [.new]) { [weak access] _, _ in
            Task { @MainActor [weak access] in access?.updaterPreferencesDidChange() }
        },
    ] {
        access.retainObservation(observation)
    }
    return access
}

exit(InkFlowApplicationBootstrap.run(updaterAccess: makeSparkleUpdaterAccess()))
