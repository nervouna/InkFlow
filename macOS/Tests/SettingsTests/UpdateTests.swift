import Darwin
import Foundation
@testable import InkFlowCore
import InkFlowTestSupport
import InkFlowUpdate
import os

enum UpdateTests {
    @MainActor static func run() async {
        idleInstall()
        print("PASS update idle install: a waiting update is handed over once while the Mac is idle")
        automatic()
        print("PASS update automatic: one download, sent from its start with the feed signature at the idle moment")
        replacement()
        print("PASS update replacement: the same version is not fetched twice and a newer one replaces a waiting one")
        toggleOff()
        print("PASS update toggle: turning automatic installs off before the idle moment installs nothing")
        failures()
        print("PASS update failures: a failed download is retried, a refusal is not downloaded again")
        problemStore()
        print("PASS update problem store: the problem survives a restart, hides after a newer build and ignores damage")
        sentUpdate()
        print("PASS update sent: a sent update that did not take shows the problem and is not fetched again")
        await byHand()
        print("PASS update by hand: sent at once with progress, cancel, the three error texts and a waiting download")
        skipped()
        print("PASS update skip: a skipped version stops a running or waiting automatic update and nothing else")
        await download()
        print("PASS update download: the file is open, already removed from disk and read from its start")
        await helperConnection()
        print("PASS update helper connection: each answer arrives once on the main thread")
    }

    @MainActor private static func idleInstall() {
        let state = IdleFixture()
        let installer = state.installer
        state.idleSeconds = IFUpdateIdleInstaller.quietPeriod
        check(!installer.check() && !installer.isScheduled, "Nothing is installed before an update is waiting")

        installer.schedule { state.installs += 1 }
        state.idleSeconds = IFUpdateIdleInstaller.quietPeriod - 1
        check(!installer.check() && state.installs == 0, "Recent keyboard or mouse input postpones the install")
        state.idleSeconds = IFUpdateIdleInstaller.quietPeriod
        state.inputIdle = false
        check(!installer.check() && state.installs == 0,
              "A composition, voice session or open window postpones the install")
        state.inputIdle = true
        check(installer.check() && state.installs == 1 && !installer.isScheduled, "An idle Mac installs once")
        check(!installer.check() && state.installs == 1, "The handler is gone after it ran")

        installer.schedule { state.installs += 10 }
        installer.schedule { state.replaced += 1 }
        check(installer.check() && state.installs == 1 && state.replaced == 1,
              "A later handler replaces the earlier one")
        installer.schedule { state.installs += 1 }
        installer.cancel()
        check(!installer.check() && state.installs == 1 && !installer.isScheduled, "A cancelled handler never runs")

        let live = IFUpdateIdleInstaller.Environment.live.secondsSinceLastInput()
        check(live.isFinite && live >= 0, "The session idle time is readable without extra permissions")
    }

    @MainActor private static func automatic() {
        let fixture = HelperFixture()
        defer { fixture.removeDefaults() }
        fixture.updates.downloadInBackground(fixture.offer("11"), correlation: fixture.correlation)
        check(fixture.downloads.count == 1 && fixture.downloads[0].url == fixture.offer("11").url,
              "An automatic update starts one download of the feed's archive")
        check(!fixture.idle.installer.isScheduled && fixture.installs.isEmpty, "Nothing waits while it downloads")
        fixture.finishDownload(0)
        check(fixture.idle.installer.isScheduled && fixture.installs.isEmpty, "A finished download waits for idle")
        fixture.idle.idleSeconds = IFUpdateIdleInstaller.quietPeriod - 1
        check(!fixture.idle.installer.check() && fixture.installs.isEmpty, "Recent input keeps it waiting")
        fixture.idle.idleSeconds = IFUpdateIdleInstaller.quietPeriod
        check(fixture.idle.installer.check() && fixture.installs.count == 1, "The idle moment sends it to the helper")
        check(fixture.installs[0].signature == "sig-11" && fixture.installs[0].content == fixture.archive,
              "The helper gets the feed item's signature and the file from its start")
        fixture.installs[0].reply(.installed)
        check(fixture.events == ["updateDownload:begin", "updateDownload:completed", "updateInstall:begin",
                                 "updateInstall:completed"], "Events: \(fixture.events)")
        check(Set(fixture.correlations).count == 1, "One correlation covers the whole update")
        fixture.updates.downloadInBackground(fixture.offer("11"), correlation: fixture.correlation)
        check(fixture.downloads.count == 2, "A finished update is not remembered; the next check starts again")
    }

