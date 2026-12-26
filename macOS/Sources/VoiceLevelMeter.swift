import AVFoundation
import Synchronization

final class VoiceLevelMeter: Sendable, Equatable {
    private let latest = Atomic<Float>(-1)

    static func == (lhs: VoiceLevelMeter, rhs: VoiceLevelMeter) -> Bool { lhs === rhs }

    func record(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(buffer.frameLength)
        guard (1...8192).contains(frames), let samples = buffer.floatChannelData else { return }
        let stride = buffer.stride
        var energy: Float = 0
        var count = 0
        for channel in 0..<min(2, Int(buffer.format.channelCount)) {
            let data = samples[channel]
            for frame in 0..<frames {
                let sample = data[frame * stride]
                guard sample.isFinite else { continue }
                energy += min(1, sample * sample)
                count += 1
            }
        }
        guard count > 0 else { return }
        latest.store(energy / Float(count), ordering: .relaxed)
    }

    func takeLevel() -> CGFloat? {
        let energy = latest.exchange(-1, ordering: .relaxed)
        guard energy >= 0 else { return nil }
        return log1p(100 * CGFloat(energy).squareRoot()) / log(101)
    }
}
