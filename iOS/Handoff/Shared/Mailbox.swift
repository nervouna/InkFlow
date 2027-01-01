import CryptoKit
import Darwin
import Foundation

struct Mailbox: Sendable {
    enum Failure: Error {
        case busy, invalid, full
    }

    private struct Chunk: Codable, Equatable {
        let bytes: Int
        let digest: Data
    }

    private struct Envelope: Codable, Equatable {
        let id: SentenceID
        let created: Date
        let format: String
        var chunks: [Chunk] = []
        var frames = 0
        var sent: Double?
        var reply: Reply?
    }

    private struct Session: Codable, Equatable {
        let updated: Date
        let highest: Int
    }

    private struct Index: Codable, Equatable {
        var sessions: [UUID: Session] = [:]
        var envelopes: [Envelope] = []

        func position(_ id: SentenceID) throws -> Int {
            guard let index = envelopes.firstIndex(where: { $0.id == id }) else { throw Failure.invalid }
            return index
        }
    }

    private static let format = "pcm-s16le-\(Handoff.sampleRate)-mono"
    private static let limit = 256 * 1024
    private let directory: URL
    private let clock: @Sendable () -> Date

    init(root: URL, clock: @escaping @Sendable () -> Date = Date.init) {
        directory = root.appendingPathComponent("Mailbox", isDirectory: true)
        self.clock = clock
    }

    func begin(_ id: SentenceID) throws {
        try coordinate { state, now in
            guard id.number > (state.sessions[id.session]?.highest ?? -1) else { throw Failure.invalid }
            guard state.envelopes.count < 4,
                  state.sessions[id.session] != nil || state.sessions.count < 256 else { throw Failure.full }
            try Data().write(to: audio(id), options: .completeFileProtection)
            state.sessions[id.session] = Session(updated: now, highest: id.number)
            state.envelopes.append(Envelope(id: id, created: now, format: Self.format))
        }
    }

    func append(_ pcm: Data, index: Int, to id: SentenceID) throws {
        try coordinate { state, _ in
            let position = try state.position(id)
            let envelope = state.envelopes[position]
            guard envelope.sent == nil, index == envelope.chunks.count,
                  index < Handoff.maxFrames / Handoff.chunkFrames,
                  (1...Handoff.chunkFrames * 2).contains(pcm.count), pcm.count.isMultiple(of: 2),
                  (0...Handoff.maxFrames - pcm.count / 2).contains(envelope.frames) else { throw Failure.invalid }
            let file = try FileHandle(forWritingTo: audio(id))
            defer { try? file.close() }
            guard try file.seekToEnd() == envelope.frames * 2 else { throw Failure.invalid }
            try file.write(contentsOf: pcm)
            let chunk = Chunk(bytes: pcm.count, digest: Data(SHA256.hash(data: pcm)))
            state.envelopes[position].chunks.append(chunk)
            state.envelopes[position].frames += pcm.count / 2
        }
    }

    func finish(_ id: SentenceID, frames: Int, sent: Double) throws {
        try coordinate { state, _ in
            let position = try state.position(id)
            let envelope = state.envelopes[position]
            guard envelope.sent == nil, frames > 0, frames == envelope.frames,
                  sent >= 0, sent <= Handoff.now else { throw Failure.invalid }
            state.envelopes[position].sent = sent
        }
    }

    func pending(includeDrafts: Bool = false) throws -> [Request] {
        try coordinate { state, _ in
            var requests: [Request] = []
            for envelope in state.envelopes where envelope.reply == nil {
                let final = envelope.sent != nil
                let draft = includeDrafts && envelope.id.route == .paired && envelope.frames >= Handoff.draftFrames
                guard final || draft else { continue }
                guard let pcm = try? readAudio(envelope) else {
                    state.envelopes.removeAll { $0.id == envelope.id }
                    continue
                }
                requests.append(Request(id: envelope.id, pcm: pcm, final: final))
            }
            return requests
        }
    }

    func publish(_ reply: Reply) throws {
        try coordinate { state, _ in
            let position = try state.position(reply.id)
            let envelope = state.envelopes[position]
            guard let sent = envelope.sent, envelope.reply == nil, reply.frames == envelope.frames,
                  sent <= reply.received, reply.received <= reply.started,
                  reply.started <= reply.finished, reply.finished <= Handoff.now else { throw Failure.invalid }
            if let text = reply.text {
                guard (1...4096).contains(text.utf8.count) else { throw Failure.invalid }
            } else if reply.id.route != .paired {
                throw Failure.invalid
            }
            let pcm = try readAudio(envelope)
            guard Data(SHA256.hash(data: pcm)) == reply.digest else { throw Failure.invalid }
            state.envelopes[position].reply = reply
        }
    }

