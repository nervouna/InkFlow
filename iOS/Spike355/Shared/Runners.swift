import AVFoundation
import CoreMedia
import FluidAudio
import Foundation
import MLX
import MLXAudioSTT
import Speech

/// The measurements that run on saved clips (3 and 4). The keyboard and the app call the same code; only the
/// `process` field in each record tells them apart.
@MainActor
enum Runners {
    static var qwen: Qwen3ASRModel?
    static var senseVoice: SenseVoiceManager?
    static var qwenLoads = 0
    static var senseVoiceLoads = 0

    static func unload() {
        qwen = nil
        senseVoice = nil
        MLX.Memory.clearCache()
        Log.record("unload", [:])
    }

    // MARK: Measurement 3: Qwen3-ASR-0.6B 4-bit through MLX

    static func runQwen(status: @escaping (String) -> Void) async {
        let sampler = PeakSampler("qwen")
        var fields: [String: Any] = ["model": "mlx-community/Qwen3-ASR-0.6B-4bit", "limit_mb": Memory.limitMB,
                                     "baseline_mb": mb(Memory.snapshot().footprint)]
        do {
            if qwen == nil {
                MLX.Memory.cacheLimit = 32 * 1_048_576
                status("Qwen: loading…")
                Log.begin("qwen.load")
                let start = now()
                qwen = try await Qwen3ASRModel.fromModelDirectory(Spike.qwenDir)
                qwenLoads += 1
                fields["load_ms"] = ms(now() - start)
                fields["load_index_in_process"] = qwenLoads
                fields["after_load_mb"] = mb(Memory.snapshot().footprint)
                Log.end()
            } else {
                fields["load_ms"] = NSNull()
                fields["note"] = "model already loaded in this process"
            }
            guard let model = qwen else { return }
            for seconds in [5, 15] {
                status("Qwen: \(seconds) s clip…")
                let samples = try WAV.samples(Spike.clip(seconds))
                Log.begin("qwen.transcribe.\(seconds)s")
                let start = now()
                let output = await Task.detached { model.generate(audio: MLXArray(samples), maxTokens: 512) }.value
                fields["final_\(seconds)s_ms"] = ms(now() - start)
                fields["text_\(seconds)s"] = output.text
                fields["audio_\(seconds)s_s"] = round1(Double(samples.count) / Double(WAV.sampleRate))
                Log.end()
            }
            fields["mlx_peak_mb"] = mb(UInt64(MLX.Memory.peakMemory))
            fields["ok"] = true
        } catch {
            Log.end()
            fields["ok"] = false
            fields["error"] = String(describing: error)
        }
        fields["peak_mb"] = sampler.stop()
        fields["kernel_peak_mb"] = mb(Memory.snapshot().peak)
        Log.record("3-qwen", fields)
        status(summary("Qwen", fields))
    }

    // MARK: Measurement 3 fallback: SenseVoiceSmall int8 through Core ML (FluidAudio)

    static func runSenseVoice(status: @escaping (String) -> Void) async {
        let sampler = PeakSampler("sensevoice")
        var fields: [String: Any] = ["model": "FluidInference/sensevoice-small-coreml int8", "limit_mb": Memory.limitMB,
                                     "baseline_mb": mb(Memory.snapshot().footprint)]
        do {
            if senseVoice == nil {
                status("SenseVoice: loading…")
                Log.begin("sensevoice.load")
                let start = now()
                let models = try await Task.detached { try SenseVoiceModels.load(from: Spike.senseVoiceDir, precision: .int8) }.value
                senseVoice = SenseVoiceManager(models: models)
                senseVoiceLoads += 1
                fields["load_ms"] = ms(now() - start)
                fields["load_index_in_process"] = senseVoiceLoads
                fields["after_load_mb"] = mb(Memory.snapshot().footprint)
                Log.end()
            } else {
                fields["load_ms"] = NSNull()
                fields["note"] = "model already loaded in this process"
            }
            guard let manager = senseVoice else { return }
            for seconds in [5, 15] {
                status("SenseVoice: \(seconds) s clip…")
                let samples = try WAV.samples(Spike.clip(seconds))
                Log.begin("sensevoice.transcribe.\(seconds)s")
                let start = now()
                let text = try await manager.transcribe(audio: samples)
                fields["final_\(seconds)s_ms"] = ms(now() - start)
                fields["text_\(seconds)s"] = text
                Log.end()
            }
            fields["ok"] = true
        } catch {
            Log.end()
            fields["ok"] = false
            fields["error"] = String(describing: error)
        }
        fields["peak_mb"] = sampler.stop()
        fields["kernel_peak_mb"] = mb(Memory.snapshot().peak)
        Log.record("3-sensevoice", fields)
        status(summary("SenseVoice", fields))
    }

