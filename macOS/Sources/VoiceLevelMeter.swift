import AVFoundation
import Synchronization

final class VoiceLevelMeter: Sendable, Equatable {
    private let latest = Atomic<Float>(-1)

    static func == (lhs: VoiceLevelMeter, rhs: VoiceLevelMeter) -> Bool { lhs === rhs }

    func record(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        let budget = 8192
        guard (1...budget).contains(frames), (1...budget).contains(channels) else { return }
        let perChannel = budget / channels
        let step = (frames + perChannel - 1) / perChannel
        var energy: Float = 0
        var count = 0
        func measure<Sample>(_ type: Sample.Type, amplitude: (Sample) -> Float) {
            for plane in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
                let width = Int(plane.mNumberChannels)
                guard let data = plane.mData, width > 0,
                      frames * width <= Int(plane.mDataByteSize) / MemoryLayout<Sample>.stride else { continue }
                let samples = data.assumingMemoryBound(to: type)
                for frame in stride(from: 0, to: frames, by: step) {
                    for channel in 0..<width {
                        let sample = amplitude(samples[frame * width + channel])
                        guard sample.isFinite else { continue }
                        energy += min(1, sample * sample)
                        count += 1
                    }
                }
            }
        }
        switch buffer.format.commonFormat {
        case .pcmFormatFloat32: measure(Float.self) { $0 }
        case .pcmFormatFloat64: measure(Double.self) { Float($0) }
        case .pcmFormatInt16: measure(Int16.self) { Float($0) / 32768 }
        case .pcmFormatInt32: measure(Int32.self) { Float($0) / 2_147_483_648 }
        default: return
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
