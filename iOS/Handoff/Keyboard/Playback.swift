import CryptoKit
import Foundation

@MainActor
final class Playback {
    enum Failure: Error { case localTimeout }

    typealias Partial = @Sendable (String) async -> Void
    typealias Recognize = @Sendable (AsyncStream<Data>, @escaping Partial) async throws -> String

    private var decisions: Decisions
    private let currentDocument: () -> UUID?
    private let insert: (String) -> Void
    private let preview: (String) -> Void
    private let channel: Channel?
    private var awaitingReply = Set<SentenceID>()
    private var timers: [SentenceID: DispatchSourceTimer] = [:]
    private var workers: [Task<Void, Never>] = []
    private let completion = AsyncStream<Void>.makeStream()
    private let count: Int
    private var report: Report
    private var current: SentenceID?
    private var failure: Error?

    init(document: UUID, route: Route, count: Int, channel: Channel?,
         currentDocument: @escaping () -> UUID?, insert: @escaping (String) -> Void,
         preview: @escaping (String) -> Void) {
        decisions = Decisions(document: document, route: route)
        report = Report(route: route)
        self.count = count
        self.channel = channel
        self.currentDocument = currentDocument
        self.insert = insert
        self.preview = preview
    }

    func cancel() {
        guard !report.cancelled else { return }
        decisions.cancel()
        report.cancelled = true
        workers.forEach { $0.cancel() }
        timers.values.forEach { $0.cancel() }
        timers.removeAll()
        completion.continuation.finish()
    }

    func play(_ pcm: Data, tapped: Double = Handoff.now, recognize: @escaping Recognize) async throws -> Report {
        guard (1...20).contains(count), !pcm.isEmpty, pcm.count.isMultiple(of: 2),
              pcm.count <= Handoff.maxFrames * 2 else { throw CocoaError(.fileReadCorruptFile) }
        let digest = Data(SHA256.hash(data: pcm))
        if let channel, decisions.route != .apple, let notifications = try? await channel.notifications(.reply) {
            workers.append(Task {
                for await _ in notifications { await readReplies() }
            })
        }
        do {
            for index in 0..<count {
                guard activeDocument() != nil else { break }
                let began = index == 0 ? tapped : Handoff.now
                try await send(pcm, digest: digest, began: began, recognize: recognize)
            }
            for await _ in completion.stream {}
        } catch {
            failure = error
            cancel()
        }
        workers.forEach { $0.cancel() }
        workers.removeAll()
        report.keyboard = Footprint.read()
        if let channel {
            if decisions.route != .apple { try await channel.cancel(decisions.session) }
            try await channel.save(report)
        }
        if let failure { throw failure }
        return report
    }

    private func activeDocument() -> UUID? {
        guard !decisions.cancelled, !Task.isCancelled,
              let document = currentDocument(), document == decisions.document else {
            cancel()
            return nil
        }
        return document
    }