    @MainActor private static func replacement() {
        let fixture = HelperFixture()
        defer { fixture.removeDefaults() }
        fixture.updates.downloadInBackground(fixture.offer("11"), correlation: fixture.correlation)
        fixture.updates.downloadInBackground(fixture.offer("11"), correlation: fixture.correlation)
        check(fixture.downloads.count == 1, "The same version is not downloaded while it downloads")
        fixture.finishDownload(0)
        fixture.updates.downloadInBackground(fixture.offer("11"), correlation: fixture.correlation)
        check(fixture.downloads.count == 1 && fixture.idle.installer.isScheduled,
              "The same version is not downloaded while it waits")
        let waiting = fixture.downloads[0].file
        fixture.updates.downloadInBackground(fixture.offer("12"), correlation: fixture.correlation)
        check(fixture.downloads.count == 2 && !fixture.idle.installer.isScheduled, "A newer version replaces it")
        check((try? waiting?.offset()) == nil, "The replaced file is closed")
        fixture.updates.downloadInBackground(fixture.offer("13"), correlation: fixture.correlation)
        check(fixture.downloads.count == 3 && fixture.downloads[1].cancelled,
              "A newer one also stops a running download")
        fixture.finishDownload(2)
        fixture.idle.idleSeconds = IFUpdateIdleInstaller.quietPeriod
        check(fixture.idle.installer.check() && fixture.installs.count == 1, "Only one update is sent")
        check(fixture.installs[0].signature == "sig-13", "It is the newest version")
    }

    @MainActor private static func toggleOff() {
        let fixture = HelperFixture()
        defer { fixture.removeDefaults() }
        fixture.updates.downloadInBackground(fixture.offer("11"), correlation: fixture.correlation)
        fixture.finishDownload(0)
        fixture.autoInstall = false
        fixture.idle.idleSeconds = IFUpdateIdleInstaller.quietPeriod
        check(fixture.idle.installer.check() && fixture.installs.isEmpty, "The toggle is read at the idle moment")
        check(!fixture.idle.installer.isScheduled && fixture.events.last == "updateInstall:skipped",
              "Nothing waits or installs afterwards: \(fixture.events)")
        fixture.autoInstall = true
        fixture.updates.downloadInBackground(fixture.offer("11"), correlation: fixture.correlation)
        check(fixture.downloads.count == 2, "The next check downloads again")
    }

