import AVFoundation
import Foundation
import InputMethodKit
@testable import InkFlowCore
import InkFlowTestSupport

extension VoiceStatus: InputStatusDisplaying {
    func show(_ status: InputStatus, above caretRect: NSRect) {
        present(status, client: nil, characterIndex: 0)
    }

    func showPolishingIfVisible() -> Bool {
        guard visible?.activity != nil else { return false }
        present(.voiceCorrecting, client: nil, characterIndex: 0)
        return true
    }
}

@MainActor
private final class CancellingCandidates: CandidatePresentation {
    var candidatesVisible: Bool { false }
    var onHide: (() -> Void)?
    func refreshCandidates(_ candidates: [String], highlight: Int) {}
    func hideCandidates() { onHide?() }
}

extension VoiceControllerTests {
    @MainActor static func activityInterleavings() async {
        for pending in [false, true] {
            let h = VoiceHarness()
            defer { h.close() }
            h.controller.statusPresentation = NativeInputStatusPresentation(panel: h.status)
            h.settings.voicePolishEnabled = pending
            h.controller.voice.correctionOverride = { input, _, _ in
                try await Task.sleep(for: .seconds(30))
                return .commit(text: input.source, keepFrom: nil, newParagraph: false)
            }
            await h.start()
            let callbacks = h.fake.callbacks!
            if pending {
                callbacks.onFinal("待处理")
                h.toggle()
            }
            let activity = h.status.visible
            check(activity == (pending ? .voiceCorrecting : .voiceRecordingToggle(callbacks.meter)))
            let original = h.controller.engine!.requestedASCIIMode
            for flags: NSEvent.ModifierFlags in [.shift, []] {
                check(h.controller.handle(modifierEvent(56, flags), client: h.client))
            }
            check(h.controller.engine!.requestedASCIIMode != original && h.controller.voice.isActive)
            check(h.status.visible == activity, "Left Shift must preserve the active voice display")
            h.key(53, [])
            for flags: NSEvent.ModifierFlags in [.shift, []] {
                check(h.controller.handle(modifierEvent(56, flags), client: h.client))
            }
            check(h.status.visible == (original ? .english : .chinese))
        }

        do {
            let h = VoiceHarness()
            defer { h.close() }
            h.settings.voicePolishEnabled = true
            h.controller.statusPresentation = NativeInputStatusPresentation(panel: h.status)
            await h.start()
            let old = h.fake.callbacks!
            h.toggle()
            h.client.onAttributes = {
                h.client.onAttributes = nil
                h.key(53, [])
                h.toggle()
            }
            old.onFinal("尾段")
            for _ in 0..<20 where h.fake.starts < 2 { await Task.yield() }
            check(h.fake.starts == 2 && h.controller.voice.isActive)
            check(h.status.visible == .voiceRecordingToggle(h.fake.callbacks!.meter))
            check(!h.status.values.contains(.voiceCorrecting), "Old lookup cannot displace the replacement")
        }

        do {
            let h = VoiceHarness()
            defer { h.close() }
            let candidates = CancellingCandidates()
            h.controller.candidatePresentation = candidates
            candidates.onHide = {
                candidates.onHide = nil
                h.controller.voice.cancel(.escape)
            }
            h.toggle()
            check(!h.controller.voice.isActive && h.fake.starts == 0)
            check(h.status.values.isEmpty && h.status.visible == nil, "Cancel during startup must leave no meter")
        }
    }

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
            h.controller.voice.correctionOverride = { input, _, _ in
                check(scenario == "finished")
                return .commit(text: input.source, keepFrom: nil, newParagraph: false)
            }
            await h.start()
            let callbacks = h.fake.callbacks!
            if scenario != "empty" {
                callbacks.onFinal("结束")
                check(h.client.insertions.count == (scenario == "off" ? 1 : 0))
            }
            h.toggle()
            callbacks.onFinalized()
            for _ in 0..<20 where h.controller.voice.isActive { await Task.yield() }
            check(h.client.insertions.count == (scenario == "empty" ? 0 : 1))
            check(h.status.values.contains(.voiceCorrecting) == (scenario == "finished"))
            check(h.status.visible == nil && !h.controller.voice.isActive)
        }

        for tail in [false, true] {
            let h = VoiceHarness()
            defer { h.close() }
            h.settings.voicePolishEnabled = true
            var completion: CheckedContinuation<String, Never>?
            h.controller.voice.correctionOverride = { _, _, _ in
                let text = await withCheckedContinuation { completion = $0 }
                return .commit(text: text, keepFrom: nil, newParagraph: false)
            }
            await h.start()
            let callbacks = h.fake.callbacks!
            if tail {
                h.toggle()
                check(h.status.visible == nil)
            }
            callbacks.onFinal("待处理")
            check(completion == nil)
            if !tail {
                check(h.status.visible == .voiceRecordingToggle(callbacks.meter),
                      "Capture takes precedence over correction")
                h.toggle()
            }
            callbacks.onFinalized()
            for _ in 0..<20 where completion == nil { await Task.yield() }
            check(completion != nil)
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
