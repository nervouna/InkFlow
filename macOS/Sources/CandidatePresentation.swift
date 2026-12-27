@preconcurrency import InputMethodKit
import ObjectiveC
import InkFlowNative

@MainActor
protocol CandidateWindow: AnyObject {
    var level: NSWindow.Level { get set }
}

extension NSWindow: CandidateWindow {}

@MainActor
final class CandidateWindowLevels {
    private var target: NSWindow.Level?
    private weak var raised: (any CandidateWindow)?
    private var original = NSWindow.Level.normal

    nonisolated init() {}

    func reset() {
        restore()
        target = nil
    }

    func configure(level: Int, bundleID: String?) {
        let floor = bundleID == "com.openai.sky.app" ? NSWindow.Level.statusBar.rawValue : 0
        let client = max(level, floor)
        guard client >= NSWindow.Level.mainMenu.rawValue, client <= NSWindow.Level.popUpMenu.rawValue else { return }
        target = NSWindow.Level(rawValue: client + 1)
    }

    func apply(to candidate: @autoclosure () -> (any CandidateWindow)?) {
        guard let target, let window = candidate() else { return }
        if raised !== window { restore() }
        let current = window.level
        guard current.rawValue < target.rawValue else { return }
        original = current
        raised = window
        window.level = target
    }

    func restore() {
        if let raised, raised.level == target { raised.level = original }
        raised = nil
    }
}

@MainActor
protocol CandidatePresentation: AnyObject {
    var candidatesVisible: Bool { get }
    func refreshCandidates(_ candidates: [String], highlight: Int)
    func hideCandidates()
}

@MainActor
final class NativeCandidatePresentation: CandidatePresentation {
    private weak var panel: IMKCandidates?

    private let levels: CandidateWindowLevels

    init(panel: IMKCandidates, levels: CandidateWindowLevels) {
        self.panel = panel
        self.levels = levels
    }

    var candidatesVisible: Bool { panel?.isVisible() ?? false }

    func refreshCandidates(_ candidates: [String], highlight: Int) {
        guard let panel else { return }
        panel.update()
        guard !candidates.isEmpty else {
            hideCandidates()
            return
        }
        let index = min(max(0, highlight), candidates.count - 1)
        panel.selectCandidate(withIdentifier: panel.candidateStringIdentifier(candidates[index]))
        panel.show(kIMKLocateCandidatesBelowHint)
        levels.apply(to: IFCandidateWindow(panel))
    }

    func hideCandidates() {
        panel?.hide()
        levels.restore()
    }
}

@MainActor
final class NativeCandidateLifetime {
    private final class WeakOwner {
        weak var value: NativeCandidateLifetime?
        init(_ value: NativeCandidateLifetime) { self.value = value }
    }
    private static var associationKey: UInt8 = 0
    private var latestPanel: IMKCandidates?

    init(server: IMKServer) {
        precondition(Self.owner(for: server) == nil, "One candidate lifetime per server")
        objc_setAssociatedObject(server, &Self.associationKey, WeakOwner(self), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private static func owner(for server: IMKServer) -> NativeCandidateLifetime? {
        (objc_getAssociatedObject(server, &associationKey) as? WeakOwner)?.value
    }

    static func retainLatest(_ panel: IMKCandidates, server: IMKServer) {
        guard let owner = owner(for: server) else {
            preconditionFailure("Create the candidate lifetime before input controllers")
        }
        owner.latestPanel = panel
    }
}
