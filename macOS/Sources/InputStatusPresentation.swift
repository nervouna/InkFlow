@preconcurrency import InputMethodKit

enum InputStatus: Equatable {
    case chinese
    case english
    case simplified
    case traditional
    case chinesePunctuation
    case englishPunctuation
    case voiceRecordingHold(VoiceLevelMeter), voiceRecordingToggle(VoiceLevelMeter)
    case voiceCorrecting, voiceFallback, voiceFailed
    case voiceNotReady, voiceLexiconWaiting

    var activity: VoiceActivity? {
        switch self {
        case .voiceRecordingHold(let meter), .voiceRecordingToggle(let meter): .recording(meter)
        case .voiceCorrecting: .polishing
        default: nil
        }
    }

    var title: String {
        switch self {
        case .chinese: "中文"
        case .english: "英文"
        case .simplified: "简体"
        case .traditional: "繁体"
        case .chinesePunctuation: "中文标点"
        case .englishPunctuation: "英文标点"
        case .voiceRecordingHold, .voiceRecordingToggle, .voiceCorrecting: ""
        case .voiceFallback: "润色未完成，已使用原始识别"
        case .voiceFailed: "语音未完成，已取消"
        case .voiceNotReady: "请在设置的「语音」页准备识别"
        case .voiceLexiconWaiting: "词库正在准备，请稍后重试"
        }
    }
}

@MainActor
protocol InputStatusPresenting: AnyObject {
    func present(_ status: InputStatus, client: IMKTextInput?, characterIndex: Int)
    func hide()
}

@MainActor
protocol InputStatusDisplaying: AnyObject {
    func show(_ status: InputStatus, above caretRect: NSRect)
    func showPolishingIfVisible() -> Bool
    func hide()
}

@MainActor
final class NativeInputStatusPresentation: InputStatusPresenting {
    private var panel: (any InputStatusDisplaying)?
    private var showingActivity = false
    private var revision = 0

    init(panel: (any InputStatusDisplaying)? = nil) { self.panel = panel }

    func present(_ status: InputStatus, client: IMKTextInput?, characterIndex: Int) {
        guard !showingActivity || status.activity != nil else { return }
        revision &+= 1
        let request = revision
        showingActivity = status.activity != nil
        guard let client else {
            hide()
            return
        }
        if status == .voiceCorrecting, panel?.showPolishingIfVisible() == true { return }
        let caretRect = Self.caretRect(for: client, characterIndex: characterIndex)
        guard revision == request else { return }
        guard let caretRect else {
            hide()
            return
        }
        if panel == nil { panel = InputStatusPanel() }
        panel?.show(status, above: caretRect)
    }

    func hide() {
        revision &+= 1
        showingActivity = false
        panel?.hide()
    }

    static func caretRect(for client: IMKTextInput, characterIndex: Int) -> NSRect? {
        guard characterIndex >= 0 else { return nil }
        var rect = NSRect.zero
        _ = client.attributes(forCharacterIndex: characterIndex, lineHeightRectangle: &rect)
        guard [rect.minX, rect.minY, rect.maxX, rect.maxY].allSatisfy(\.isFinite),
              rect.width >= 0, rect.height > 0 else { return nil }
        return rect
    }
}