    private func send(_ pcm: Data, digest: Data, began: Double, recognize: @escaping Recognize) async throws {
        let frames = pcm.count / 2
        guard let id = decisions.begin(frames: frames, digest: digest) else { throw Mailbox.Failure.full }
        current = id
        if id.route != .apple { awaitingReply.insert(id) }
        report.samples.append(Sample(began: began))
        preview("第 \(id.number + 1) 句，共 \(count) 句")
        let capacity = Handoff.maxFrames / Handoff.chunkFrames
        let stream = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(capacity))
        defer { stream.continuation.finish() }
        if id.route != .probe {
            startApple(id, stream: stream.stream, recognize: recognize)
        }
        var transport = id.route == .apple ? nil : channel
        do {
            try await transport?.begin(id)
        } catch {
            transport = nil
        }
        let start = Handoff.now
        for (index, offset) in stride(from: 0, to: frames, by: Handoff.chunkFrames).enumerated() {
            let end = min(offset + Handoff.chunkFrames, frames)
            let due = start + Double(end) / Double(Handoff.sampleRate)
            try await Task.sleep(for: .seconds(max(0, due - Handoff.now)))
            guard activeDocument() != nil else { return }
            if index == 0 { report.samples[id.number].audio = Handoff.now }
            if end == frames { report.samples[id.number].end = Handoff.now }
            let chunk = pcm[(offset * 2)..<(end * 2)]
            if id.route != .probe { stream.continuation.yield(chunk) }
            do {
                try await transport?.append(chunk, index: index, to: id)
            } catch {
                transport = nil
            }
        }
        guard activeDocument() != nil else { return }
        guard let end = report.samples[id.number].end else { throw Mailbox.Failure.invalid }
        stream.continuation.finish()
        if id.route == .probe {
            finalized("", id: id)
        } else {
            workers.append(Task {
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled, report.samples[id.number].local == nil {
                    fail(Failure.localTimeout, at: id)
                }
            })
        }
        do {
            try await transport?.finish(id, frames: frames, sent: end)
        } catch {
            transport = nil
        }
        if id.route != .apple, transport == nil { report.samples[id.number].transportFailed = true }
    }

    private func startApple(_ id: SentenceID, stream: AsyncStream<Data>, recognize: @escaping Recognize) {
        workers.append(Task {
            do {
                let text = try await recognize(stream) { text in
                    await self.show(text, id: id)
                }
                guard activeDocument() != nil else { return }
                finalized(text, id: id)
            } catch {
                fail(error, at: id)
            }
        })
    }

    private func fail(_ error: Error, at id: SentenceID) {
        guard !Task.isCancelled, activeDocument() != nil else { return }
        failure = error
        drain(failedAt: id.number)
        cancel()
    }

    private func show(_ text: String, id: SentenceID) {
        guard current == id, activeDocument() != nil, report.samples[id.number].local == nil else { return }
        if report.samples[id.number].firstPartial == nil { report.samples[id.number].firstPartial = Handoff.now }
        preview(text)
    }

    private func finalized(_ text: String, id: SentenceID) {
        let now = Handoff.now
        report.samples[id.number].local = now
        decisions.local(text, id: id, now: now)
        drain()
        guard awaitingReply.contains(id) else { return }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timers[id] = timer
        let deadline = now + Handoff.budget
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let remaining = deadline - Handoff.now
            if remaining > 0 {
                timers[id]?.schedule(deadline: .now() + remaining)
            } else {
                drain()
            }
        }
        timer.schedule(deadline: .now() + max(0, deadline - Handoff.now))
        timer.activate()
    }

    private func readReplies() async {
        guard let channel else { return }
        for id in awaitingReply {
            guard let reply = try? await channel.response(id),
                  activeDocument() != nil, awaitingReply.contains(id) else { continue }
            if decisions.receive(reply, now: Handoff.now) {
                awaitingReply.remove(id)
                drain()
            } else {
                report.rejected += 1
            }
        }
    }

    private func drain(failedAt: Int? = nil) {
        while let document = activeDocument(),
              let choice = decisions.take(document: document, now: Handoff.now, failedAt: failedAt) {
            let index = choice.id.number
            timers.removeValue(forKey: choice.id)?.cancel()
            awaitingReply.remove(choice.id)
            if let reply = choice.reply {
                report.samples[index].received = reply.received
                report.samples[index].started = reply.started
                report.samples[index].finished = reply.finished
                report.samples[index].background = reply.inBackground
                if reply.text == nil {
                    report.samples[index].declined = true
                } else {
                    report.samples[index].consumed = Handoff.now
                }
            } else if failedAt == nil, choice.id.route != .apple, !report.samples[index].transportFailed {
                report.samples[index].timedOut = true
            }
            if let channel, choice.id.route != .apple {
                Task { try? await channel.acknowledge(choice.id) }
            }
            if !choice.text.isEmpty {
                insert(choice.text)
                report.samples[index].issued = Handoff.now
            }
            if current == choice.id { preview("已处理 \(index + 1) 句") }
            if index + 1 == count { completion.continuation.finish() }
        }
    }
}
