import Darwin
import Foundation
import Network
import Security

/// Shared plumbing for the #355 harness: App Group paths, the results log, memory probes, WAV clips and the
/// MiMo key. Both the container app and the keyboard compile this file.
enum Spike {
    static let group = "group.io.damao.inkflow.spike355"
    static let launch = Date()
    nonisolated(unsafe) static var process = "app"

    static var root: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            ?? FileManager.default.temporaryDirectory
    }
    static var results: URL { root.appendingPathComponent("results.jsonl") }
    static var pending: URL { root.appendingPathComponent("pending.json") }
    static var live: URL { root.appendingPathComponent("live-peak.json") }
    static var models: URL { root.appendingPathComponent("Models", isDirectory: true) }
    static var clips: URL { root.appendingPathComponent("Clips", isDirectory: true) }
    static var qwenDir: URL { models.appendingPathComponent("qwen3-asr-0.6b-4bit", isDirectory: true) }
    static var senseVoiceDir: URL { models.appendingPathComponent("sensevoice-small-coreml", isDirectory: true) }
    static func clip(_ seconds: Int) -> URL { clips.appendingPathComponent("clip-\(seconds)s.wav") }

    static var commit: String { Bundle.main.object(forInfoDictionaryKey: "SpikeCommit") as? String ?? "unknown" }

    static var scenario: String {
        get { UserDefaults(suiteName: group)?.string(forKey: "scenario") ?? Scenario.all[0] }
        set { UserDefaults(suiteName: group)?.set(newValue, forKey: "scenario") }
    }
}

enum Scenario {
    static let all = ["safari", "messages", "claude", "wechat", "hide-show", "after-reboot", "other"]
    static func next(after current: String) -> String {
        let index = all.firstIndex(of: current) ?? -1
        return all[(index + 1) % all.count]
    }
}

// MARK: - Results log

/// Appends one JSON object per line to `results.jsonl` and fsyncs, so a jetsam kill loses nothing written.
enum Log {
    private static let queue = DispatchQueue(label: "spike.log")

    static func stamp() -> [String: Any] {
        let memory = Memory.snapshot()
        return [
            "ts": ISO8601DateFormatter().string(from: Date()),
            "process": Spike.process,
            "scenario": Spike.scenario,
            "commit": Spike.commit,
            "uptime_s": round1(ProcessInfo.processInfo.systemUptime),
            "process_age_s": round1(Date().timeIntervalSince(Spike.launch)),
            "net": Net.shared.kind,
            "footprint_mb": mb(memory.footprint),
            "available_mb": mb(UInt64(os_proc_available_memory())),
        ]
    }

    static func record(_ measurement: String, _ fields: [String: Any]) {
        var line = stamp()
        line["m"] = measurement
        line.merge(fields) { _, new in new }
        append(line, to: Spike.results)
    }

    static func append(_ object: [String: Any], to url: URL) {
        queue.sync {
            guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
            data.append(0x0A)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.synchronize()
        }
    }

    /// Marks a risky step. If the process dies before `end`, the next launch logs it as killed.
    static func begin(_ step: String) {
        var object = stamp()
        object["step"] = step
        if let data = try? JSONSerialization.data(withJSONObject: object) {
            FileManager.default.createFile(atPath: Spike.pending.path, contents: data)
            if let handle = try? FileHandle(forWritingTo: Spike.pending) { try? handle.synchronize(); try? handle.close() }
        }
    }

    static func end() { try? FileManager.default.removeItem(at: Spike.pending) }

    /// Called at launch: a leftover `pending.json` means the previous process died mid-step.
    static func reportKilledStep() {
        guard let data = try? Data(contentsOf: Spike.pending),
              let pending = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        var fields: [String: Any] = ["killed_step": pending]
        if let liveData = try? Data(contentsOf: Spike.live),
           let live = try? JSONSerialization.jsonObject(with: liveData) { fields["last_live_peak"] = live }
        record("killed", fields)
        end()
    }
}

