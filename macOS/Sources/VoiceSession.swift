import Foundation
import InkFlowDomain

@MainActor
final class VoiceSession {
    struct Limits: Sendable {
        var silence: Duration = .seconds(30)
        var backstop: Duration = .seconds(1800)
        var tail: Duration = .seconds(10)
        var correctionWait: Duration = .seconds(20)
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
        let sequence: Int
    }
    typealias Correction = @MainActor (VoicePolishInput) async throws -> VoicePolishDecision
    typealias Sleep = @MainActor (Duration) async throws -> Void
    private let limits: Limits
    private let sleep: Sleep
    private let aliases: VoiceAliasSnapshot
    private let onAliasHit: (Int) -> Void
    private let correct: Correction?
    private let onPreview: (String) -> Void
    private let onCommit: (Commit) -> Void
    private let onRequestFinalize: (UUID) -> Void
    private let onFinish: (Outcome) -> Void
    private(set) var id: UUID?
    private(set) var committedCount = 0
    private var stopped = false
    private var recognitionEnded = false
    private var pending = ""
    private var threshold = 500
    private var deferrals = 0
    private var reportedHits = 0
    private var volatile = ""
    private var previous = ""
    private var previousRaw = ""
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
         correct: Correction? = nil,
         onPreview: @escaping (String) -> Void,
         onCommit: @escaping (Commit) -> Void,
         onRequestFinalize: @escaping (UUID) -> Void,
         onFinish: @escaping (Outcome) -> Void) {
        self.limits = limits
        self.sleep = sleep
        self.aliases = aliases
        self.onAliasHit = onAliasHit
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

    private var nextCorrection: Correction? { stopped && stopTimer == nil ? nil : correct }
    var hasPendingCorrection: Bool { !pending.isEmpty && nextCorrection != nil }

    func receiveVolatile(_ text: String, id token: UUID) {
        guard id == token, !recognitionEnded, volatile != text else { return }
        let preview = pending + text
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
        if correct != nil { onPreview(pending) }
        advance(id: token)
    }

    private func enqueue(_ text: String) {
        guard pending.utf16.count + text.utf16.count <= limits.textUTF16 else {
            return finish(.failed(.boundExceeded))
        }
        pending += text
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
            if !pending.isEmpty { onPreview(pending) }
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
        guard !pending.isEmpty else { return finish(.failed(.recognitionFailed)) }
        stopped = true
        recognitionEnded = true
        volatile = ""
        flush(id: token)
    }

    func cancel(id token: UUID) {
        guard id == token else { return }
        finish(.cancelled)
    }

    private func advance(id token: UUID) {
        guard id == token, !delivering, worker == nil else { return }
        guard !pending.isEmpty else {
            if recognitionEnded { finish(.completed(usedRawFallback: rawFallback)) }
            return
        }
        guard let correct = nextCorrection else {
            commit(pending, corrected: nil, id: token)
            advance(id: token)
            return
        }
        let mode: VoicePolishInput.Mode
        if recognitionEnded {
            mode = committedCount == 0 ? .whole : .tail
        } else {
            guard !stopped, pending.count >= threshold else { return }
            mode = .background
        }
        let batch = VoicePolishBatch(pending: pending, threshold: threshold, mode: mode,
                                     aliases: aliases, left: previous, leftRaw: previousRaw)
        correctionTimer = timer(after: limits.correctionWait, id: token) { session in
            session.worker?.cancel()
            session.complete(nil, batch: batch, id: token)
        }
        worker = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let decision: VoicePolishDecision?
            do { decision = try await correct(batch.input) }
            catch VoiceCorrectionClient.Failure.invalidResponse { decision = .wait }
            catch { decision = nil }
            guard !Task.isCancelled else { return }
            self?.complete(decision, batch: batch, id: token)
        }
        reportHits(batch.segment.aliases.hitCount)
    }

    private func complete(_ decision: VoicePolishDecision?, batch: VoicePolishBatch, id token: UUID) {
        guard id == token else { return }
        worker = nil
        correctionTimer?.cancel()
        if let decision, let prefix = batch.prefix(for: decision), prefix.text.utf16.count <= limits.textUTF16 {
            commit(prefix.raw, corrected: prefix.text, id: token)
        } else if decision != nil && batch.input.mode == .background && (stopped || deferrals < 2) {
            deferrals += 1
            threshold = batch.pendingCount + 40
        } else {
            commit(pending, corrected: nil, id: token)
        }
        advance(id: token)
    }

    private func reportHits(_ count: Int) {
        let newHits = count - reportedHits
        guard newHits > 0 else { return }
        reportedHits = count
        onAliasHit(newHits)
    }

    private func commit(_ raw: String, corrected: String?, id token: UUID) {
        var result = VoiceAliasRewriter.result(raw, snapshot: aliases)
        if result.text.utf16.count > limits.textUTF16 {
            result = VoiceAliasRewriter.result(raw, snapshot: .unknown())
        }
        let segment = Segment(raw: raw, aliases: result)
        let text = corrected ?? result.text
        delivering = true
        defer { delivering = false }
        reportHits(result.hitCount)
        guard id == token else { return }
        reportedHits -= result.hitCount
        pending.removeFirst(raw.count)
        threshold = 100
        deferrals = 0
        if correct != nil && corrected == nil { rawFallback = true }
        previous = String(text.suffix(120))
        previousRaw = String(raw.suffix(120))
        committedCount += 1
        onCommit(.init(segment: segment, text: text, sequence: committedCount))
        guard id == token else { return }
        let preview = pending + volatile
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
        pending = ""
        threshold = 500
        deferrals = 0
        reportedHits = 0
        previous = ""
        previousRaw = ""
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
