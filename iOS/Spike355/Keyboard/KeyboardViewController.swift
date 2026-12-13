import UIKit

/// Measurement keyboard for #355. Every button writes one JSON line to `results.jsonl` in the App Group.
@objc(KeyboardViewController)
final class KeyboardViewController: UIInputViewController {
    private enum Mode: Equatable { case mic, clip(Int), apple }

    private struct Session {
        var mode: Mode
        var tap: Double
        var webReadyAtTap: Bool
        var pcm = Data()
        var started: [String: Any]?
        var startedAt: Double?
        var firstBuffer: Double?
        var apple: AppleLive?
    }

    private let capture = WebAudioCapture()
    private let status = UILabel()
    private let scenarioButton = UIButton(type: .system)
    private var buttons: [String: UIButton] = [:]
    private var session: Session?
    private var pendingStart = false
    private var loadedAt = now()
    private var appearances = 0
    private var busy = false

    override func viewDidLoad() {
        super.viewDidLoad()
        _ = Spike.launch
        Spike.process = "keyboard"
        loadedAt = now()
        Log.reportKilledStep()
        buildView()
        capture.onReady = { [weak self] in self?.webReady() }
        capture.onStarted = { [weak self] info in self?.started(info) }
        capture.onAudio = { [weak self] data, _ in self?.audio(data) }
        capture.onEnded = { [weak self] reason in self?.ended(reason) }
        capture.attach(to: view)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        appearances += 1
        Log.record("keyboard-appear", ["appearance_in_process": appearances, "full_access": hasFullAccess,
                                       "limit_mb": Memory.limitMB])
        refresh()
        if !hasFullAccess { setStatus("Full Access is off: results cannot be saved. Turn it on in Settings.") }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if capture.isCapturing { capture.stop() }
    }

    // MARK: Capture (measurements 1 and 2)

    @objc private func captureTouchDown(_ sender: UIButton) {
        let tap = now()
        guard !busy else { return }
        let mode: Mode = switch sender.tag { case 5: .clip(5); case 15: .clip(15); case 2: .apple; default: .mic }
        if let session {
            if session.mode == mode { capture.stop() }
            return
        }
        var newSession = Session(mode: mode, tap: tap, webReadyAtTap: capture.isReady)
        if mode == .apple {
            let live = AppleLive(tap: tap)
            live.onText = { [weak self] text in DispatchQueue.main.async { self?.status.text = "Apple: " + text } }
            newSession.apple = live
            live.start()
        }
        session = newSession
        if capture.isReady { capture.start() } else { pendingStart = true }
        setStatus(mode == .apple ? "Apple live: speak, tap Apple again to stop" : "Listening…")
        refresh()
    }

    private func webReady() {
        if pendingStart { pendingStart = false; capture.start() }
        if session == nil { setStatus("Ready · scenario " + Spike.scenario) }
        refresh()
    }

    private func started(_ info: [String: Any]) {
        session?.started = info
        session?.startedAt = now()
    }

    private func audio(_ data: Data) {
        guard var current = session else { return }
        if current.firstBuffer == nil {
            current.firstBuffer = now()
            let latency = ms(current.firstBuffer! - current.tap)
            setStatus("First buffer \(latency) ms" + (current.mode == .apple ? " · Apple live" : ""))
        }
        current.pcm.append(data)
        current.apple?.feed(data)
        session = current
        if case .clip(let seconds) = current.mode, current.pcm.count >= seconds * WAV.sampleRate * 2 {
            capture.stop()
        } else if current.mode == .mic || current.mode == .apple {
            let seconds = Double(current.pcm.count) / Double(WAV.sampleRate * 2)
            let title = current.mode == .mic ? "Mic" : "Apple"
            buttons[title]?.setTitle(String(format: "Stop %.0fs", seconds), for: .normal)
        }
    }

    private func ended(_ reason: String) {
        guard let current = session else { return }
        session = nil
        var fields: [String: Any] = [
            "mode": "\(current.mode)",
            "end_reason": reason,
            "web_ready_at_tap": current.webReadyAtTap,
            "keyboard_age_ms": ms(current.tap - loadedAt),
            "appearance_in_process": appearances,
            "full_access": hasFullAccess,
            "captured_s": round1(Double(current.pcm.count) / Double(WAV.sampleRate * 2)),
        ]
        if let started = current.started { fields["js_stages"] = started }
        if let startedAt = current.startedAt { fields["tap_to_started_ms"] = ms(startedAt - current.tap) }
        if let first = current.firstBuffer {
            let latency = ms(first - current.tap)
            fields["tap_to_first_buffer_ms"] = latency
            fields["pass"] = latency < 300
        } else {
            fields["pass"] = false
        }
        if case .clip(let seconds) = current.mode {
            let bytes = seconds * WAV.sampleRate * 2
            if current.pcm.count >= bytes {
                do {
                    try WAV.write(current.pcm.prefix(bytes), to: Spike.clip(seconds))
                    fields["saved"] = Spike.clip(seconds).lastPathComponent
                } catch { fields["save_error"] = String(describing: error) }
            } else {
                fields["saved"] = NSNull()
            }
        } else if !current.pcm.isEmpty {
            try? WAV.write(current.pcm, to: Spike.clips.appendingPathComponent("last.wav"))
        }
        Log.record("1-capture", fields)
        let first = fields["tap_to_first_buffer_ms"].map { "\($0) ms" } ?? "none"
        setStatus("Capture \(reason): first buffer \(first), \(fields["captured_s"]!) s" + (fields["saved"] is String ? ", saved" : "")
                  + (hasFullAccess ? "" : " · FULL ACCESS OFF"))
        if let apple = current.apple {
            busy = true
            setStatus("Apple: finalizing…")
            Task { @MainActor in
                await apple.finish(captureFields: fields)
                busy = false
                setStatus(apple.summary)
                refresh()
            }
        }
        refresh()
    }

