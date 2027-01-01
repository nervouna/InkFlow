import Foundation

enum DecisionTests {
    static func run() {
        var sample = Sample(began: 1, end: 2, received: 3, started: 4, finished: 5,
                            consumed: 6, issued: 7, background: true)
        precondition(sample.confirmed(in: 1..<8))
        precondition(!sample.confirmed(in: 1..<7))
        precondition(!sample.confirmed(in: 2..<8))
        precondition(!sample.confirmed(in: nil))
        sample.background = false
        precondition(!sample.confirmed(in: 0..<8))
        sample.background = true
        sample.started = 5.5
        precondition(!sample.confirmed(in: 0..<8))
        let document = UUID()
        var queue = Decisions(document: document, route: .paired)
        let digest = Data(repeating: 1, count: 32)
        let a = queue.begin(frames: 12, digest: digest)!
        let b = queue.begin(frames: 12, digest: digest)!
        func reply(_ id: SentenceID, frames: Int = 12, data: Data? = nil) -> Reply {
            Reply(id: id, frames: frames, digest: data ?? digest, received: 1, started: 2,
                  finished: 3, inBackground: true, text: "peer")
        }
        queue.local("first", id: a, now: 3)
        precondition(queue.receive(reply(b), now: 3.1))
        precondition(!queue.receive(reply(b), now: 3.1))
        queue.local("second", id: b, now: 3.1)
        precondition(queue.take(document: document, now: 3.29) == nil)
        precondition(!queue.receive(reply(a, frames: 11), now: 3.29))
        precondition(!queue.receive(reply(a, data: Data()), now: 3.29))
        precondition(!queue.receive(reply(a), now: 3.3))
        queue.local("replacement", id: a, now: 3.3)
        precondition(queue.take(document: document, now: 3.3)?.text == "first")
        precondition(queue.take(document: document, now: 3.3)?.id == b)
        precondition(queue.take(document: document, now: 4) == nil)
        precondition(!queue.receive(reply(a), now: 4))
        let c = queue.begin(frames: 12, digest: digest)!
        queue.local("third", id: c, now: 4)
        precondition(queue.receive(reply(c), now: 4.1))
        precondition(queue.take(document: UUID(), now: 4.1) == nil)
        precondition(queue.cancelled && queue.take(document: document, now: 4.5) == nil)
        precondition(queue.begin(frames: 12, digest: digest) == nil)
        for current in [document, nil] {
            var restarted = Decisions(document: document, route: .paired)
            let next = restarted.begin(frames: 12, digest: digest)!
            precondition(!restarted.receive(reply(a), now: 4.2))
            restarted.local("local", id: next, now: 4.2)
            if current != nil { restarted.cancel() }
            precondition(restarted.take(document: current, now: 5) == nil)
            precondition(restarted.cancelled)
        }
        var local = Decisions(document: document, route: .apple)
        let id = local.begin(frames: 12, digest: digest)!
        precondition(!local.receive(reply(id), now: 5))
        local.local("local", id: id, now: 5)
        precondition(local.take(document: document, now: 5)?.text == "local")
        for _ in 0..<4 { precondition(local.begin(frames: 12, digest: digest) != nil) }
        precondition(local.begin(frames: 12, digest: digest) == nil)
        print("PASS decisions: order, mixed deadlines, focus, cancellation, restart, bounds and at most once")
    }
}
