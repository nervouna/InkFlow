import Foundation
import Synchronization

@MainActor
enum PlaybackTests {
    nonisolated private static let sample = Data(repeating: 9, count: Handoff.chunkFrames * 2)
    private static let local: Playback.Recognize = { chunks, partial in
        for await _ in chunks {
            try Task.checkCancellation()
            await partial("draft")
        }
        return "local"
    }

    @MainActor
    private final class Host {
        var document: UUID? = UUID()
        var issued: [String] = []
        var previews: [String] = []

        func player(_ route: Route, count: Int, channel: Channel?) -> Playback {
            Playback(document: document!, route: route, count: count, channel: channel,
                     currentDocument: { self.document }, insert: { self.issued.append($0) },
                     preview: { self.previews.append($0) })
        }
    }

    static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let channel = Channel(root: root)
        try await absent(channel)
        try await interruptions(channel)
        try await failedNextSentence(channel)
        try await delayedFinal(channel)
        print("PASS finalized prefix survives the next failure and delayed local finals do not double-count replies")
        try await missingModel(channel)
        try await roundTrips(channel, root: root)
        let report = try await channel.load()
        precondition(report?.replies == 2)
        let bytes = try Data(contentsOf: root.appending(path: "Results/Latest.plist"))
        for forbidden in ["draft", "peer", "〔", "document", "session", "pcm", "digest"] {
            precondition(bytes.range(of: Data(forbidden.utf8)) == nil)
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Mailbox").path)
        precondition(files.allSatisfy { !$0.hasSuffix(".pcm") })
        print("PASS playback: no remaining audio or text in the timing report")
    }

    private static func absent(_ channel: Channel) async throws {
        let host = Host()
        let report = try await host.player(.paired, count: 6, channel: channel).play(sample, recognize: local)
        precondition(host.issued == Array(repeating: "local", count: 6))
        precondition(report.timeouts == 6 && !report.cancelled)
        precondition(report.samples[1].began! < report.samples[0].issued!)
        let offline = Host()
        let control = try await offline.player(.apple, count: 2, channel: nil).play(sample, recognize: local)
        precondition(offline.issued == ["local", "local"] && control.replies == 0 && control.timeouts == 0)
        print("PASS unavailable companion: six fallbacks in order without blocking the next sentence")
    }

    private static func interruptions(_ channel: Channel) async throws {
        for reason in 0..<3 {
            let host = Host()
            let playback = host.player(.paired, count: 2, channel: channel)
            let task = Task { try await playback.play(sample, recognize: local) }
            try await Task.sleep(for: .milliseconds(130))
            switch reason {
            case 0: host.document = nil
            case 1: host.document = UUID()
            default: playback.cancel()
            }
            let result = try await task.value
            precondition(result.cancelled && host.issued.isEmpty)
            let remaining = try await channel.requests()
            precondition(remaining.isEmpty)
        }
        print("PASS cancellation, access loss and replaced document stop insertion")
    }

    private static func failedNextSentence(_ channel: Channel) async throws {
        let sequence = Mutex(0)
        let control: Playback.Recognize = { chunks, partial in
            let index = sequence.withLock { value in
                value += 1
                return value
            }
            if index == 2 {
                try await Task.sleep(for: .milliseconds(75))
                throw ApplePass.Failure.unavailable
            }
            return try await local(chunks, partial)
        }
        let host = Host()
        let playback = host.player(.paired, count: 2, channel: channel)
        do {
            _ = try await playback.play(sample, recognize: control)
            preconditionFailure("Missing recognition error")
        } catch ApplePass.Failure.unavailable {}
        precondition(host.issued == ["local"])
        let report = try await channel.load()
        precondition(report?.timeouts == 0 && report?.cancelled == true)
    }

    private static func delayedFinal(_ channel: Channel) async throws {
        let responder = Responder(channel: channel, recognize: { _ in "peer" },
                                  backgroundStart: { nil }, status: { _ in })
        let listener = Task { await responder.listen() }
        defer { listener.cancel() }
        let host = Host()
        let slow: Playback.Recognize = { chunks, partial in
            let text = try await local(chunks, partial)
            try await Task.sleep(for: .milliseconds(205))
            return text
        }
        let result = try await host.player(.paired, count: 8, channel: channel).play(sample, recognize: slow)
        precondition(host.issued == Array(repeating: "peer", count: 8))
        precondition(result.rejected == 0 && result.replies == 8)
    }

    private static func missingModel(_ channel: Channel) async throws {
        let app = Responder(channel: channel, recognize: { _ in nil }, backgroundStart: { nil }, status: { _ in })
        let listener = Task { await app.listen() }
        defer { listener.cancel() }
        let host = Host()
        let result = try await host.player(.paired, count: 1, channel: channel).play(sample, recognize: local)
        precondition(host.issued == ["local"] && result.replies == 0 && result.timeouts == 0)
        precondition(result.samples.first?.declined == true)
        print("PASS explicit unavailable result falls back once without counting a timeout")
    }

    private static func roundTrips(_ channel: Channel, root: URL) async throws {
        let receiver = Process()
        receiver.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        receiver.arguments = ["--receiver", root.path]
        try receiver.run()
        defer {
            if receiver.isRunning { receiver.terminate() }
            receiver.waitUntilExit()
        }
        let host = Host()
        let report = try await host.player(.probe, count: 20, channel: channel).play(sample, recognize: local)
        precondition(host.issued == (1...20).map { "〔\($0)〕" })
        precondition(report.replies == 20 && report.timeouts == 0 && report.rejected == 0)
        precondition(report.samples.allSatisfy { !$0.confirmed(in: 0..<Handoff.now) })
        let pair = Host()
        let results = try await pair.player(.paired, count: 2, channel: channel).play(sample, recognize: local)
        precondition(pair.issued == ["peer", "peer"] && results.replies == 2)
        print("PASS two-process responder, end to insertion callback (n, p50/p95):", report.timings(\.end, \.issued))
    }

    static func receive(root: URL) async {
        let responder = Responder(
            channel: Channel(root: root),
            recognize: { request in
                guard request.pcm == sample else { return nil }
                return "peer"
            },
            backgroundStart: { nil },
            status: { _ in }
        )
        await responder.listen()
    }

    static func speech(url: URL) async throws {
        let sample = try Data(contentsOf: url)
        for times in [1, 5] {
            var clip = Data()
            for _ in 0..<times { clip.append(sample) }
            let host = Host()
            let trial = host.player(.apple, count: 1, channel: nil)
            let result = try await trial.play(clip, recognize: ApplePass.recognize)
            precondition(!result.cancelled && host.issued.count == 1 && !host.issued[0].isEmpty)
            print("PASS local speech, end to insertion callback (n, p50/p95):", result.timings(\.end, \.issued))
        }
    }
}
