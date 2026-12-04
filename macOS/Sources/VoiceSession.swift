import Foundation

@MainActor
final class VoiceSession {
    struct Limits: Sendable {
        var recording: Duration = .seconds(120)
        var tail: Duration = .seconds(10)
        var correctionWait: Duration = .seconds(20)
        var segments = 512
        var textUTF16 = 16_000
    }
    enum Failure: Equatable { case boundExceeded, recognitionFailed, finalizationTimedOut }
    enum Outcome: Equatable {
        case completed(rawFinal: String, insertedFinal: String, usedRawFallback: Bool)
        case cancelled
        case failed(Failure)
    }
    typealias Correction = @MainActor (String) async throws -> String
    private let limits: Limits
    private let applyAliases: (String) -> String
    private let correct: Correction?
    private let onPreview: (String) -> Void
    private let onRequestFinalize: (UUID) -> Void
    private let onFinish: (Outcome) -> Void
    private(set) var id: UUID?
    private var stopped = false
    private var finalTranscript: String?
    private var aliasedTranscript: String?
    private var segments: [String] = []
    private var shownTranscript: String?
    private var corrected: String?
    private var rawFallback = false
    private var worker: Task<Void, Never>?
    private var recordingTimer: Task<Void, Never>?
    private var tailTimer: Task<Void, Never>?
    private var correctionTimer: Task<Void, Never>?

    init(limits: Limits = .init(), applyAliases: @escaping (String) -> String = { $0 },
         correct: Correction? = nil,
         onPreview: @escaping (String) -> Void,
         onRequestFinalize: @escaping (UUID) -> Void,
         onFinish: @escaping (Outcome) -> Void) {
        self.limits = limits; self.applyAliases = applyAliases; self.correct = correct
        self.onPreview = onPreview; self.onRequestFinalize = onRequestFinalize; self.onFinish = onFinish
    }

    @discardableResult func start() -> UUID {
        if let id { cancel(id: id) }
        if let id { return id }
        let token = UUID()
        id = token; stopped = false; finalTranscript = nil; aliasedTranscript = nil
        segments = []; corrected = nil; rawFallback = false
        shownTranscript = nil
        recordingTimer = timer(after: limits.recording, id: token) { session in
            session.stop(id: token)
        }
        return token
    }

    func receiveVolatile(_ text: String, id token: UUID) {
        guard id == token, finalTranscript == nil else { return }
        let preview = segments.joined() + text
        guard preview.utf16.count <= limits.textUTF16 else { finish(.failed(.boundExceeded)); return }
        shownTranscript = preview
        onPreview(preview)
    }

    func receiveFinal(_ text: String, id token: UUID) {
        guard id == token, finalTranscript == nil, !text.isEmpty else { return }
        guard segments.count < limits.segments,
              segments.joined().utf16.count + text.utf16.count <= limits.textUTF16 else {
            finish(.failed(.boundExceeded)); return
        }
        segments.append(text)
        shownTranscript = segments.joined()
        onPreview(segments.joined())
    }

    func stop(id token: UUID) {
        guard id == token, !stopped else { return }
        stopped = true
        recordingTimer?.cancel(); recordingTimer = nil
        tailTimer = timer(after: limits.tail, id: token) { session in session.tailExpired(id: token) }
        if correct != nil {
            correctionTimer = timer(after: limits.correctionWait, id: token) { session in
                session.useRawFallback()
                session.completeIfReady()
            }
        }
        onRequestFinalize(token)
    }

    func finalized(transcript: String, id token: UUID) {
        guard id == token, stopped, finalTranscript == nil else { return }
        guard transcript.utf16.count <= limits.textUTF16 else { finish(.failed(.boundExceeded)); return }
        finalTranscript = transcript
        let aliased = applyAliases(transcript)
        guard aliased.utf16.count <= limits.textUTF16 else { finish(.failed(.boundExceeded)); return }
        aliasedTranscript = aliased
        tailTimer?.cancel(); tailTimer = nil
        launchWorker(aliased, id: token)
        completeIfReady()
    }

    private func tailExpired(id token: UUID) {
        guard id == token else { return }
        guard let shown = shownTranscript, !shown.isEmpty else {
            finish(.failed(.finalizationTimedOut))
            return
        }
        useRawFallback()
        finalized(transcript: shown, id: token)
    }

    func recognitionFailed(id token: UUID) {
        guard id == token else { return }
        finish(.failed(.recognitionFailed))
    }

    func cancel(id token: UUID) {
        guard id == token else { return }
        finish(.cancelled)
    }

    private func launchWorker(_ transcript: String, id token: UUID) {
        guard id == token, worker == nil, !transcript.isEmpty, !rawFallback, let correct else { return }
        worker = Task { [weak self] in
            guard let self else { return }
            do {
                let text = try await correct(transcript)
                try Task.checkCancellation()
                guard self.id == token, !self.rawFallback else { return }
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      text.utf16.count <= self.limits.textUTF16 else {
                    self.useRawFallback()
                    self.completeIfReady()
                    return
                }
                self.corrected = text
            } catch {
                guard self.id == token, !Task.isCancelled else { return }
                self.useRawFallback()
                self.completeIfReady()
                return
            }
            guard self.id == token else { return }
            self.worker = nil
            self.completeIfReady()
        }
    }

    private func useRawFallback() {
        rawFallback = true
        worker?.cancel(); worker = nil
        corrected = nil
    }

    private func completeIfReady() {
        guard stopped, let transcript = finalTranscript, let aliased = aliasedTranscript else { return }
        if correct == nil || transcript.isEmpty || rawFallback {
            finish(.completed(rawFinal: transcript, insertedFinal: aliased,
                              usedRawFallback: correct != nil && rawFallback))
        } else if let corrected {
            finish(.completed(rawFinal: transcript, insertedFinal: corrected, usedRawFallback: false))
        }
    }

    private func finish(_ outcome: Outcome) {
        guard id != nil else { return }
        id = nil
        worker?.cancel(); worker = nil
        recordingTimer?.cancel(); recordingTimer = nil
        tailTimer?.cancel(); tailTimer = nil
        correctionTimer?.cancel(); correctionTimer = nil
        segments = []; corrected = nil; finalTranscript = nil; aliasedTranscript = nil
        shownTranscript = nil
        onFinish(outcome)
    }

    private func timer(after delay: Duration, id token: UUID,
                       action: @escaping @MainActor (VoiceSession) -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.id == token, !Task.isCancelled else { return }
            action(self)
        }
    }
}
