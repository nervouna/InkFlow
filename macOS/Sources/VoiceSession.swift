import Foundation
import InkFlowDomain

@MainActor
final class VoiceSession {
    struct Limits: Sendable {
        var silence: Duration = .seconds(30)
        var backstop: Duration = .seconds(1800)
        var tail: Duration = .seconds(10)
        var correctionWait: Duration = .seconds(20)
        var segments = 512
        var textUTF16 = 16_000
    }
    enum Failure: Equatable { case boundExceeded, recognitionFailed, finalizationTimedOut }
    enum Outcome: Equatable {
        case completed(usedRawFallback: Bool)
        case cancelled
        case failed(Failure)
    }
    struct Segment {
        let raw: String
        let aliases: VoiceAliasRewriter.Result
    }
    struct Commit {
        let segment: Segment
        let text: String
        let usedVoiceTerms: Bool
        let sequence: Int
    }
    typealias Correction = @MainActor (String, String?) async throws -> String
    typealias Sleep = @MainActor (Duration) async throws -> Void
    private let limits: Limits
    private let sleep: Sleep
    private let aliases: VoiceAliasSnapshot
    private let onAliasHit: (Int) -> Void
    private let terms: VoiceTerms
    private let correct: Correction?
    private let onPreview: (String) -> Void
    private let onCommit: (Commit) -> Void
    private let onRequestFinalize: (UUID) -> Void
    private let onFinish: (Outcome) -> Void
    private(set) var id: UUID?
    private(set) var committedCount = 0
    private var stopped = false
    private var recognitionEnded = false
    private var pending: [Segment] = []
    private var volatile = ""
    private var previous: String?
    private var rawFallback = false
    private var delivering = false
    private var worker: Task<Void, Never>?
    private var silenceTimer: Task<Void, Never>?
    private var backstopTimer: Task<Void, Never>?
    private var tailTimer: Task<Void, Never>?
    private var correctionTimer: Task<Void, Never>?
    private var stopTimer: Task<Void, Never>?

    init(limits: Limits = .init(), sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
         aliases: VoiceAliasSnapshot = .unknown(), onAliasHit: @escaping (Int) -> Void = { _ in },
         terms: VoiceTerms = VoiceTerms(),
         correct: Correction? = nil,
         onPreview: @escaping (String) -> Void,
         onCommit: @escaping (Commit) -> Void,
         onRequestFinalize: @escaping (UUID) -> Void,
         onFinish: @escaping (Outcome) -> Void) {
        self.limits = limits
        self.sleep = sleep
        self.aliases = aliases
        self.onAliasHit = onAliasHit
        self.terms = terms
        self.correct = correct
        self.onPreview = onPreview
        self.onCommit = onCommit
        self.onRequestFinalize = onRequestFinalize
        self.onFinish = onFinish
    }

    @discardableResult func start(continuous: Bool = false) -> UUID {
        if let id { cancel(id: id) }
        if let id { return id }
        let token = UUID()
        id = token
        stopped = false
        recognitionEnded = false
        rawFallback = false
        committedCount = 0
        if continuous {
            backstopTimer = timer(after: limits.backstop, id: token) { $0.stop(id: token) }
            resetSilence(id: token)
        }
        return token
    }

    private func resetSilence(id token: UUID) {
        guard !stopped, backstopTimer != nil else { return }
        silenceTimer?.cancel()
        silenceTimer = timer(after: limits.silence, id: token) { $0.stop(id: token) }
    }

    private var pendingText: String { pending.map(\.raw).joined() }
    private var nextCorrection: Correction? { stopped && stopTimer == nil ? nil : correct }
    var hasPendingCorrection: Bool { !pending.isEmpty && nextCorrection != nil }

    func receiveVolatile(_ text: String, id token: UUID) {
        guard id == token, !recognitionEnded, volatile != text else { return }
        let preview = pendingText + text
        guard preview.utf16.count <= limits.textUTF16 else { return finish(.failed(.boundExceeded)) }
        if !text.isEmpty { resetSilence(id: token) }
        volatile = text
        onPreview(preview)
    }

    func receiveFinal(_ text: String, id token: UUID) {
        guard id == token, !recognitionEnded, !text.isEmpty else { return }
        volatile = ""
        resetSilence(id: token)
        enqueue(text)
        guard id == token else { return }
        if correct != nil { onPreview(pendingText) }
        advance(id: token)
    }

    private func enqueue(_ text: String) {
        guard pending.count < limits.segments, pendingText.utf16.count + text.utf16.count <= limits.textUTF16 else {
            return finish(.failed(.boundExceeded))
        }
        let result = VoiceAliasRewriter.result(text, snapshot: aliases)
        guard result.text.utf16.count <= limits.textUTF16 else { return finish(.failed(.boundExceeded)) }
        pending.append(.init(raw: text, aliases: result))
        if result.hitCount > 0 { onAliasHit(result.hitCount) }
    }

