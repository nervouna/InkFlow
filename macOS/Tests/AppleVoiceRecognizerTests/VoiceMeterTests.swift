import AppKit
import AVFoundation
@testable import InkFlowCore
import InkFlowTestSupport

extension AppleVoiceRecognizerTests {
    private static func pcm(_ value: Float) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].initialize(repeating: value, count: Int(buffer.frameLength))
        return buffer
    }

    @MainActor static func voiceMeter(_ meter: VoiceLevelMeter, stoppedTap: (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        stoppedTap(pcm(1), AVAudioTime(sampleTime: 4800, atRate: 48000))
        check(meter.takeLevel() == nil, "A late tap cannot publish after finish")
        for invalid: Float in [.nan, .infinity, -.infinity] {
            meter.record(pcm(invalid))
            check(meter.takeLevel() == nil)
        }
        meter.record(pcm(-0.01))
        let quiet = meter.takeLevel()!
        for _ in 0..<20 { meter.record(pcm(0)) }
        meter.record(pcm(0.4))
        let loud = meter.takeLevel()!
        check(0 < quiet && quiet < loud && loud <= 1)
        check(meter.takeLevel() == nil, "Only the latest buffer survives a burst")

        let view = VoiceActivityView(frame: NSRect(origin: .zero, size: VoiceActivityView.size))
        view.show(.recording(meter), reduceMotion: false)
        let oldTimer = view.timer!
        check(view.bars.isEmpty && view.accessibilityLabel() == "等待音频输入")
        meter.record(pcm(0))
        oldTimer.fire()
        check(view.bars.max() == 0 && view.accessibilityLabel() == "录音中，静音")
        meter.record(pcm(0.01))
        oldTimer.fire()
        check(view.bars.max() == quiet && view.accessibilityLabel() == "录音中，检测到声音")
        meter.record(pcm(0.4))
        oldTimer.fire()
        let captured = view.bars
        check(captured.max() == loud && captured.contains(quiet))
        oldTimer.fire()
        check(view.bars == captured, "No new PCM means no invented movement")
        view.hide()
        meter.record(pcm(1))
        oldTimer.fire()
        check(!oldTimer.isValid && view.timer == nil && view.isHidden && view.bars.isEmpty)

        let replacement = VoiceLevelMeter()
        view.show(.recording(replacement), reduceMotion: true)
        let reduced = view.timer!
        oldTimer.fire()
        reduced.fire()
        check(view.bars.isEmpty, "A new capture does not inherit a stale reading")
        replacement.record(pcm(0.4))
        reduced.fire()
        replacement.record(pcm(0.01))
        reduced.fire()
        check(view.bars.max() == quiet && !view.bars.contains(loud), "Reduced motion has no moving history")
        view.show(.polishing, reduceMotion: false)
        check(!reduced.isValid && view.bars.isEmpty && view.accessibilityLabel() == "正在润色")
        let animation = view.timer!
        let original = view.phase
        animation.fire()
        check(view.phase != original)
        view.show(.polishing, reduceMotion: true)
        check(!animation.isValid && view.timer == nil && !view.isHidden)
        view.hide()
        check(view.isHidden && view.timer == nil)
        for status in [InputStatus.voiceRecordingHold(meter), .voiceRecordingToggle(meter), .voiceCorrecting] {
            check(status.activity != nil && status.title.isEmpty)
        }
        for status in [InputStatus.voiceFailed, .voiceFallback, .voiceNotReady, .voiceLexiconWaiting, .chinese] {
            check(status.activity == nil && !status.title.isEmpty)
        }
        print("PASS voice meter: synthetic levels, coalescing, session isolation, motion and accessibility")
    }
}
