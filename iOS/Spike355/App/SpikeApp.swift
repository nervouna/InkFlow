import AVFoundation
import MLX
import MLXAudioSTT
import Speech
import SwiftUI

@main
struct SpikeApp: App {
    init() {
        Spike.process = "app"
        Log.reportKilledStep()
    }

    var body: some Scene { WindowGroup { ContentView() } }
}

@MainActor
struct ContentView: View {
    @State private var micStatus = AVAudioApplication.shared.recordPermission
    @State private var speechStatus = SFSpeechRecognizer.authorizationStatus()
    @State private var appleAssets = "unknown"
    @State private var qwenState = ""
    @State private var senseVoiceState = ""
    @State private var key = ""
    @State private var keySaved = Secret.mimoKey != nil
    @State private var runStatus = ""
    @State private var running = false
    @State private var results = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Setup") {
                    LabeledContent("Microphone", value: String(describing: micStatus))
                    Button("Request microphone") {
                        Task {
                            _ = await AVAudioApplication.requestRecordPermission()
                            micStatus = AVAudioApplication.shared.recordPermission
                        }
                    }
                    LabeledContent("Speech recognition", value: String(describing: speechStatus.rawValue))
                    Button("Request speech recognition") {
                        SFSpeechRecognizer.requestAuthorization { status in Task { @MainActor in speechStatus = status } }
                    }
                    LabeledContent("Apple zh_CN assets", value: appleAssets)
                    Button("Install Apple zh_CN assets") { Task { await installAppleAssets() } }
                }
                Section("Models (App Group)") {
                    LabeledContent("Qwen3-ASR-0.6B-4bit", value: qwenState.isEmpty ? size(of: Spike.qwenDir) : qwenState)
                    Button("Download Qwen") { Task { await downloadQwen() } }
                    LabeledContent("SenseVoice int8", value: senseVoiceState.isEmpty ? size(of: Spike.senseVoiceDir) : senseVoiceState)
                    Button("Download SenseVoice") { Task { await downloadSenseVoice() } }
                }
                Section("MiMo key") {
                    SecureField(keySaved ? "Saved" : "API key", text: $key)
                    Button("Save key") {
                        keySaved = Secret.save(key.trimmingCharacters(in: .whitespacesAndNewlines)) == errSecSuccess
                        key = ""
                    }
                }
                Section("In-app baseline (no keyboard memory cap)") {
                    Button("Qwen in app") { run { await Runners.runQwen(status: $0) } }
                    Button("SenseVoice in app") { run { await Runners.runSenseVoice(status: $0) } }
                    Button("Cloud in app") { run { await Runners.runCloud(status: $0) } }
                    Button("Unload models") { Runners.unload() }
                    if !runStatus.isEmpty { Text(runStatus).font(.footnote.monospaced()) }
                }
                Section("Results") {
                    ShareLink(item: Spike.results) { Label("Share results.jsonl", systemImage: "square.and.arrow.up") }
                    Button("Copy all") { UIPasteboard.general.string = (try? String(contentsOf: Spike.results, encoding: .utf8)) ?? "" }
                    Button("Reload") { reload() }
                    Button("Clear results", role: .destructive) {
                        try? FileManager.default.removeItem(at: Spike.results)
                        reload()
                    }
                    Text(results.isEmpty ? "No results yet" : results)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                }
            }
            .navigationTitle("Spike #355")
            .disabled(running)
            .onAppear {
                reload()
                Task { await refreshAppleAssets() }
            }
        }
    }

    private func run(_ body: @escaping (@escaping (String) -> Void) async -> Void) {
        running = true
        Task {
            await body { runStatus = $0 }
            running = false
            reload()
        }
    }

    private func reload() {
        let text = (try? String(contentsOf: Spike.results, encoding: .utf8)) ?? ""
        results = text.split(separator: "\n").suffix(40).reversed().joined(separator: "\n\n")
        micStatus = AVAudioApplication.shared.recordPermission
        speechStatus = SFSpeechRecognizer.authorizationStatus()
    }

    // MARK: Apple assets

    private func refreshAppleAssets() async {
        let transcriber = SpeechTranscriber(locale: AppleLive.locale, preset: .progressiveTranscription)
        let supported = await SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
        let wanted = AppleLive.locale.identifier(.bcp47)
        if supported.contains(wanted) {
            appleAssets = "SpeechTranscriber: \(await AssetInventory.status(forModules: [transcriber]))"
        } else {
            let dictation = DictationTranscriber(locale: AppleLive.locale, preset: .progressiveLongDictation)
            appleAssets = "zh not in SpeechTranscriber; Dictation: \(await AssetInventory.status(forModules: [dictation]))"
        }
    }

    private func installAppleAssets() async {
        let supported = await SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
        let module: any SpeechModule = supported.contains(AppleLive.locale.identifier(.bcp47))
            ? SpeechTranscriber(locale: AppleLive.locale, preset: .progressiveTranscription)
            : DictationTranscriber(locale: AppleLive.locale, preset: .progressiveLongDictation)
        do {
            appleAssets = "installing…"
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try await request.downloadAndInstall()
            }
            await refreshAppleAssets()
            Log.record("2-apple-assets", ["ok": true, "status": appleAssets])
        } catch {
            appleAssets = "failed: \(error.localizedDescription)"
            Log.record("2-apple-assets", ["ok": false, "error": String(describing: error)])
        }
    }

    // MARK: Model downloads

    private func downloadQwen() async {
        do {
            try await HF.download(repo: "mlx-community/Qwen3-ASR-0.6B-4bit", to: Spike.qwenDir) { qwenState = $0 }
            // The first load writes tokenizer.json next to the weights, so the keyboard's first load does not.
            qwenState = "preparing tokenizer…"
            _ = try await Qwen3ASRModel.fromModelDirectory(Spike.qwenDir)
            MLX.Memory.clearCache()
            qwenState = size(of: Spike.qwenDir)
        } catch {
            qwenState = "failed: \(error.localizedDescription)"
        }
    }

    private func downloadSenseVoice() async {
        do {
            try await HF.download(repo: "FluidInference/sensevoice-small-coreml", to: Spike.senseVoiceDir,
                                  skip: ["SenseVoiceSmall.mlmodelc/", "SenseVoiceSmall_fp32.mlmodelc/"]) { senseVoiceState = $0 }
            senseVoiceState = size(of: Spike.senseVoiceDir)
        } catch {
            senseVoiceState = "failed: \(error.localizedDescription)"
        }
    }

    private func size(of directory: URL) -> String {
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else {
            return "not downloaded"
        }
        let bytes = files.compactMap { ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } }.reduce(0, +)
        return bytes == 0 ? "not downloaded" : "\(mb(UInt64(bytes))) MB"
    }
}