    // MARK: Measurement 4: MiMo-V2.5-ASR cloud final pass

    static func runCloud(status: @escaping (String) -> Void) async {
        guard let key = Secret.mimoKey, !key.isEmpty else {
            Log.record("4-cloud", ["ok": false, "error": "no MiMo key saved in the app"])
            return status("Cloud: save the MiMo key in the Spike355 app first")
        }
        var fields: [String: Any] = ["model": "mimo-v2.5-asr", "language": "auto", "stream": true]
        var ok = true
        for seconds in [5, 15] {
            status("Cloud: \(seconds) s clip on \(Net.shared.kind)…")
            do {
                let wav = try WAV.data(Spike.clip(seconds))
                let result = try await MiMo.transcribe(wav: wav, key: key)
                fields["first_token_\(seconds)s_ms"] = result.firstToken.map(ms) ?? NSNull()
                fields["final_\(seconds)s_ms"] = ms(result.final)
                fields["http_\(seconds)s"] = result.status
                fields["text_\(seconds)s"] = result.text
                if result.status != 200 { ok = false; fields["body_\(seconds)s"] = String(result.raw.prefix(2000)) }
            } catch {
                ok = false
                fields["error_\(seconds)s"] = String(describing: error)
            }
        }
        fields["ok"] = ok
        Log.record("4-cloud", fields)
        status(summary("Cloud", fields))
    }

    static func summary(_ name: String, _ fields: [String: Any]) -> String {
        if let error = fields["error"] { return "\(name) failed: \(error)" }
        let parts = ["load_ms", "final_5s_ms", "final_15s_ms", "peak_mb"].compactMap { key -> String? in
            guard let value = fields[key], !(value is NSNull) else { return nil }
            return "\(key)=\(value)"
        }
        let text = (fields["text_5s"] as? String).map { " «\($0.prefix(24))»" } ?? ""
        return "\(name): " + parts.joined(separator: " ") + text
    }
}

// MARK: - MiMo client

enum MiMo {
    struct Result { var status: Int; var firstToken: Double?; var final: Double; var text: String; var raw: String }