    @MainActor private static func failures() {
        let fixture = HelperFixture()
        defer { fixture.removeDefaults() }
        fixture.updates.downloadInBackground(fixture.offer("11"), correlation: fixture.correlation)
        fixture.downloads[0].completion(.failure(URLError(.notConnectedToInternet)))
        check(!fixture.idle.installer.isScheduled && fixture.installs.isEmpty, "A failed download is dropped")
        check(fixture.events.last == "updateDownload:failed", "It is logged: \(fixture.events)")
        check(fixture.errors == [URLError.notConnectedToInternet.rawValue], "Only its error code is kept")
        let system = URLError(.notConnectedToInternet).localizedDescription
        check(fixture.problems.current == fixture.problem("11", system, retries: true),
              "A failed automatic download is remembered and retried: \(String(describing: fixture.problems.current))")
        fixture.updates.downloadInBackground(fixture.offer("11"), correlation: fixture.correlation)
        check(fixture.downloads.count == 2, "A failed download starts again at the next check")
        fixture.finishDownload(1)
        check(fixture.problems.current == nil, "A finished download clears the problem")
        fixture.idle.idleSeconds = IFUpdateIdleInstaller.quietPeriod
        check(fixture.idle.installer.check() && fixture.installs.count == 1, "It is sent")
        fixture.installs[0].reply(.refused)
        check(fixture.events.last == "updateInstall:failed" && fixture.reasons.last == "refused",
              "The answer is logged: \(fixture.events)")
        check(fixture.problems.current == fixture.problem("11", IFHelperUpdates.refusedText, retries: false),
              "A refused automatic update is remembered: \(String(describing: fixture.problems.current))")
        for (version, reply, text, reason) in [
            ("14", IFHelperReply.refused, IFHelperUpdates.refusedText, "refused"),
            ("15", .unreachable, IFHelperUpdates.unreachableText, "helperUnreachable"),
        ] {
            fixture.updates.downloadInBackground(fixture.offer(version), correlation: fixture.correlation)
            fixture.finishDownload(fixture.downloads.count - 1)
            fixture.idle.idleSeconds = IFUpdateIdleInstaller.quietPeriod
            check(fixture.idle.installer.check(), "It is sent")
            fixture.installs.last?.reply(reply)
            check(fixture.events.last == "updateInstall:failed" && fixture.reasons.last == reason,
                  "The answer is logged: \(fixture.events)")
            check(!fixture.idle.installer.isScheduled, "A failed install is not retried")
            check(fixture.problems.current == fixture.problem(version, text, retries: false),
                  "\(reply) is remembered without a retry: \(String(describing: fixture.problems.current))")
        }
        let downloads = fixture.downloads.count
        fixture.updates.downloadInBackground(fixture.offer("15"), correlation: fixture.correlation)
        check(fixture.downloads.count == downloads && fixture.events.last == "updateDownload:skipped"
              && fixture.reasons.last == "notInstalledBefore",
              "The version that the helper did not install is not downloaded again: \(fixture.events)")
        fixture.updates.downloadInBackground(fixture.offer("16"), correlation: fixture.correlation)
        check(fixture.downloads.count == downloads + 1, "Another version is downloaded")
    }

    @MainActor private static func problemStore() {
        let fixture = HelperFixture()
        defer { fixture.removeDefaults() }
        var changes = 0
        fixture.problems.onChange = { changes += 1 }
        let problem = fixture.problem("11", "更新没有安装，墨流保持原样。", retries: false)
        fixture.problems.set(problem)
        check(changes == 1 && fixture.problems.current == problem, "A set problem is kept and notifies once")
        check(IFUpdateProblemStore(defaults: fixture.defaults, build: 10).current == problem,
              "A new store on the same defaults returns the problem after a restart")
        check(IFUpdateProblemStore(defaults: fixture.defaults, build: 11).current == nil,
              "A build equal to the version hides the problem")
        check(IFUpdateProblemStore(defaults: fixture.defaults, build: 12).current == nil,
              "A later build hides the problem")
        fixture.defaults.set(Data("damaged".utf8), forKey: "updateProblem")
        check(IFUpdateProblemStore(defaults: fixture.defaults, build: 10).current == nil,
              "Damaged data counts as no problem")
        fixture.problems.set(nil)
        check(changes == 2 && fixture.problems.current == nil, "Clearing removes the problem and notifies once")
        fixture.problems.sent(problem)
        check(changes == 2 && fixture.problems.current == nil, "A sent problem shows nothing and does not notify")
        check(IFUpdateProblemStore(defaults: fixture.defaults, build: 10).current == problem,
              "A sent problem becomes the problem when the store starts again")
        check(fixture.defaults.data(forKey: "updateSent") == nil, "It leaves the second key")
    }