func mb(_ bytes: UInt64) -> Double { (Double(bytes) / 1_048_576 * 10).rounded() / 10 }
func round1(_ value: Double) -> Double { (value * 10).rounded() / 10 }
func ms(_ seconds: Double) -> Double { (seconds * 10_000).rounded() / 10 }
func now() -> Double { ProcessInfo.processInfo.systemUptime }

// MARK: - Memory

enum Memory {
    /// `phys_footprint` (what jetsam counts) and the kernel's lifetime peak of it.
    static func snapshot() -> (footprint: UInt64, peak: UInt64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        return (info.phys_footprint, UInt64(max(0, info.ledger_phys_footprint_peak)))
    }

    static var limitMB: Double { mb(snapshot().footprint + UInt64(os_proc_available_memory())) }
}

/// Samples `phys_footprint` every 10 ms during a run and mirrors the running maximum to `live-peak.json`
/// every 100 ms, so the peak survives a jetsam kill.
final class PeakSampler: @unchecked Sendable {
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "spike.sampler", qos: .userInitiated))
    private let label: String
    private var peak: UInt64 = 0
    private var ticks = 0
    private let lock = NSLock()

    init(_ label: String) {
        self.label = label
        peak = Memory.snapshot().footprint
        timer.schedule(deadline: .now(), repeating: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
    }

    private func tick() {
        let current = Memory.snapshot().footprint
        lock.lock()
        peak = max(peak, current)
        let value = peak
        ticks += 1
        let write = ticks % 10 == 0
        lock.unlock()
        if write {
            let object: [String: Any] = ["label": label, "peak_mb": mb(value), "current_mb": mb(current),
                                         "available_mb": mb(UInt64(os_proc_available_memory()))]
            if let data = try? JSONSerialization.data(withJSONObject: object) { try? data.write(to: Spike.live) }
        }
    }

    /// Stops sampling and returns the peak in MB.
    func stop() -> Double {
        timer.cancel()
        lock.lock()
        defer { lock.unlock() }
        return mb(max(peak, Memory.snapshot().footprint))
    }
}

// MARK: - Network

final class Net: @unchecked Sendable {
    static let shared = Net()
    private let monitor = NWPathMonitor()
    private(set) var kind = "unknown"

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            self?.kind = path.status != .satisfied ? "offline"
                : path.usesInterfaceType(.wifi) ? "wifi"
                : path.usesInterfaceType(.cellular) ? "cellular"
                : path.usesInterfaceType(.wiredEthernet) ? "wired" : "other"
        }
        monitor.start(queue: DispatchQueue(label: "spike.net"))
    }
}

// MARK: - WAV clips (16 kHz mono Int16)

enum WAV {
    static let sampleRate = 16_000

    static func write(_ pcm: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (header(dataBytes: pcm.count) + pcm).write(to: url, options: .atomic)
    }

    static func encode(_ pcm: Data) -> Data { header(dataBytes: pcm.count) + pcm }

    static func header(dataBytes: Int) -> Data {
        var data = Data()
        func put(_ string: String) { data.append(contentsOf: Array(string.utf8)) }
        func put32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func put16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        put("RIFF"); put32(UInt32(36 + dataBytes)); put("WAVE")
        put("fmt "); put32(16); put16(1); put16(1); put32(UInt32(sampleRate)); put32(UInt32(sampleRate * 2)); put16(2); put16(16)
        put("data"); put32(UInt32(dataBytes))
        return data
    }

    /// Reads a clip written by `write` and returns normalized Float samples.
    static func samples(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        let pcm = data.dropFirst(44)
        return pcm.withUnsafeBytes { raw in raw.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
    }

    static func data(_ url: URL) throws -> Data { try Data(contentsOf: url) }
}

// MARK: - MiMo key (keychain item shared through the App Group)

enum Secret {
    private static let account = "mimo-api-key"

    static var mimoKey: String? {
        var query = base
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ key: String) -> OSStatus {
        SecItemDelete(base as CFDictionary)
        var query = base
        query[kSecValueData as String] = Data(key.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(query as CFDictionary, nil)
    }

    private static var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "spike355",
         kSecAttrAccount as String: account,
         kSecAttrAccessGroup as String: Spike.group]
    }
}
