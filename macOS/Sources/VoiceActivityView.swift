import AppKit

enum VoiceActivity {
    case recording(VoiceLevelMeter)
    case polishing
}

@MainActor
final class VoiceActivityView: NSView {
    static let size = NSSize(width: 68, height: 20)
    private(set) var timer: Timer?
    private(set) var bars: [CGFloat] = []
    private(set) var phase: CGFloat = 0
    private var meter: VoiceLevelMeter?
    private var motionObserver: NotificationCenter.ObservationToken?
    private var readReduceMotion: (() -> Bool)?
    private lazy var microphone = NSImage(systemSymbolName: "mic", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor]))
    private lazy var sparkle = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(paletteColors: [.systemIndigo]))

    isolated
    deinit {
        timer?.invalidate()
    }

    func show(
        _ activity: VoiceActivity,
        reduceMotion: @autoclosure @escaping () -> Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    ) {
        reset()
        isHidden = false
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        needsDisplay = true
        switch activity {
        case .recording(let source):
            meter = source
            setAccessibilityLabel("等待音频输入")
        case .polishing:
            setAccessibilityLabel("正在润色")
        }
        readReduceMotion = reduceMotion
        let workspace = NSWorkspace.shared
        motionObserver = workspace.notificationCenter.addObserver(
            of: workspace, for: .accessibilityDisplayOptionsDidChange
        ) { [weak self] _ in
            self?.updateMotion()
        }
        updateMotion()
    }

    private func updateMotion() {
        guard let motionObserver, let readReduceMotion else { return }
        let reduceMotion = readReduceMotion()
        guard motionObserver == self.motionObserver else { return }
        let interval = reduceMotion ? 0.2 : 1.0 / 24
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        timer = nil
        if reduceMotion && meter == nil { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            let source = ObjectIdentifier(timer)
            MainActor.assumeIsolated {
                guard let current = self.timer, ObjectIdentifier(current) == source else { return }
                self.refresh(reduceMotion: reduceMotion)
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func hide() {
        reset()
        isHidden = true
        setAccessibilityLabel(nil)
    }

    private func reset() {
        motionObserver = nil
        readReduceMotion = nil
        timer?.invalidate()
        timer = nil
        meter = nil
        bars.removeAll(keepingCapacity: true)
        phase = 0
    }

    private func refresh(reduceMotion: Bool) {
        if let meter {
            guard let level = meter.takeLevel() else { return }
            if !bars.isEmpty && bars.allSatisfy({ $0 == level }) { return }
            if bars.isEmpty || reduceMotion {
                bars = Array(repeating: reduceMotion ? level : 0, count: 7)
            }
            bars.removeLast()
            bars.insert(level, at: 0)
            let label = level == 0 ? "录音中，静音" : "录音中，检测到声音"
            if accessibilityLabel() != label { setAccessibilityLabel(label) }
        } else {
            phase += 2 * .pi / 48
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if meter == nil {
            drawPolishing()
        } else if bars.isEmpty {
            let rect = NSRect(x: bounds.midX - 6, y: bounds.midY - 8, width: 12, height: 16)
            microphone?.draw(in: rect)
        } else {
            drawWaveform()
        }
    }

    private func drawWaveform() {
        for offset in -6...6 {
            let distance = abs(offset)
            let weight = 1 - CGFloat(distance) * 0.08
            let height = 3 + 16 * bars[distance] * weight
            let rect = NSRect(x: bounds.midX + CGFloat(offset) * 5 - 1.5, y: bounds.midY - height / 2,
                              width: 3, height: height)
            NSColor.systemBlue.withAlphaComponent(weight).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    private func drawPolishing() {
        for offset in -1...1 {
            let wave = cos(phase - CGFloat(offset) * 2)
            let side = (offset == 0 ? 16 : 10) * (1 + wave * 0.16)
            let rect = NSRect(x: bounds.midX + CGFloat(offset) * 17 - side / 2,
                              y: bounds.midY - side / 2, width: side, height: side)
            sparkle?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.75 + wave * 0.25)
        }
    }
}