    @MainActor private static func sentUpdate() {
        let fixture = HelperFixture()
        defer { fixture.removeDefaults() }
        fixture.updates.downloadInBackground(fixture.offer("11"), correlation: fixture.correlation)
        fixture.finishDownload(0)
        fixture.idle.idleSeconds = IFUpdateIdleInstaller.quietPeriod
        check(fixture.idle.installer.check() && fixture.installs.count == 1, "It is sent")
        check(fixture.problems.current == nil, "A sent update shows nothing while InkFlow runs")
        let text = IFHelperUpdates.refusedText
        let restarted = HelperFixture(suite: fixture.suite)
        check(restarted.problems.current == restarted.problem("11", text, retries: false),
              "The old build after the restart shows the problem: \(String(describing: restarted.problems.current))")
        restarted.updates.downloadInBackground(restarted.offer("11"), correlation: restarted.correlation)
        check(restarted.downloads.isEmpty && restarted.events.last == "updateDownload:skipped",
              "The sent version is not downloaded again: \(restarted.events)")
        restarted.updates.downloadInBackground(restarted.offer("12"), correlation: restarted.correlation)
        check(restarted.downloads.count == 1, "A newer version is downloaded")
        let updated = HelperFixture(suite: fixture.suite, build: 11)
        check(updated.problems.current == nil, "The new build after the restart shows nothing")
        fixture.installs[0].reply(.refused)
        check(fixture.defaults.data(forKey: "updateSent") == nil, "A reply replaces the sent problem")
        check(HelperFixture(suite: fixture.suite).problems.current == fixture.problem("11", text, retries: false),
              "The reply is what is shown")
        fixture.problems.sent(fixture.problem("11", text, retries: false))
        fixture.problems.set(nil)
        check(fixture.defaults.data(forKey: "updateSent") == nil && fixture.problems.current == nil,
              "Clearing removes a sent problem too")
    }

    @MainActor private static func skipped() {
        let fixture = HelperFixture()
        defer { fixture.removeDefaults() }
        fixture.updates.downloadInBackground(fixture.offer("11"), correlation: fixture.correlation)
        fixture.updates.skip(version: "12")
        check(!fixture.downloads[0].cancelled, "Skipping another version changes nothing")
        fixture.updates.skip(version: "11")
        check(fixture.downloads[0].cancelled && fixture.events.last == "updateDownload:skipped",
              "Skipping while downloading cancels the download: \(fixture.events)")
        check(fixture.reasons.last == "skippedVersion", "The reason is logged")
        fixture.updates.downloadInBackground(fixture.offer("11"), correlation: fixture.correlation)
        fixture.finishDownload(1)
        let waiting = fixture.downloads[1].file
        fixture.updates.skip(version: "12")
        check(fixture.idle.installer.isScheduled, "Another version leaves a waiting update alone")
        fixture.updates.skip(version: "11")
        fixture.idle.idleSeconds = IFUpdateIdleInstaller.quietPeriod
        check(!fixture.idle.installer.check() && fixture.installs.isEmpty, "A skipped waiting update is not installed")
        check(fixture.events.last == "updateInstall:skipped" && (try? waiting?.offset()) == nil,
              "It is logged and its file is closed: \(fixture.events)")
    }

