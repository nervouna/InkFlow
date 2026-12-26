import AVFoundation
import Foundation
@testable import InkFlowCore
import InkFlowTestSupport

extension VoiceControllerTests {
    @MainActor static func cancelledActivity() async {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128)!
        pcm.frameLength = 128
        pcm.floatChannelData![0].initialize(repeating: 0.3, count: 128)
        for reason in ["escape", "focus", "failure"] {
            let h = VoiceHarness()
            defer { h.close() }
            await h.start()
            let old = h.fake.callbacks!
            check(h.status.visible == .voiceRecordingToggle(old.meter))
            switch reason {
            case "escape": h.key(53, [])
            case "focus": h.controller.deactivateServer(h.client)
            default: old.onFailure()
            }
            old.meter.record(pcm)
            old.onFinalized()
            check(h.status.visible == (reason == "failure" ? .voiceFailed : nil))
            h.toggle()
            for _ in 0..<20 where h.fake.starts < 2 { await Task.yield() }
            let current = h.fake.callbacks!
            old.meter.record(pcm)
            old.onFailure()
            check(current.meter !== old.meter && current.meter.takeLevel() == nil)
            check(h.status.visible == .voiceRecordingToggle(current.meter))
        }
    }

    @MainActor static func polishingActivity() async {
        for scenario in ["empty", "off", "finished"] {
            let h = VoiceHarness()
            defer { h.close() }
            h.settings.voicePolishEnabled = scenario != "off"
            h.controller.voice.correctionOverride = { text, _ in
                check(scenario == "finished")
                return text
            }
            await h.start()
            let callbacks = h.fake.callbacks!
            if scenario != "empty" {
                callbacks.onFinal("结束")
                for _ in 0..<20 where h.client.insertions.isEmpty { await Task.yield() }
                check(h.client.insertions.count == 1)
            }
            h.toggle()
            callbacks.onFinalized()
            check(!h.status.values.contains(.voiceCorrecting), "No outstanding polishing in \(scenario)")
            check(h.status.visible == nil && !h.controller.voice.isActive)
        }

        for tail in [false, true] {
            let h = VoiceHarness()
            defer { h.close() }
            h.settings.voicePolishEnabled = true
            var completion: CheckedContinuation<String, Never>?
            h.controller.voice.correctionOverride = { _, _ in
                await withCheckedContinuation { completion = $0 }
            }
            await h.start()
            let callbacks = h.fake.callbacks!
            if tail {
                h.toggle()
                check(h.status.visible == nil)
            }
            callbacks.onFinal("待处理")
            for _ in 0..<20 where completion == nil { await Task.yield() }
            check(completion != nil)
            if !tail {
                check(h.status.visible == .voiceRecordingToggle(callbacks.meter),
                      "Capture takes precedence over correction")
                h.toggle()
            }
            check(h.status.visible == .voiceCorrecting, "The last correction can outlive capture")
            completion?.resume(returning: "完成")
            for _ in 0..<20 where h.client.insertions.isEmpty { await Task.yield() }
            check(h.client.document == "前🙂完成" && h.status.visible == nil)
            callbacks.onFinalized()
            check(h.status.values.filter { $0 == .voiceCorrecting }.count == 1)
            check(h.status.visible == nil && !h.controller.voice.isActive)
        }
    }
}
