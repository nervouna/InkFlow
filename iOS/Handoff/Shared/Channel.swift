import CryptoKit
import Foundation

actor Channel {
    private let root: URL
    private let box: Mailbox

    init(root: URL) {
        self.root = root
        box = Mailbox(root: root)
    }

    static func shared() async throws -> Channel {
        let channel = try Channel(root: Handoff.container())
        try await channel.sweep()
        return channel
    }

    func notifications(_ signal: Signal) throws -> AsyncStream<Void> {
        try signal.notifications(in: root)
    }

    func sweep() throws {
        try box.sweep()
    }

    func begin(_ id: SentenceID) throws {
        try box.begin(id)
    }

    func append(_ pcm: Data, index: Int, to id: SentenceID) throws {
        try box.append(pcm, index: index, to: id)
        if id.route == .paired, (index + 1) * Handoff.chunkFrames == Handoff.draftFrames {
            try Signal.request.post(in: root)
        }
    }

    func finish(_ id: SentenceID, frames: Int, sent: Double) throws {
        try box.finish(id, frames: frames, sent: sent)
        try Signal.request.post(in: root)
    }

    func requests(includeDrafts: Bool = false) throws -> [Request] {
        try box.pending(includeDrafts: includeDrafts)
    }

    func publish(_ reply: Reply) throws {
        try box.publish(reply)
        try Signal.reply.post(in: root)
    }

    func response(_ id: SentenceID) throws -> Reply? {
        try box.reply(for: id)
    }

    func acknowledge(_ id: SentenceID) throws {
        try box.acknowledge(id)
    }

    func cancel(_ session: UUID) throws {
        try box.cancel(session)
    }

    func save(_ report: Report) throws {
        var directory = root.appending(path: "Results", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let data = try PropertyListEncoder().encode(report)
        try data.write(to: directory.appending(path: "Latest.plist"), options: [.atomic, .completeFileProtection])
        try Signal.report.post(in: root)
    }

    func load() throws -> Report? {
        let url = root.appending(path: "Results/Latest.plist")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try PropertyListDecoder().decode(Report.self, from: Data(contentsOf: url))
    }
}

extension Request {
    func answer(_ text: String?, received: Double, started: Double, background: Bool) -> Reply {
        Reply(id: id, frames: pcm.count / 2, digest: Data(SHA256.hash(data: pcm)), received: received,
              started: started, finished: Handoff.now, inBackground: background, text: text)
    }
}