    @MainActor private static func byHand() async {
        let fixture = HelperFixture()
        defer { fixture.removeDefaults() }
        let window = FakeWindow()
        fixture.updates.installNow(fixture.offer("11"), correlation: fixture.correlation, window: window)
        check(fixture.downloads.count == 1 && window.lengths == [1_000], "A click downloads with the progress window")
        fixture.downloads[0].progress?(400)
        fixture.downloads[0].progress?(100)
        await spin()
        check(window.received == [400, 100], "Progress reaches the window: \(window.received)")
        check(window.finished == 0, "The window keeps downloading until the file is complete")
        fixture.finishDownload(0)
        check(window.finished == 1, "The window is told the download is complete when the file is sent")
        check(fixture.installs.count == 1 && !fixture.idle.installer.isScheduled, "It is sent at once, without idle")
        check(fixture.installs[0].signature == "sig-11" && fixture.installs[0].content == fixture.archive,
              "The helper gets the signature and the file from its start")
        fixture.installs[0].reply(.installed)
        check(window.dismissed == 1 && window.failures.isEmpty, "A success closes the window without an error")

        for (reply, text) in [(IFHelperReply.refused, "更新没有安装，墨流保持原样。"),
                              (.unreachable, "更新助手没有响应，请重新运行墨流的安装包。")] {
            let window = FakeWindow()
            fixture.updates.installNow(fixture.offer("11"), correlation: fixture.correlation, window: window)
            fixture.finishDownload(fixture.downloads.count - 1)
            fixture.installs.last?.reply(reply)
            check(window.failures == [text], "\(reply) shows \(text): \(window.failures)")
            check(fixture.problems.current == fixture.problem("11", text, retries: false),
                  "\(reply) by hand is remembered without a retry: \(String(describing: fixture.problems.current))")
        }
        let failing = FakeWindow()
        fixture.updates.installNow(fixture.offer("11"), correlation: fixture.correlation, window: failing)
        let error = URLError(.notConnectedToInternet)
        fixture.downloads.last?.completion(.failure(error))
        check(failing.failures == [error.localizedDescription] && !fixture.idle.installer.isScheduled,
              "A failed download shows the system's text: \(failing.failures)")
        check(fixture.problems.current == fixture.problem("11", error.localizedDescription, retries: true),
              "A failed download by hand is remembered and retried: \(String(describing: fixture.problems.current))")

        let cancelled = FakeWindow()
        let installs = fixture.installs.count
        let remembered = fixture.problems.current
        fixture.updates.installNow(fixture.offer("11"), correlation: fixture.correlation, window: cancelled)
        cancelled.cancel?()
        check(fixture.downloads.last?.cancelled == true && cancelled.failures.isEmpty && cancelled.dismissed == 1,
              "Cancel stops the download and closes the window without an error")
        check(fixture.problems.current == remembered, "Cancel leaves an existing problem alone")
        fixture.finishDownload(fixture.downloads.count - 1)
        check(fixture.installs.count == installs && (try? fixture.downloads.last?.file?.offset()) == nil,
              "A download that was complete when it was cancelled is closed and not sent")
        check(fixture.events.last == "updateDownload:cancelled", "The cancel is logged once: \(fixture.events)")
        fixture.updates.installNow(fixture.offer("11"), correlation: fixture.correlation, window: FakeWindow())
        check(fixture.downloads.last?.cancelled == false, "Install works again after a cancel")

        let waiting = HelperFixture()
        defer { waiting.removeDefaults() }
        waiting.updates.downloadInBackground(waiting.offer("11"), correlation: waiting.correlation)
        waiting.finishDownload(0)
        let reused = FakeWindow()
        waiting.updates.installNow(waiting.offer("11"), correlation: waiting.correlation, window: reused)
        check(waiting.downloads.count == 1 && waiting.installs.count == 1 && reused.finished == 1,
              "A waiting download is used, sent at once and the window told it is complete")
        check(!waiting.idle.installer.isScheduled, "It no longer waits for idle")
        waiting.idle.idleSeconds = IFUpdateIdleInstaller.quietPeriod
        check(!waiting.idle.installer.check() && waiting.installs.count == 1, "It is not sent twice")
        waiting.installs[0].reply(.refused)
        check(reused.failures == [IFHelperUpdates.refusedText], "The window that took it over shows the answer")

        let running = HelperFixture()
        defer { running.removeDefaults() }
        running.updates.downloadInBackground(running.offer("11"), correlation: running.correlation)
        running.updates.installNow(running.offer("11"), correlation: running.correlation, window: FakeWindow())
        check(running.downloads.count == 2 && running.downloads[0].cancelled,
              "A click during an automatic download restarts it with progress")
        running.updates.installNow(nil, correlation: running.correlation, window: reused)
        check(reused.failures.last == IFHelperUpdates.refusedText,
              "A feed item without archive or signature is refused")
    }

