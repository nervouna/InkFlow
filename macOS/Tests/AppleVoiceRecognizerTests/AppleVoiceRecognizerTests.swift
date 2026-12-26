@testable import InkFlowRime
import AVFoundation
import CoreMedia
import Foundation
import Speech
@testable import InkFlowCore

@MainActor
private final class PreparationService: VoiceRecognitionServing {
    var isReady = false
    var requests: [Bool] = []
    var fail = false
    var duringPreparation: (() async -> Void)?
    func prepare(requestPermission: Bool) async throws {
        requests.append(requestPermission)
        await duringPreparation?()
        if fail { throw VoiceRecognitionError.unavailable }
        isReady = true
    }
    func start(id: UUID, snapshot: VoiceLexiconSnapshot, callbacks: AppleVoiceRecognizer.Callbacks) {
        preconditionFailure("Preparation must not start recording")
    }
    func stop(id: UUID) {}
    func cancel() {}
}

@main
struct AppleVoiceRecognizerTests {
    @MainActor static func fixtureLifecycle() async {
        var previews: [String] = [], finals: [String] = [], finalized = 0
        let callbacks = AppleVoiceRecognizer.Callbacks(onFinal: { finals.append($0) },
            onVolatile: { previews.append($0) }, onFinalized: { finalized += 1 },
            onFailure: { preconditionFailure("Fixture cannot fail recognition") })
        let final = VoiceRecognitionFixture(mode: .final)
        let id = UUID()
        final.start(id: id, snapshot: .unknown(), callbacks: callbacks)
        final.stop(id: id); final.stop(id: id)
        precondition(previews.isEmpty && finals == ["语音测试"] && finalized == 1,
                     "Final fixture commits exactly once without a preview")
        finals = []
        finalized = 0
        var sleeps: [Duration] = []
        let preview = VoiceRecognitionFixture(mode: .preview, sleep: {
            sleeps.append($0); await Task.yield()
        })
        preview.start(id: id, snapshot: .unknown(), callbacks: callbacks)
        for _ in 0..<30 { await Task.yield() }
        precondition(previews == ["语音测", "语音测试"] && sleeps == [.seconds(1), .seconds(1)])
        preview.stop(id: id); preview.stop(id: id)
        precondition(finals == ["语音测试"] && finalized == 1)
        previews = []
        finals = []
        finalized = 0
        preview.start(id: UUID(), snapshot: .unknown(), callbacks: callbacks)
        preview.cancel()
        for _ in 0..<30 { await Task.yield() }
        precondition(previews.isEmpty && finals.isEmpty && finalized == 0, "Cancellation suppresses late callbacks")
        let reentrant = AppleVoiceRecognizer.Callbacks(onFinal: { _ in preview.cancel() },
            onVolatile: { _ in }, onFinalized: { preconditionFailure("Cancelled finalization arrived") },
            onFailure: {})
        preview.start(id: id, snapshot: .unknown(), callbacks: reentrant)
        preview.stop(id: id)
    }

    @MainActor static func automaticPreparation() async {
        var prompts = 0
        for status: AVAuthorizationStatus in [.notDetermined, .denied, .restricted, .authorized] {
            let allowed = await AppleVoiceRecognizer.microphoneAllowed(requestPermission: false,
                status: { status }, request: { prompts += 1; return true })
            precondition(allowed == (status == .authorized) && prompts == 0)
        }
        let allowed = await AppleVoiceRecognizer.microphoneAllowed(requestPermission: true,
            status: { .notDetermined }, request: { prompts += 1; return true })
        precondition(allowed && prompts == 1)

        let service = PreparationService()
        let model = VoicePreparation(service: service)
        precondition(model.action == .authorize)
        precondition(service.requests.isEmpty, "Constructing settings preparation remains inert")
        for status: AVAuthorizationStatus in [.notDetermined, .denied, .restricted] {
            await model.prepareIfAuthorized(status: { status })
            precondition(model.action == (status == .notDetermined ? .authorize : .openSettings))
        }
        precondition(service.requests.isEmpty && !model.preparing)
        service.duringPreparation = { precondition(model.preparing && model.action == nil); await model.prepare() }
        await model.prepareIfAuthorized(status: { .authorized })
        precondition(service.requests == [false] && service.isReady && !model.preparing,
                     "Automatic and explicit preparation share the in-flight guard")
        await model.prepareIfAuthorized(status: { .authorized })
        precondition(model.action == nil)
        precondition(service.requests == [false], "Ready resources are not prepared twice")
        service.duringPreparation = nil

        let retry = PreparationService()
        let retryModel = VoicePreparation(service: retry)
        retry.fail = true
        await retryModel.prepareIfAuthorized(status: { .authorized })
        precondition(!retry.isReady && !retryModel.preparing)
        precondition(retryModel.action == .retry)
        await retryModel.prepareIfAuthorized(status: { .authorized })
        precondition(retry.requests == [false], "Failed preparation waits for explicit retry")
        retry.fail = false
        await retryModel.prepare()
        precondition(retry.requests == [false, true] && retry.isReady, "Failure retains the explicit retry route")
    }

