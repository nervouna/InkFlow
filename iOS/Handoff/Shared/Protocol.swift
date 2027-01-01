import Foundation

enum Route: String, Codable, CaseIterable, Sendable {
    case probe
    case apple
    case paired

    var title: String {
        switch self {
        case .probe: "传输"
        case .apple: "Apple"
        case .paired: "双路"
        }
    }
}

struct SentenceID: Hashable, Codable, Sendable {
    let session: UUID
    let number: Int
    let route: Route

    init(session: UUID, number: Int, route: Route = .probe) {
        self.session = session
        self.number = number
        self.route = route
    }
}

struct Request: Sendable {
    let id: SentenceID
    let pcm: Data
    let final: Bool
}

struct Reply: Codable, Equatable, Sendable {
    let id: SentenceID
    let frames: Int
    let digest: Data
    let received: Double
    let started: Double
    let finished: Double
    let inBackground: Bool
    let text: String?
}

enum Handoff {
    static let group = "group.io.damao.inkflow.handoff"
    static let sampleRate = 16_000
    static let chunkFrames = 1_600
    static let draftFrames = sampleRate * 8 + 4 * chunkFrames
    static let maxFrames = sampleRate * 20
    static let lifetime: Double = 45
    static let budget: Double = 0.300

    static var now: Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }

    static func container() throws -> URL {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        return url
    }
}