    func reply(for id: SentenceID) throws -> Reply? {
        try coordinate { state, _ in
            state.envelopes.first { $0.id == id && $0.reply?.id == id }?.reply
        }
    }

    func acknowledge(_ id: SentenceID) throws {
        try coordinate { state, _ in
            state.envelopes.removeAll { $0.id == id }
        }
    }

    func cancel(_ session: UUID) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let marker = directory.appendingPathComponent(session.uuidString + ".stop")
        try Data().write(to: marker, options: .completeFileProtection)
        do {
            try sweep()
        } catch Failure.busy {
            return
        }
    }

    func sweep() throws {
        try coordinate { state, _ in
            state.envelopes.removeAll { item in
                guard item.reply == nil else { return false }
                let url = audio(item.id)
                let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                return !(0...Handoff.maxFrames).contains(item.frames) || size != item.frames * 2
            }
        }
    }

    private func audio(_ id: SentenceID) -> URL {
        directory.appendingPathComponent("\(id.session)-\(id.number).pcm")
    }

    private func readAudio(_ envelope: Envelope) throws -> Data {
        let file = try FileHandle(forReadingFrom: audio(envelope.id))
        defer { try? file.close() }
        guard envelope.format == Self.format, (1...Handoff.maxFrames).contains(envelope.frames),
              let pcm = try file.read(upToCount: Handoff.maxFrames * 2 + 1),
              pcm.count == envelope.frames * 2 else { throw Failure.invalid }
        var offset = 0
        for chunk in envelope.chunks {
            guard (1...Handoff.chunkFrames * 2).contains(chunk.bytes),
                  offset + chunk.bytes <= pcm.count else { throw Failure.invalid }
            let end = offset + chunk.bytes
            guard Data(SHA256.hash(data: pcm[offset..<end])) == chunk.digest else { throw Failure.invalid }
            offset = end
        }
        guard offset == pcm.count else { throw Failure.invalid }
        return pcm
    }

    private func coordinate<T>(_ operation: (inout Index, Date) throws -> T) throws -> T {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.busy }
        defer { close(fd) }
        let deadline = Handoff.now + 0.05
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK, Handoff.now < deadline else { throw Failure.busy }
            usleep(1_000)
        }
        let index = directory.appendingPathComponent("Index")
        let previous = try load(index)
        var state = previous
        let now = clock()
        let earliest = now.addingTimeInterval(-Handoff.lifetime)
        state.sessions = state.sessions.filter { $0.value.updated > earliest && $0.value.updated <= now }
        state.envelopes.removeAll { $0.created <= earliest || $0.created > now }
        let entries = try files.contentsOfDirectory(atPath: directory.path)
        for name in entries where name.hasSuffix(".stop") {
            guard let session = UUID(uuidString: String(name.dropLast(5))) else { continue }
            state.envelopes.removeAll { $0.id.session == session }
            if state.sessions[session] != nil || state.sessions.count < 256 {
                state.sessions[session] = Session(updated: now, highest: .max)
            }
        }
        let result = Result { try operation(&state, now) }
        if previous != state {
            let encoded = try PropertyListEncoder().encode(state)
            let sealed = Data(SHA256.hash(data: encoded)) + encoded
            guard sealed.count <= Self.limit else { throw Failure.full }
            try sealed.write(to: index, options: [.atomic, .completeFileProtection])
        }
        let keep = Set(state.envelopes.filter { $0.reply == nil }.map { audio($0.id).lastPathComponent })
        for name in entries {
            if name == index.lastPathComponent || keep.contains(name) { continue }
            try files.removeItem(at: directory.appendingPathComponent(name))
        }
        return try result.get()
    }

    private func load(_ index: URL) throws -> Index {
        let files = FileManager.default
        if files.fileExists(atPath: index.path) {
            let file = try FileHandle(forReadingFrom: index)
            defer { try? file.close() }
            let sealed = try file.read(upToCount: Self.limit + 1) ?? Data()
            let data = sealed.dropFirst(SHA256.Digest.byteCount)
            if sealed.count <= Self.limit, sealed.prefix(SHA256.Digest.byteCount) == Data(SHA256.hash(data: data)),
               let state = try? PropertyListDecoder().decode(Index.self, from: data) {
                return state
            }
            try files.removeItem(at: index)
        }
        var root = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        return Index()
    }
}