/// Downloads every file of a Hugging Face model repo into a directory, skipping files already complete.
enum HF {
    static func download(repo: String, to directory: URL, skip: [String] = [],
                         progress: @escaping @MainActor (String) -> Void) async throws {
        let listURL = URL(string: "https://huggingface.co/api/models/\(repo)/tree/main?recursive=1")!
        let (data, _) = try await URLSession.shared.data(from: listURL)
        let entries = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        let files = entries.filter { $0["type"] as? String == "file" }
            .compactMap { entry -> (String, Int)? in
                guard let path = entry["path"] as? String, !path.hasPrefix("."), !skip.contains(where: path.hasPrefix) else { return nil }
                return (path, entry["size"] as? Int ?? 0)
            }
        let total = files.map(\.1).reduce(0, +)
        var done = 0
        for (path, size) in files {
            let destination = directory.appendingPathComponent(path)
            let existing = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            if existing != size {
                await progress("\(path) (\(mb(UInt64(done))) / \(mb(UInt64(total))) MB)")
                let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
                let (temporary, response) = try await URLSession.shared.download(from: URL(string: "https://huggingface.co/\(repo)/resolve/main/\(encoded)")!)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "HTTP error for \(path)"])
                }
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: temporary, to: destination)
            }
            done += size
        }
    }
}
