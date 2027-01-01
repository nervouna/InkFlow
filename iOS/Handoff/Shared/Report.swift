import Foundation
import os

struct Footprint: Codable {
    let current: Int
    let peak: Int
    let available: Int?
    let thermal: Int

    static func read() -> Footprint? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let mib = 1_048_576
        #if os(iOS)
        let available = Int(os_proc_available_memory()) / mib
        #else
        let available: Int? = nil
        #endif
        return Footprint(current: Int(info.phys_footprint) / mib, peak: Int(info.ledger_phys_footprint_peak) / mib,
                         available: available, thermal: ProcessInfo.processInfo.thermalState.rawValue)
    }
}

struct Sample: Codable {
    let began: Double?
    var audio: Double?
    var firstPartial: Double?
    var end: Double?
    var local: Double?
    var received: Double?
    var started: Double?
    var finished: Double?
    var consumed: Double?
    var issued: Double?
    var background = false
    var declined = false
    var timedOut = false
    var transportFailed = false

    func confirmed(in interval: Range<Double>?) -> Bool {
        guard background, let interval, let began, let end, let received, let started,
              let finished, let consumed, let issued else { return false }
        return interval.contains(began) && began <= end && end <= received
            && received <= started && started <= finished
            && finished <= consumed && consumed <= issued && interval.contains(issued)
    }
}

struct Report: Codable {
    let route: Route
    var created = Date.now
    var samples: [Sample] = []
    var rejected = 0
    var cancelled = false
    var keyboard = Footprint.read()

    var replies: Int { samples.count { $0.consumed != nil } }
    var timeouts: Int { samples.count { $0.timedOut } }

    func timings(_ from: KeyPath<Sample, Double?>, _ to: KeyPath<Sample, Double?>) -> String {
        let times: [Double] = samples.compactMap { sample in
            guard let a = sample[keyPath: from], let b = sample[keyPath: to], a <= b else { return nil }
            return (b - a) * 1000
        }.sorted()
        guard !times.isEmpty else { return "∅" }
        func at(_ percent: Int) -> Double {
            times[(times.count * percent + 99) / 100 - 1]
        }
        return String(format: "%d   %.1f / %.1f ms", times.count, at(50), at(95))
    }
}