    @MainActor private static func download() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("archive.zip")
        let content = Data((0..<100_000).map { UInt8($0 % 251) })
        try? content.write(to: source)
        let received = ResultBox()
        _ = IFUpdateDownloader.start(source, nil) { received.result = $0 }
        while received.result == nil { await spin() }
        guard case .success(let file)? = received.result else {
            return check(false, "A local archive downloads: \(String(describing: received.result))")
        }
        var info = stat()
        check(fstat(file.fileDescriptor, &info) == 0 && info.st_nlink == 0, "The temporary file is removed from disk")
        check((try? file.readToEnd()) == content, "The open file holds the archive from its start")
        try? file.close()

        let missing = ResultBox()
        _ = IFUpdateDownloader.start(directory.appendingPathComponent("missing.zip"), nil) { missing.result = $0 }
        while missing.result == nil { await spin() }
        if case .success? = missing.result { check(false, "A missing archive fails") }
    }

    @MainActor private static func helperConnection() async {
        let missing = NSXPCConnection(machServiceName: "io.damao.inputmethod.inkflow.tests.missing.privileged",
                                      options: .privileged)
        let none = await ask(missing, Data("x".utf8), nil)
        check(none.replies == [.unreachable] && none.onMain, "A missing Mach service is unreachable once, on main")
        for (mode, expected) in [(FakeHelper.Mode.install, IFHelperReply.installed), (.refuse, .refused),
                                 (.hangUp, .unreachable)] {
            let helper = FakeHelper(mode)
            let listener = NSXPCListener.anonymous()
            listener.delegate = helper
            listener.resume()
            let content = Data("archive-\(mode)".utf8)
            let got = await ask(NSXPCConnection(listenerEndpoint: listener.endpoint), content, helper)
            check(got.replies == [expected] && got.onMain, "\(mode) answers \(expected) once, on main: \(got.replies)")
            check(helper.received == [content] && helper.signatures == ["sig"],
                  "The helper receives the file's content and the signature")
            listener.invalidate()
        }
    }

    @MainActor private static func ask(_ connection: NSXPCConnection, _ content: Data,
                                       _ helper: FakeHelper?) async -> (replies: [IFHelperReply], onMain: Bool) {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? content.write(to: path)
        guard let file = try? FileHandle(forReadingFrom: path) else { return ([], false) }
        defer { try? FileManager.default.removeItem(at: path) }
        let answers = AnswerBox()
        askHelper(connection, file, "sig") { reply in
            answers.replies.append(reply)
            answers.onMain = answers.onMain && Thread.isMainThread
        }
        for _ in 0..<150 where answers.replies.isEmpty { await spin() }
        await spin()
        await spin()
        return (answers.replies, answers.onMain)
    }

    private static func spin() async { try? await Task.sleep(for: .milliseconds(20)) }
}

@MainActor
private final class IdleFixture {
    var idleSeconds: TimeInterval = 0
    var inputIdle = true
    var installs = 0
    var replaced = 0
    lazy var installer = IFUpdateIdleInstaller(
        environment: .init(secondsSinceLastInput: { [unowned self] in idleSeconds },
                           inputIdle: { [unowned self] in inputIdle }),
        checksPeriodically: false)
}

@MainActor
private final class FakeWindow: IFUpdateWindow {
    var lengths: [UInt64] = []
    var received: [UInt64] = []
    var failures: [String] = []
    var dismissed = 0
    var finished = 0
    var cancel: (@MainActor () -> Void)?

    func downloadBegan(length: UInt64, cancel: @escaping @MainActor () -> Void) {
        lengths.append(length)
        self.cancel = cancel
    }

    func downloadReceived(_ bytes: UInt64) { received.append(bytes) }
    func downloadFinished() { finished += 1 }
    func fail(_ message: String) { failures.append(message) }
    func dismiss() { dismissed += 1 }
}

