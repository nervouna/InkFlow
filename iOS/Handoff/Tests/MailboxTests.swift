import CryptoKit
import Darwin
import Foundation

enum MailboxTests {
    private static let chunk = Data(repeating: 23, count: Handoff.chunkFrames * 2)

    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try roundTrip(root)
        try interleave(root)
        try damaged(root)
        try draft(root)
        try expiry(root)
        try suspendedWriter(root)
        print("PASS mailbox: PCM fidelity, sequencing, restart, corruption, contention, cancellation and expiry")
    }

    private static func check(_ value: Bool, line: UInt = #line) {
        precondition(value, "Mailbox invariant", line: line)
    }

    private static func reject(_ expected: Mailbox.Failure = .invalid, _ body: () throws -> Void) throws {
        do {
            try body()
            preconditionFailure("Invalid transaction accepted")
        } catch let error as Mailbox.Failure {
            check(error == expected)
        }
    }

    private static func answer(_ request: Request, digest: Data? = nil) -> Reply {
        let now = Handoff.now
        return Reply(id: request.id, frames: request.pcm.count / 2,
                     digest: digest ?? Data(SHA256.hash(data: request.pcm)),
                     received: now, started: now, finished: now, inBackground: true, text: "test")
    }

    private static func roundTrip(_ root: URL) throws {
        let keyboard = Mailbox(root: root)
        let app = Mailbox(root: root)
        let id = SentenceID(session: UUID(), number: 0, route: .paired)
        let wrong = SentenceID(session: id.session, number: 0)
        try keyboard.begin(id)
        try reject { try keyboard.begin(wrong) }
        try reject { try keyboard.append(chunk, index: 0, to: wrong) }
        try reject { try keyboard.append(Data(), index: 0, to: id) }
        try reject { try keyboard.append(Data([1]), index: 0, to: id) }
        try reject { try keyboard.append(chunk + chunk, index: 0, to: id) }
        try reject { try keyboard.append(chunk, index: 1, to: id) }
        try keyboard.append(chunk, index: 0, to: id)
        try reject { try keyboard.append(chunk, index: 0, to: id) }
        try reject { try keyboard.finish(id, frames: 1, sent: Handoff.now) }
        try check(app.pending().isEmpty)
        let tail = Data([7, 8])
        try keyboard.append(tail, index: 1, to: id)
        let frames = Handoff.chunkFrames + 1
        try keyboard.finish(id, frames: frames, sent: Handoff.now)
        try reject { try keyboard.append(tail, index: 2, to: id) }
        try reject { try keyboard.finish(id, frames: frames, sent: Handoff.now) }
        let first = try app.pending()
        let restarted = Mailbox(root: root)
        let second = try restarted.pending()
        check(first.count == 1 && second.count == 1)
        check(first[0].id == id && first[0].pcm == chunk + tail && first[0].pcm == second[0].pcm)
        try reject { try app.publish(answer(first[0], digest: Data())) }
        let response = answer(second[0])
        try restarted.publish(response)
        try reject { try app.publish(answer(first[0])) }
        try check(app.pending().isEmpty)
        try check(keyboard.reply(for: wrong) == nil)
        try check(keyboard.reply(for: id) == response)
        try keyboard.acknowledge(id)
        try check(keyboard.reply(for: id) == nil)
        try reject { try app.publish(response) }
        try reject { try keyboard.begin(id) }
    }

    private static func interleave(_ root: URL) throws {
        let sender = Mailbox(root: root)
        let session = UUID()
        let ids = (0..<5).map { SentenceID(session: session, number: $0) }
        for id in ids.prefix(4) {
            try sender.begin(id)
        }
        try reject(.full) { try sender.begin(ids[4]) }
        func concurrent(_ write: @Sendable (Mailbox, SentenceID) throws -> Void) {
            DispatchQueue.concurrentPerform(iterations: 4) { i in
                do {
                    try write(Mailbox(root: root), ids[i])
                } catch let failure as Mailbox.Failure {
                    preconditionFailure("Concurrent write failed: \(failure)")
                } catch {
                    preconditionFailure("Concurrent write failed: \((error as NSError).code)")
                }
            }
        }
        concurrent { box, id in
            try box.append(Data([UInt8(id.number), 42]), index: 0, to: id)
        }
        try check(sender.pending().isEmpty)
        concurrent { box, id in
            try box.finish(id, frames: 1, sent: Handoff.now)
        }
        let requests = try sender.pending()
        check(requests.count == 4)
        for request in requests {
            check(request.pcm == Data([UInt8(request.id.number), 42]))
        }
        try sender.publish(answer(requests[2]))
        try sender.cancel(session)
        try check(sender.pending().isEmpty)
        try check(sender.reply(for: ids[2]) == nil)
        try reject { try sender.publish(answer(requests[3])) }
        try reject { try sender.begin(ids[4]) }
    }

    private static func damaged(_ root: URL) throws {
        let sender = Mailbox(root: root)
        let session = UUID()
        let directory = root.appendingPathComponent("Mailbox")
        for number in 0..<4 {
            let id = SentenceID(session: session, number: number)
            try sender.begin(id)
            try sender.append(chunk, index: 0, to: id)
            try sender.finish(id, frames: Handoff.chunkFrames, sent: Handoff.now)
            let audio = directory.appendingPathComponent("\(session)-\(number).pcm")
            switch number {
            case 0: try FileManager.default.removeItem(at: audio)
            case 1: try Data([0]).write(to: audio)
            case 2: try Data(repeating: 0, count: chunk.count).write(to: audio)
            default: break
            }
        }
        let requests = try sender.pending()
        check(requests.count == 1 && requests[0].id.number == 3)
        let index = directory.appendingPathComponent("Index")
        var bytes = try Data(contentsOf: index)
        let range = bytes.range(of: Data("pcm-s16le-16000-mono".utf8))
        guard let range else { preconditionFailure("Format missing from wire data") }
        bytes.replaceSubrange(range, with: Data("pcm-s16le-48000-mono".utf8))
        let body = bytes.dropFirst(SHA256.Digest.byteCount)
        try (Data(SHA256.hash(data: body)) + body).write(to: index)
        try check(sender.pending().isEmpty)
        let interrupted = SentenceID(session: session, number: 4)
        try sender.begin(interrupted)
        let partial = directory.appendingPathComponent("\(session)-4.pcm")
        try chunk.write(to: partial)
        try sender.sweep()
        check(!FileManager.default.fileExists(atPath: partial.path))
        try sender.begin(SentenceID(session: session, number: 5))
        try Data([1, 2]).write(to: index)
        try sender.sweep()
        try check(FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    private static func draft(_ root: URL) throws {
        let box = Mailbox(root: root)
        let id = SentenceID(session: UUID(), number: 0, route: .paired)
        try box.begin(id)
        let count = Handoff.draftFrames / Handoff.chunkFrames
        for index in 0..<count { try box.append(chunk, index: index, to: id) }
        try check(box.pending().isEmpty)
        let prefix = try box.pending(includeDrafts: true)[0]
        check(!prefix.final && prefix.pcm.count == Handoff.draftFrames * 2)
        try reject { try box.publish(answer(prefix)) }
        try box.append(chunk, index: count, to: id)
        try box.finish(id, frames: Handoff.draftFrames + Handoff.chunkFrames, sent: Handoff.now)
        let final = try box.pending(includeDrafts: true)[0]
        check(final.final && final.pcm == prefix.pcm + chunk)
        try box.publish(answer(final))
        try box.acknowledge(id)
    }

    private static func expiry(_ root: URL) throws {
        let sender = Mailbox(root: root)
        let id = SentenceID(session: UUID(), number: 0)
        try sender.begin(id)
        try sender.append(chunk, index: 0, to: id)
        try sender.finish(id, frames: Handoff.chunkFrames, sent: Handoff.now)
        let request = try sender.pending()[0]
        let orphan = SentenceID(session: UUID(), number: 1)
        try sender.begin(orphan)
        try sender.append(chunk, index: 0, to: orphan)
        let later = Date().addingTimeInterval(Handoff.lifetime + 1)
        let restarted = Mailbox(root: root, clock: { later })
        try reject { try restarted.append(chunk, index: 1, to: orphan) }
        let directory = root.appendingPathComponent("Mailbox")
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        check(remaining == ["Index"])
        try check(restarted.pending().isEmpty)
        try reject { try restarted.publish(answer(request)) }
    }

    private static func suspendedWriter(_ root: URL) throws {
        let box = Mailbox(root: root)
        let id = SentenceID(session: UUID(), number: 0)
        try box.begin(id)
        try box.append(chunk, index: 0, to: id)
        try box.finish(id, frames: Handoff.chunkFrames, sent: Handoff.now)
        let ready = try box.pending()[0]
        let directory = root.appendingPathComponent("Mailbox")
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY)
        precondition(fd >= 0)
        defer { close(fd) }
        precondition(flock(fd, LOCK_EX | LOCK_NB) == 0)
        try reject(.busy) { try Mailbox(root: root).sweep() }
        try box.cancel(id.session)
        check(flock(fd, LOCK_UN) == 0)
        let fresh = Mailbox(root: root)
        try check(fresh.pending().isEmpty)
        try reject { try fresh.publish(answer(ready)) }
        try reject { try fresh.begin(SentenceID(session: id.session, number: 1)) }
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        check(files == ["Index"])
    }
}