    func stop(id token: UUID) {
        guard id == token, !stopped else { return }
        stopped = true
        silenceTimer?.cancel()
        backstopTimer?.cancel()
        tailTimer = timer(after: limits.tail, id: token) { $0.tailExpired(id: token) }
        if correct != nil {
            stopTimer = timer(after: limits.correctionWait, id: token) { $0.flush(id: token) }
        }
        onRequestFinalize(token)
    }

    func finalized(id token: UUID) {
        guard id == token, stopped, !recognitionEnded else { return }
        recognitionEnded = true
        tailTimer?.cancel()
        if !volatile.isEmpty {
            volatile = ""
            if !pending.isEmpty { onPreview(pendingText) }
        }
        advance(id: token)
    }

    private func tailExpired(id token: UUID) {
        guard !recognitionEnded else { return }
        recognitionEnded = true
        if !volatile.isEmpty {
            enqueue(volatile)
            volatile = ""
        }
        guard id == token else { return }
        if pending.isEmpty && committedCount == 0 { return finish(.failed(.finalizationTimedOut)) }
        flush(id: token)
    }

    private func flush(id token: UUID) {
        stopTimer?.cancel()
        stopTimer = nil
        worker?.cancel()
        worker = nil
        correctionTimer?.cancel()
        advance(id: token)
    }

    func recognitionFailed(id token: UUID) {
        guard id == token, !recognitionEnded else { return }
        finish(.failed(.recognitionFailed))
    }

    func cancel(id token: UUID) {
        guard id == token else { return }
        finish(.cancelled)
    }

    private func advance(id token: UUID) {
        guard id == token, !delivering, worker == nil else { return }
        while let segment = pending.first {
            if let correct = nextCorrection {
                let context = previous
                correctionTimer = timer(after: limits.correctionWait, id: token) { session in
                    session.worker?.cancel()
                    session.complete(nil, id: token)
                }
                worker = Task { [weak self] in
                    guard !Task.isCancelled else { return }
                    let text = try? await correct(segment.aliases.text, context)
                    guard !Task.isCancelled else { return }
                    self?.complete(text, id: token)
                }
                return
            }
            commit(nil)
            guard id == token else { return }
        }
        if recognitionEnded { finish(.completed(usedRawFallback: rawFallback)) }
    }

    private func complete(_ text: String?, id token: UUID) {
        guard id == token, let segment = pending.first else { return }
        worker = nil
        correctionTimer?.cancel()
        let valid = text.flatMap { result -> String? in
            guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  result.utf16.count <= limits.textUTF16,
                  !Self.echoesPrevious(result, previous: previous, current: segment.aliases.text) else { return nil }
            return result
        }
        commit(valid)
        advance(id: token)
    }

    private static func echoesPrevious(_ result: String, previous: String?, current: String) -> Bool {
        guard let previous else { return false }
        func words(_ text: String) -> String { text.filter { $0.isLetter || $0.isNumber }.lowercased() }
        let prefix = words(previous)
        return !prefix.isEmpty && words(result).hasPrefix(prefix) && !words(current).hasPrefix(prefix)
    }

    private func commit(_ corrected: String?) {
        let segment = pending.removeFirst()
        if correct != nil && corrected == nil { rawFallback = true }
        previous = segment.raw
        committedCount += 1
        delivering = true
        let final = corrected ?? segment.aliases.text
        let expanded = terms.expand(final, limit: limits.textUTF16)
        onCommit(.init(segment: segment, text: expanded ?? final, usedVoiceTerms: expanded != nil,
                       sequence: committedCount))
        delivering = false
        let preview = pendingText + volatile
        if !preview.isEmpty { onPreview(preview) }
    }

    private func finish(_ outcome: Outcome) {
        guard id != nil else { return }
        id = nil
        worker?.cancel()
        worker = nil
        silenceTimer?.cancel()
        backstopTimer?.cancel()
        backstopTimer = nil
        tailTimer?.cancel()
        correctionTimer?.cancel()
        stopTimer?.cancel()
        pending = []
        previous = nil
        volatile = ""
        onFinish(outcome)
    }

    private func timer(after delay: Duration, id token: UUID,
                       action: @escaping @MainActor (VoiceSession) -> Void) -> Task<Void, Never> {
        Task { [weak self, sleep] in
            do { try await sleep(delay) } catch { return }
            guard let self, self.id == token, !Task.isCancelled else { return }
            action(self)
        }
    }
}