private struct FakeDownload {
    let url: URL
    let progress: IFHelperUpdates.Environment.Progress?
    let completion: @MainActor (Result<FileHandle, any Error>) -> Void
    var cancelled = false
    var file: FileHandle?
}

private struct FakeInstall {
    let signature: String
    let content: Data
    let reply: @MainActor (IFHelperReply) -> Void
}

@MainActor
private final class HelperFixture {
    let archive = Data("archive-bytes".utf8)
    let correlation = UUID()
    let idle = IdleFixture()
    var autoInstall = true
    var downloads: [FakeDownload] = []
    var installs: [FakeInstall] = []
    var events: [String] = []
    var reasons: [String] = []
    var errors: [Int] = []
    var correlations: [UUID] = []
    let suite: String
    let build: Int
    lazy var defaults = UserDefaults(suiteName: suite)!
    lazy var problems = IFUpdateProblemStore(defaults: defaults, build: build)

    init(suite: String = "io.damao.inkflow.tests.update.\(UUID().uuidString)", build: Int = 10) {
        self.suite = suite
        self.build = build
    }

    var now = Date(timeIntervalSince1970: 1_800_000_000)
    lazy var updates = IFHelperUpdates(
        environment: .init(
            autoInstall: { [unowned self] in autoInstall },
            install: { [unowned self] file, signature, reply in
                installs.append(FakeInstall(signature: signature, content: file.readDataToEndOfFile(), reply: reply))
            },
            problems: problems,
            now: { [unowned self] in now },
            download: { [unowned self] url, progress, completion in
                let index = downloads.count
                downloads.append(FakeDownload(url: url, progress: progress, completion: completion))
                return { self.downloads[index].cancelled = true }
            },
            record: { [unowned self] event, outcome, reason, correlation, error in
                events.append("\(event):\(outcome.rawValue)")
                if let reason { reasons.append("\(reason)") }
                if let error { errors.append((error as NSError).code) }
                correlations.append(correlation)
            }),
        idle: idle.installer)

    func offer(_ version: String) -> IFUpdateOffer {
        IFUpdateOffer(version: version, url: URL(string: "https://example.invalid/\(version).zip")!, length: 1_000,
                      signature: "sig-\(version)")
    }

    func problem(_ version: String, _ message: String, retries: Bool) -> IFUpdateProblem {
        IFUpdateProblem(version: version, message: message, date: now, retries: retries)
    }

    func removeDefaults() {
        defaults.removePersistentDomain(forName: suite)
    }

    func finishDownload(_ index: Int) {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? archive.write(to: path)
        let file = try? FileHandle(forReadingFrom: path)
        try? FileManager.default.removeItem(at: path)
        _ = try? file?.seekToEnd()
        downloads[index].file = file
        downloads[index].completion(file.map { .success($0) } ?? .failure(URLError(.unknown)))
    }
}

@MainActor
private final class ResultBox {
    var result: Result<FileHandle, any Error>?
}

@MainActor
private final class AnswerBox {
    var replies: [IFHelperReply] = []
    var onMain = true
}

private final class FakeHelper: NSObject, IFUpdaterProtocol, NSXPCListenerDelegate, @unchecked Sendable {
    enum Mode { case install, refuse, hangUp }
    private let mode: Mode
    private let state = OSAllocatedUnfairLock(initialState: (data: [Data](), signatures: [String]()))

    init(_ mode: Mode) { self.mode = mode }

    var received: [Data] { state.withLock { $0.data } }
    var signatures: [String] { state.withLock { $0.signatures } }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: IFUpdaterProtocol.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func install(_ archive: FileHandle, signature: String, reply: @escaping @Sendable (String?) -> Void) {
        let content = archive.readDataToEndOfFile()
        state.withLock { $0.data.append(content) }
        state.withLock { $0.signatures.append(signature) }
        switch mode {
        case .install: reply(nil)
        case .refuse: reply("no")
        case .hangUp: NSXPCConnection.current()?.invalidate()
        }
    }
}
