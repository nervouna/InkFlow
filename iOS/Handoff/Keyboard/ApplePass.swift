import AVFoundation
import Speech

enum ApplePass {
    enum Failure: Error { case unavailable, invalidAudio, empty }

    static func recognize(
        _ chunks: AsyncStream<Data>,
        partial: @escaping @Sendable (String) async -> Void
    ) async throws -> String {
        try Task.checkCancellation()
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh_CN")) else {
            throw Failure.unavailable
        }
        let module = SpeechTranscriber(
            locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: []
        )
        guard await SpeechTranscriber.installedLocales.contains(locale),
              let format = await module.availableCompatibleAudioFormats.first(where: {
                  $0.sampleRate == Double(Handoff.sampleRate) && $0.channelCount == 1
                      && $0.commonFormat == .pcmFormatInt16
              }) else {
            throw Failure.unavailable
        }

        let analyzer = SpeechAnalyzer(modules: [module])
        let input = chunks.map { try makeInput($0, format: format) }
        return try await withTaskCancellationHandler {
            async let transcript = collect(module, partial: partial)
            do {
                guard let end = try await analyzer.analyzeSequence(input) else { throw Failure.empty }
                try Task.checkCancellation()
                try await analyzer.finalizeAndFinish(through: end)
                let text = try await transcript
                try Task.checkCancellation()
                return text
            } catch {
                await analyzer.cancelAndFinishNow()
                try Task.checkCancellation()
                throw error
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    private static func makeInput(_ data: Data, format: AVAudioFormat) throws -> AnalyzerInput {
        guard !data.isEmpty, data.count.isMultiple(of: 2), data.count <= Handoff.chunkFrames * 2 else {
            throw Failure.invalidAudio
        }
        let count = AVAudioFrameCount(data.count / 2)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let samples = buffer.int16ChannelData else { throw Failure.invalidAudio }
        buffer.frameLength = count
        data.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples[0], count: data.count))
        return AnalyzerInput(buffer: buffer)
    }

    private static func collect(
        _ module: SpeechTranscriber,
        partial: @Sendable (String) async -> Void
    ) async throws -> String {
        var final = ""
        var drafts: [(CMTimeRange, String)] = []
        for try await result in module.results {
            try Task.checkCancellation()
            let range = result.range
            let text = String(result.text.characters)
            if result.isFinal {
                drafts.removeAll { $0.0.start < range.end }
                final += text
            } else {
                drafts.removeAll { $0.0.start == range.start || !$0.0.intersection(range).isEmpty }
                drafts.append((range, text))
                drafts.sort { $0.0.start < $1.0.start }
                await partial(final + drafts.map(\.1).joined())
            }
        }
        guard !final.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.empty }
        return final
    }
}
