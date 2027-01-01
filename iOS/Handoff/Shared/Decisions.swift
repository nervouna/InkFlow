import Foundation

struct Decisions {
    struct Choice {
        let id: SentenceID
        let text: String
        let reply: Reply?
    }

    private struct Pending {
        let id: SentenceID
        let frames: Int
        let digest: Data
        var local: String?
        var deadline: Double?
        var reply: Reply?
    }

    let session = UUID()
    let document: UUID
    let route: Route
    private var queue: [Pending] = []
    private var next = 0
    private(set) var cancelled = false

    init(document: UUID, route: Route) {
        self.document = document
        self.route = route
    }

    mutating func begin(frames: Int, digest: Data) -> SentenceID? {
        guard !cancelled, queue.count < 4, (1...Handoff.maxFrames).contains(frames) else { return nil }
        let id = SentenceID(session: session, number: next, route: route)
        next += 1
        queue.append(Pending(id: id, frames: frames, digest: digest))
        return id
    }

    mutating func local(_ text: String, id: SentenceID, now: Double) {
        guard let i = queue.firstIndex(where: { $0.id == id }), queue[i].local == nil else { return }
        queue[i].local = text
        queue[i].deadline = now + Handoff.budget
    }

    mutating func receive(_ reply: Reply, now: Double) -> Bool {
        guard route != .apple, let i = queue.firstIndex(where: { $0.id == reply.id }) else { return false }
        let item = queue[i]
        guard item.reply == nil, reply.digest == item.digest, reply.frames == item.frames,
              reply.received <= reply.started, reply.started <= reply.finished, reply.finished <= now,
              now < (item.deadline ?? .infinity), reply.text?.isEmpty != true else { return false }
        queue[i].reply = reply
        return true
    }

    mutating func take(document current: UUID?, now: Double, failedAt: Int? = nil) -> Choice? {
        guard current == document else {
            cancel()
            return nil
        }
        guard let item = queue.first, let local = item.local, let deadline = item.deadline else { return nil }
        if let failedAt {
            guard item.id.number < failedAt else { return nil }
        } else if route != .apple, item.reply == nil, now < deadline {
            return nil
        }
        queue.removeFirst()
        return Choice(id: item.id, text: item.reply?.text ?? local, reply: item.reply)
    }

    mutating func cancel() {
        cancelled = true
        queue.removeAll()
    }
}