    static func range(_ start: Int64, _ duration: Int64 = 1) -> CMTimeRange {
        CMTimeRange(start: CMTime(value: start, timescale: 1), duration: CMTime(value: duration, timescale: 1))
    }
    static func analyzerFormat() async -> AVAudioFormat {
        if SpeechTranscriber.isAvailable,
           let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh_CN")) {
            let module = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                reportingOptions: [.volatileResults, .fastResults, .alternativeTranscriptions],
                attributeOptions: [.audioTimeRange, .transcriptionConfidence])
            guard let output = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
                preconditionFailure("Speech assets must provide a compatible audio format")
            }
            return output
        }
        guard ProcessInfo.processInfo.environment["INKFLOW_SPEECH_ASSETS_OPTIONAL"] == "1" else {
            preconditionFailure("SpeechTranscriber must support the production locale")
        }
        print("SpeechTranscriber unavailable; checking the audio feed against 16 kHz mono Int16")
        return AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    }

    @MainActor static func main() async throws {
        await automaticPreparation()
        await fixtureLifecycle()
        let input = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let output = await analyzerFormat()
        let feed = try VoiceAudioFeed(input: input, output: output)
        let meter = VoiceLevelMeter()
        let tap = feed.makeTap(meter: meter)
        precondition(meter.takeLevel() == nil)
        await Task.detached {
            precondition(!Thread.isMainThread)
            let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
            buffer.frameLength = 4800
            buffer.floatChannelData![0].initialize(repeating: 0, count: 4800)
            tap(buffer, AVAudioTime(sampleTime: 0, atRate: 48000))
        }.value
        precondition(meter.takeLevel() == 0)
        feed.finish()
        voiceMeter(meter, stoppedTap: tap)
        var frameCount = 0
        for try await sample in feed.stream {
            precondition(sample.buffer.format.sampleRate == output.sampleRate)
            frameCount += Int(sample.buffer.frameLength)
        }
        let expectedFrameCount = Int((4800 * output.sampleRate / input.sampleRate).rounded())
        precondition(frameCount == expectedFrameCount,
                     "Converted frame count: \(frameCount), expected: \(expectedFrameCount)")

        let overflowing = try VoiceAudioFeed(input: input, output: output, capacity: 1)
        let overflowTap = overflowing.makeTap()
        await Task.detached {
            let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
            buffer.frameLength = 4800
            buffer.floatChannelData![0].initialize(repeating: 0, count: 4800)
            for _ in 0..<3 { overflowTap(buffer, AVAudioTime(sampleTime: 0, atRate: 48000)) }
        }.value
        do {
            for try await _ in overflowing.stream {}
            preconditionFailure("Audio overflow must fail")
        } catch { precondition(error is VoiceRecognitionError) }

        var transcript = VoiceTranscriptAccumulator()
        var suffix = try transcript.updateVolatile("wrong", range: range(0))
        precondition(suffix == "wrong")
        suffix = try transcript.updateVolatile("right", range: range(0))
        precondition(suffix == "right")
        try transcript.appendFinal("张", range: range(0))
        suffix = try transcript.updateVolatile("伟", range: range(1))
        precondition(suffix == "伟" && transcript.rankingPrefix == "张")
        try transcript.appendFinal("玮", range: range(1))
        precondition(transcript.rankingPrefix == "张玮")
        _ = try transcript.updateVolatile("撤回", range: range(2))
        try transcript.appendFinal("", range: range(2))
        precondition(transcript.volatileSuffix.isEmpty && transcript.rankingPrefix == "张玮",
                     "Empty final revokes obsolete volatile preview")
        do { try transcript.appendFinal("duplicate", range: range(1)); preconditionFailure("Accepted overlapping final") }
        catch { precondition(error is VoiceRecognitionError) }

        for index in 3..<600 {
            try transcript.appendFinal(String(repeating: "字", count: 32), range: range(Int64(index)))
        }
        precondition(transcript.rankingPrefix == String(repeating: "字", count: 8))
        precondition(transcript.segmentCount == 599)
        let next = try transcript.updateVolatile("尾", range: range(600))
        precondition(next == "尾")

        let service = AppleVoiceRecognizer(preparation: .init(locale: Locale(identifier: "zh_CN")))
        var finals = 0, failures = 0
        let callbacks = AppleVoiceRecognizer.Callbacks(onFinal: { _ in preconditionFailure("Unexpected final") },
            onVolatile: { _ in preconditionFailure("Unexpected preview") },
            onFinalized: { finals += 1 }, onFailure: { failures += 1 })
        let token = UUID()
        service.start(id: token, snapshot: .unknown(), callbacks: callbacks)
        service.stop(id: token)
        for _ in 0..<10 { await Task.yield() }
        precondition(finals == 1 && failures == 0)
        service.start(id: UUID(), snapshot: .unknown(), callbacks: callbacks)
        service.cancel()
        for _ in 0..<10 { await Task.yield() }
        precondition(finals == 1 && failures == 0)
        let unprepared = AppleVoiceRecognizer()
        precondition(!unprepared.isReady)
        unprepared.start(id: UUID(), snapshot: .unknown(), callbacks: callbacks)
        for _ in 0..<10 { await Task.yield() }
        precondition(failures == 1)
        print("Apple voice synthetic audio and lifecycle tests passed")
    }
}