    /// Streams `chat/completions` with the clip as `input_audio`; times are measured from the request start.
    static func transcribe(wav: Data, key: String) async throws -> Result {
        var request = URLRequest(url: URL(string: "https://api.xiaomimimo.com/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60
        let body: [String: Any] = [
            "model": "mimo-v2.5-asr",
            "stream": true,
            "asr_options": ["language": "auto"],
            "messages": [["role": "user", "content": [[
                "type": "input_audio",
                "input_audio": ["data": "data:audio/wav;base64," + wav.base64EncodedString()],
            ]]]],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let start = now()
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        var text = "", raw = "", firstToken: Double?
        for try await line in bytes.lines {
            raw += line + "\n"
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
                  let choice = (json["choices"] as? [[String: Any]])?.first else { continue }
            let piece = ((choice["delta"] as? [String: Any])?["content"] as? String)
                ?? ((choice["message"] as? [String: Any])?["content"] as? String) ?? ""
            if !piece.isEmpty, firstToken == nil { firstToken = now() - start }
            text += piece
        }
        if text.isEmpty, let json = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
           let message = ((json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]) {
            text = message["content"] as? String ?? ""
        }
        return Result(status: status, firstToken: firstToken, final: now() - start, text: text, raw: raw)
    }
}

// MARK: - Measurement 2: Apple SpeechAnalyzer fed with live PCM

/// One live session: created on the mic tap, fed with every web-view buffer, finished on the second tap.
final class AppleLive: @unchecked Sendable {
    static let locale = Locale(identifier: "zh_CN")

    private let raw: AsyncStream<AVAudioPCMBuffer>
    private let rawContinuation: AsyncStream<AVAudioPCMBuffer>.Continuation
    private var prepareTask: Task<Void, Never>?
    private var analyzer: SpeechAnalyzer?
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private let sourceFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private let sampler = PeakSampler("apple")
    private var fields: [String: Any] = [:]
    private var tap: Double
    private var firstFed: Double?
    private var fedSeconds: Double = 0
    private var stopAt: Double?
    private var volatileCount = 0
    private var lags: [Double] = []
    private var finalText = ""
    private var resultsTask: Task<Void, Never>?
    private var pumpTask: Task<Void, Never>?
    private let lock = NSLock()
    var onText: ((String) -> Void)?

    init(tap: Double) {
        self.tap = tap
        (raw, rawContinuation) = AsyncStream<AVAudioPCMBuffer>.makeStream()
    }

    /// Starts building the analyzer; audio fed meanwhile is queued, not dropped.
    func start() { prepareTask = Task { await prepare() } }

    /// Builds the module and analyzer. Errors are recorded, never thrown, so capture still runs.
    private func prepare() async {
        let setupStart = now()
        do {
            let supported = await SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
            let installed = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }
            let wanted = Self.locale.identifier(.bcp47)
            fields["speech_transcriber_available"] = SpeechTranscriber.isAvailable
            fields["zh_supported_by_speech_transcriber"] = supported.contains(wanted)
            fields["zh_installed_for_speech_transcriber"] = installed.contains(wanted)
            let module: any SpeechModule
            let transcriberResults: AsyncThrowingStream<(String, Bool, CMTimeRange), Error>
            if supported.contains(wanted) {
                let transcriber = SpeechTranscriber(locale: Self.locale, transcriptionOptions: [],
                                                    reportingOptions: [.volatileResults, .fastResults],
                                                    attributeOptions: [.audioTimeRange])
                module = transcriber
                fields["module"] = "SpeechTranscriber"
                transcriberResults = Self.map(transcriber.results) { (String($0.text.characters), $0.isFinal, $0.range) }
            } else {
                let transcriber = DictationTranscriber(locale: Self.locale, preset: .progressiveLongDictation)
                module = transcriber
                fields["module"] = "DictationTranscriber"
                transcriberResults = Self.map(transcriber.results) { (String($0.text.characters), $0.isFinal, $0.range) }
            }
            fields["asset_status"] = String(describing: await AssetInventory.status(forModules: [module]))
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: sourceFormat)
            fields["analyzer_format"] = format.map { "\($0.sampleRate) Hz \($0.commonFormat.rawValue) ch\($0.channelCount)" } ?? "nil"
            targetFormat = format
            if let format, format != sourceFormat { converter = AVAudioConverter(from: sourceFormat, to: format) }
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            let analyzer = SpeechAnalyzer(modules: [module])
            try await analyzer.prepareToAnalyze(in: format)
            try await analyzer.start(inputSequence: stream)
            self.analyzer = analyzer
            let raw = self.raw
            pumpTask = Task { [weak self] in
                for await buffer in raw {
                    if let input = self?.convert(buffer) { continuation.yield(AnalyzerInput(buffer: input)) }
                }
                continuation.finish()
            }
            fields["setup_ms"] = ms(now() - setupStart)
            fields["tap_to_analyzer_ready_ms"] = ms(now() - tap)
            resultsTask = Task { [weak self] in
                do {
                    for try await (text, isFinal, range) in transcriberResults { self?.handle(text, isFinal, range) }
                } catch { self?.lock.withLock { self?.fields["results_error"] = String(describing: error) } }
            }
        } catch {
            fields["setup_error"] = String(describing: error)
            fields["setup_ms"] = ms(now() - setupStart)
        }
    }

    private static func map<S: AsyncSequence & Sendable>(_ sequence: S, _ transform: @escaping @Sendable (S.Element) -> (String, Bool, CMTimeRange))
        -> AsyncThrowingStream<(String, Bool, CMTimeRange), Error> where S.Element: Sendable {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await element in sequence { continuation.yield(transform(element)) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func handle(_ text: String, _ isFinal: Bool, _ range: CMTimeRange) {
        let at = now()
        lock.lock()
        if !isFinal {
            volatileCount += 1
            if volatileCount == 1, let firstFed {
                fields["first_volatile_after_first_audio_ms"] = ms(at - firstFed)
                fields["first_volatile_after_tap_ms"] = ms(at - tap)
            }
            let end = range.end.seconds
            if end.isFinite { lags.append(fedSeconds - end) }
        } else {
            finalText += text
            if let stopAt { fields["release_to_last_final_ms"] = ms(at - stopAt) }
        }
        lock.unlock()
        onText?(isFinal ? finalText : finalText + text)
    }

    /// Feeds one 16 kHz Int16 chunk from the web view.
    func feed(_ pcm: Data) {
        let frames = AVAudioFrameCount(pcm.count / 2)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frames) else { return }
        buffer.frameLength = frames
        pcm.withUnsafeBytes { raw in
            buffer.int16ChannelData![0].update(from: raw.bindMemory(to: Int16.self).baseAddress!, count: Int(frames))
        }
        lock.withLock {
            if firstFed == nil { firstFed = now() }
            fedSeconds += Double(frames) / 16_000
        }
        rawContinuation.yield(buffer)
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter, let targetFormat else { return buffer }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * targetFormat.sampleRate / 16_000) + 16
        guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? converted : nil
    }

    /// Ends input, waits for the final result and writes the record.
    func finish(captureFields: [String: Any]) async {
        lock.withLock { stopAt = now() }
        rawContinuation.finish()
        await prepareTask?.value
        await pumpTask?.value
        if let analyzer {
            do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch { fields["finish_error"] = String(describing: error) }
        }
        await resultsTask?.value
        lock.withLock {
        if let stopAt { fields["release_to_done_ms"] = ms(now() - stopAt) }
        fields["volatile_results"] = volatileCount
        let sorted = lags.sorted()
        if !sorted.isEmpty {
            fields["volatile_lag_median_ms"] = ms(sorted[sorted.count / 2])
            fields["volatile_lag_max_ms"] = ms(sorted.last!)
        }
        fields["audio_s"] = round1(fedSeconds)
        fields["final_text"] = finalText
        }
        fields["peak_mb"] = sampler.stop()
        fields["kernel_peak_mb"] = mb(Memory.snapshot().peak)
        fields["ok"] = fields["setup_error"] == nil && volatileCount > 0
        fields["capture"] = captureFields
        Log.record("2-apple", fields)
    }

    var summary: String {
        lock.withLock {
            if let error = fields["setup_error"] { return "Apple failed: \(error)" }
            let first = fields["first_volatile_after_first_audio_ms"].map { "\($0)" } ?? "–"
            return "Apple \(fields["module"] ?? ""): first volatile \(first) ms, \(volatileCount) volatile, peak \(fields["peak_mb"] ?? "–") MB"
        }
    }
}
