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
        microphoneFormats()
        liveMotion()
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
        check(oldTimer.timeInterval == 1.0 / 24)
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
        check(animation.timeInterval == 1.0 / 24)
        let original = view.phase
        animation.fire()
        check(view.phase != original)
        for _ in 1..<48 { animation.fire() }
        let cycles = (view.phase - original) / (2 * .pi)
        check(abs(cycles - 1) < 1e-9, "Expected one polishing cycle in 48 ticks, got \(cycles)")
        animation.fire()
        view.show(.polishing, reduceMotion: true)
        check(!animation.isValid && view.timer == nil && !view.isHidden)
        animation.fire()
        check(view.phase == 0, "Reduce Motion stops the current cycle immediately")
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

    @MainActor private static func liveMotion() {
        let workspace = NSWorkspace.shared
        func displayChanged() {
            workspace.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                              object: workspace)
        }

        var reduced = false
        var reads = 0
        var onRead: (() -> Void)?
        func preference() -> Bool {
            reads += 1
            onRead?()
            return reduced
        }

        let frame = NSRect(origin: NSPoint(x: 12, y: 23), size: VoiceActivityView.size)
        let view = VoiceActivityView(frame: frame)
        let meter = VoiceLevelMeter()
        view.show(.recording(meter), reduceMotion: preference())
        let normal = view.timer!
        meter.record(pcm(0.4))
        normal.fire()
        let history = view.bars
        displayChanged()
        check(view.timer === normal && view.bars == history)
        meter.record(pcm(0))
        reduced = true
        displayChanged()
        check(!normal.isValid && view.timer?.timeInterval == 0.2, "Recording slows during the same capture")
        let slow = view.timer!
        normal.fire()
        check(view.bars == history && view.frame == frame, "A display change must not sample the meter")
        slow.fire()
        check(view.bars.max() == 0 && view.accessibilityLabel() == "录音中，静音")
        reduced = false
        displayChanged()
        check(!slow.isValid && view.timer?.timeInterval == 1.0 / 24)
        meter.record(pcm(0.4))
        slow.fire()
        check(view.bars.max() == 0)
        let resumed = view.timer!
        resumed.fire()
        check(view.bars == history && view.frame == frame, "The same meter resumes with history")

        view.show(.polishing, reduceMotion: preference())
        let animation = view.timer!
        animation.fire()
        let phase = view.phase
        let before = reads
        displayChanged()
        check(reads == before + 1 && view.timer === animation && view.phase == phase)
        reduced = true
        displayChanged()
        resumed.fire()
        animation.fire()
        check(!resumed.isValid && !animation.isValid && view.timer == nil && view.phase == phase)
        check(!view.isHidden && view.frame == frame && view.accessibilityLabel() == "正在润色")
        reduced = false
        displayChanged()
        check(view.timer?.timeInterval == 1.0 / 24 && view.phase == phase)
        view.timer?.fire()
        check(view.phase > phase)
        reduced = true
        onRead = { view.show(.recording(meter), reduceMotion: false) }
        displayChanged()
        onRead = nil
        check(view.timer?.timeInterval == 1.0 / 24, "An interrupted notification cannot change the replacement")
        view.show(.polishing, reduceMotion: preference())
        check(view.timer == nil && view.phase == 0)
        reduced = false
        onRead = view.hide
        displayChanged()
        onRead = nil
        check(view.isHidden && view.timer == nil, "A pending notification cannot restart a hidden view")
        view.hide()
        let hidden = reads
        displayChanged()
        check(reads == hidden && view.isHidden && view.timer == nil)

        var temporary: VoiceActivityView? = VoiceActivityView()
        weak var released: VoiceActivityView?
        released = temporary
        temporary?.show(.polishing, reduceMotion: preference())
        let stale = temporary?.timer
        temporary = nil
        let finished = reads
        displayChanged()
        check(released == nil && stale?.isValid == false && reads == finished)
        print("PASS live Reduce Motion: recording, polishing, replacement, hide and teardown")
    }

    @MainActor private static func microphoneFormats() {
        let meter = VoiceLevelMeter()
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_3_0_A)!
        for format in [AVAudioCommonFormat.pcmFormatFloat32, .pcmFormatFloat64, .pcmFormatInt16, .pcmFormatInt32] {
            for interleaved in [false, true] {
                let pcm = AVAudioFormat(commonFormat: format, sampleRate: 48000,
                                        interleaved: interleaved, channelLayout: layout)
                let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 8192)!
                buffer.frameLength = buffer.frameCapacity
                for plane in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
                    memset(plane.mData!, 0, Int(plane.mDataByteSize))
                }
                let step = buffer.stride
                for frame in 0..<Int(buffer.frameLength) {
                    switch format {
                    case .pcmFormatInt16: buffer.int16ChannelData![2][frame * step] = 16384
                    case .pcmFormatInt32: buffer.int32ChannelData![2][frame * step] = 1_073_741_824
                    case .pcmFormatFloat32: buffer.floatChannelData![2][frame * step] = 0.5
                    case .pcmFormatFloat64:
                        let planes = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
                        let plane = planes[interleaved ? 0 : 2]
                        let values = plane.mData!.assumingMemoryBound(to: Double.self)
                        values[frame * step + (interleaved ? 2 : 0)] = 0.5
                    default: preconditionFailure()
                    }
                }
                meter.record(buffer)
                check((meter.takeLevel() ?? 0) > 0, "The third channel carries the only signal in \(format)")
            }
        }
    }
}
