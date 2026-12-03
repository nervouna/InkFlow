import Foundation
import InkFlowRime

package struct IFUpdateOffer: Equatable, Sendable {
    package let version: String
    package let url: URL
    package let length: UInt64
    package let signature: String

    package init(version: String, url: URL, length: UInt64, signature: String) {
        self.version = version
        self.url = url
        self.length = length
        self.signature = signature
    }
}

package enum IFHelperReply: Sendable {
    case installed
    case refused
    case unreachable
}

@MainActor
package protocol IFUpdateWindow: AnyObject, Sendable {
    func downloadBegan(length: UInt64, cancel: @escaping @MainActor () -> Void)
    func downloadReceived(_ bytes: UInt64)
    func downloadFinished()
    func fail(_ message: String)
    func dismiss()
}

@MainActor
package final class IFHelperUpdates {
    package static let refusedText = "更新没有安装，墨流保持原样。"
    package static let unreachableText = "更新助手没有响应，请重新运行墨流的安装包。"

    package struct Environment {
        package typealias Progress = @Sendable (UInt64) -> Void
        package typealias Finished = @MainActor (Result<FileHandle, any Error>) -> Void
        package typealias Download = @MainActor (URL, Progress?, @escaping Finished) -> @MainActor () -> Void
        package typealias Answered = @MainActor (IFHelperReply) -> Void
        package typealias Install = @MainActor (FileHandle, String, @escaping Answered) -> Void
        package typealias Record = @MainActor (StaticString, LocalDiagnosticEvent.Outcome, StaticString?, UUID,
                                               (any Error)?) -> Void
        package var autoInstall: @MainActor () -> Bool
        package var download: Download
        package var install: Install
        package var record: Record

        package init(autoInstall: @escaping @MainActor () -> Bool, install: @escaping Install,
                     download: @escaping Download = IFUpdateDownloader.start,
                     record: @escaping Record = { event, outcome, reason, correlation, error in
                         IFUpdateDiagnostics.record(event: event, outcome: outcome, reason: reason,
                                                    correlation: correlation, error: error)
                     }) {
            self.autoInstall = autoInstall
            self.install = install
            self.download = download
            self.record = record
        }
    }

    @MainActor private final class Entry {
        let offer: IFUpdateOffer
        let correlation: UUID
        var window: (any IFUpdateWindow)?
        var cancelDownload: (@MainActor () -> Void)?
        var file: FileHandle?
        var sent = false

        init(_ offer: IFUpdateOffer, _ correlation: UUID, _ window: (any IFUpdateWindow)?) {
            self.offer = offer
            self.correlation = correlation
            self.window = window
        }
    }

    private let environment: Environment
    private let idle: IFUpdateIdleInstaller
    private var entry: Entry?

    package init(environment: Environment, idle: IFUpdateIdleInstaller) {
        self.environment = environment
        self.idle = idle
    }

    package func downloadInBackground(_ offer: IFUpdateOffer, correlation: UUID) {
        if entry?.offer.version == offer.version { return }
        _ = start(offer, correlation, window: nil)
    }

    package func installNow(_ offer: IFUpdateOffer?, correlation: UUID, window: any IFUpdateWindow) {
        guard let offer else { return window.fail(Self.refusedText) }
        if let entry, entry.offer.version == offer.version, entry.file != nil {
            entry.window = window
            window.downloadBegan(length: offer.length, cancel: canceller(entry))
            if !entry.sent { send(entry) }
            return
        }
        let entry = start(offer, correlation, window: window)
        window.downloadBegan(length: offer.length, cancel: canceller(entry))
    }

    package func skip(version: String) {
        guard let entry, entry.offer.version == version, !entry.sent else { return }
        record(entry.file == nil ? "updateDownload" : "updateInstall", .skipped, entry, reason: "skippedVersion")
        drop(entry)
    }

    private func start(_ offer: IFUpdateOffer, _ correlation: UUID, window: (any IFUpdateWindow)?) -> Entry {
        drop(self.entry)
        let entry = Entry(offer, correlation, window)
        self.entry = entry
        record("updateDownload", .begin, entry)
        entry.cancelDownload = environment.download(offer.url, progressHandler(entry, window)) { [weak self] result in
            self?.downloaded(entry, result)
        }
        return entry
    }

    private func progressHandler(_ entry: Entry, _ window: (any IFUpdateWindow)?) -> Environment.Progress? {
        guard let window else { return nil }
        return { [weak self] bytes in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if self?.entry === entry { window.downloadReceived(bytes) } }
            }
        }
    }

    private func canceller(_ entry: Entry) -> @MainActor () -> Void {
        { [weak self] in
            guard self?.entry === entry else { return }
            entry.cancelDownload?()
        }
    }

    private func downloaded(_ entry: Entry, _ result: Result<FileHandle, any Error>) {
        guard self.entry === entry else { return close(result) }
        entry.cancelDownload = nil
        switch result {
        case .success(let file):
            entry.file = file
            record("updateDownload", .completed, entry)
            if entry.window != nil { return send(entry) }
            idle.schedule { [weak self] in self?.idleMoment(entry) }
        case .failure(let error):
            let cancelled = (error as? URLError)?.code == .cancelled
            record("updateDownload", cancelled ? .cancelled : .failed, entry, error: cancelled ? nil : error)
            if cancelled { entry.window?.dismiss() } else { entry.window?.fail(error.localizedDescription) }
            self.entry = nil
        }
    }

    private func idleMoment(_ entry: Entry) {
        guard self.entry === entry else { return }
        guard environment.autoInstall() else {
            record("updateInstall", .skipped, entry, reason: "toggleOff")
            return drop(entry)
        }
        send(entry)
    }

    private func send(_ entry: Entry) {
        guard let file = entry.file else { return }
        idle.cancel()
        entry.sent = true
        entry.window?.downloadFinished()
        try? file.seek(toOffset: 0)
        record("updateInstall", .begin, entry)
        environment.install(file, entry.offer.signature) { [weak self] reply in self?.replied(entry, reply) }
    }

    private func replied(_ entry: Entry, _ reply: IFHelperReply) {
        guard self.entry === entry else { return }
        drop(entry, dismissing: false)
        switch reply {
        case .installed:
            record("updateInstall", .completed, entry)
            entry.window?.dismiss()
        case .refused:
            record("updateInstall", .failed, entry, reason: "refused")
            entry.window?.fail(Self.refusedText)
        case .unreachable:
            record("updateInstall", .failed, entry, reason: "helperUnreachable")
            entry.window?.fail(Self.unreachableText)
        }
    }

    private func drop(_ entry: Entry?, dismissing: Bool = true) {
        guard let entry else { return }
        if self.entry === entry { self.entry = nil }
        idle.cancel()
        entry.cancelDownload?()
        entry.cancelDownload = nil
        try? entry.file?.close()
        if dismissing { entry.window?.dismiss() }
    }

    private func close(_ result: Result<FileHandle, any Error>) {
        if case .success(let file) = result { try? file.close() }
    }

    private func record(_ event: StaticString, _ outcome: LocalDiagnosticEvent.Outcome, _ entry: Entry,
                        reason: StaticString? = nil, error: (any Error)? = nil) {
        environment.record(event, outcome, reason, entry.correlation, error)
    }
}