    // MARK: Clip runs (measurements 3 and 4)

    @objc private func runClips(_ sender: UIButton) {
        guard !busy, session == nil else { return }
        guard FileManager.default.fileExists(atPath: Spike.clip(5).path),
              FileManager.default.fileExists(atPath: Spike.clip(15).path) else {
            return setStatus("Record both clips first (Rec 5s, Rec 15s)")
        }
        busy = true
        refresh()
        let update: (String) -> Void = { [weak self] text in self?.setStatus(text) }
        Task { @MainActor in
            switch sender.tag {
            case 3: await Runners.runQwen(status: update)
            case 31: await Runners.runSenseVoice(status: update)
            default: await Runners.runCloud(status: update)
            }
            busy = false
            refresh()
        }
    }

    @objc private func unload() {
        guard !busy else { return }
        Runners.unload()
        setStatus("Models unloaded (next run is a reload in this process)")
    }

    @objc private func quit() {
        Log.record("keyboard-quit", [:])
        exit(0)
    }

    @objc private func cycleScenario() {
        Spike.scenario = Scenario.next(after: Spike.scenario)
        refresh()
    }

    @objc private func insertSpace() { textDocumentProxy.insertText(" ") }
    @objc private func deleteBackward() { textDocumentProxy.deleteBackward() }
    @objc private func insertReturn() { textDocumentProxy.insertText("\n") }

    // MARK: View

    private func buildView() {
        let height = view.heightAnchor.constraint(equalToConstant: 270)
        height.priority = .defaultHigh
        height.isActive = true

        status.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        status.numberOfLines = 3
        status.textColor = .label
        status.text = "Pick a scenario, then tap Mic"

        scenarioButton.addTarget(self, action: #selector(cycleScenario), for: .touchUpInside)
        style(scenarioButton, color: .systemIndigo)

        func make(_ title: String, tag: Int = 0, color: UIColor, action: Selector, event: UIControl.Event = .touchUpInside) -> UIButton {
            let button = UIButton(type: .system)
            button.setTitle(title, for: .normal)
            button.tag = tag
            button.addTarget(self, action: action, for: event)
            style(button, color: color)
            buttons[title] = button
            return button
        }
        let globe = UIButton(type: .system)
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        style(globe, color: .systemGray)

        let rows: [[UIView]] = [
            [scenarioButton, make("Unload", color: .systemGray, action: #selector(unload)),
             make("Quit", color: .systemGray, action: #selector(quit))],
            [make("Mic", tag: 1, color: .systemBlue, action: #selector(captureTouchDown(_:)), event: .touchDown),
             make("Rec 5s", tag: 5, color: .systemBlue, action: #selector(captureTouchDown(_:)), event: .touchDown),
             make("Rec 15s", tag: 15, color: .systemBlue, action: #selector(captureTouchDown(_:)), event: .touchDown),
             make("Apple", tag: 2, color: .systemTeal, action: #selector(captureTouchDown(_:)), event: .touchDown)],
            [make("Qwen", tag: 3, color: .systemOrange, action: #selector(runClips(_:))),
             make("SenseVoice", tag: 31, color: .systemOrange, action: #selector(runClips(_:))),
             make("Cloud", tag: 4, color: .systemPurple, action: #selector(runClips(_:)))],
            [globe, make("space", color: .systemGray, action: #selector(insertSpace)),
             make("⌫", color: .systemGray, action: #selector(deleteBackward)),
             make("⏎", color: .systemGray, action: #selector(insertReturn))],
        ]
        let stack = UIStackView(arrangedSubviews: [status] + rows.map { row in
            let line = UIStackView(arrangedSubviews: row)
            line.distribution = .fillEqually
            line.spacing = 6
            return line
        })
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let margins = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: margins.topAnchor, constant: 2),
            stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: margins.bottomAnchor),
            status.heightAnchor.constraint(equalToConstant: 44),
        ])
        refresh()
    }

    private func style(_ button: UIButton, color: UIColor) {
        button.backgroundColor = color
        button.tintColor = .white
        button.layer.cornerRadius = 8
        button.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        button.heightAnchor.constraint(equalToConstant: 42).isActive = true
    }

    private func refresh() {
        scenarioButton.setTitle("▸ " + Spike.scenario, for: .normal)
        let capturing = session?.mode
        buttons["Mic"]?.setTitle(capturing == .mic ? "Stop" : "Mic", for: .normal)
        buttons["Apple"]?.setTitle(capturing == .apple ? "Stop" : "Apple", for: .normal)
        for (title, button) in buttons where !["space", "⌫", "⏎"].contains(title) {
            let isActive = (title == "Mic" && capturing == .mic) || (title == "Apple" && capturing == .apple)
            button.alpha = busy || (capturing != nil && !isActive) ? 0.4 : 1
        }
        if !capture.isReady && session == nil { status.text = "Web view loading…" }
    }

    private func setStatus(_ text: String) { status.text = text }
}
