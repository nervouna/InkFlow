import UIKit

@objc(HandoffKeyboardController)
class KeyboardController: UIInputViewController {
    private let status = UILabel()
    private let routes = UISegmentedControl(items: Route.allCases.map(\.title))
    private let lengths = UISegmentedControl(items: ["短句", "长句"])
    private let counts = UISegmentedControl(items: ["1 句", "2 句", "20 句"])
    private let start = UIButton(type: .system)
    private let globe = UIButton(type: .system)
    private var playback: Playback?
    private var task: Task<Void, Never>?
    private var visible = false

    override func viewDidLoad() {
        super.viewDidLoad()
        status.font = .preferredFont(forTextStyle: .subheadline)
        status.textAlignment = .center
        status.numberOfLines = 2
        status.adjustsFontSizeToFitWidth = true
        status.minimumScaleFactor = 0.75
        status.accessibilityIdentifier = "trial.status"
        routes.selectedSegmentIndex = 0
        lengths.selectedSegmentIndex = 0
        counts.selectedSegmentIndex = 0
        start.configuration = .filled()
        start.setTitle("发送合成样本", for: .normal)
        start.accessibilityIdentifier = "trial.start"
        start.addTarget(self, action: #selector(toggle), for: .touchUpInside)
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.accessibilityLabel = "切换键盘"
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        let keys = row([globe, key("空格", action: #selector(space)), key("换行", action: #selector(newline)),
                        key("退格", action: #selector(deleteKey))])
        let stack = UIStackView(arrangedSubviews: [status, routes, row([lengths, counts]), start, keys])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let height = view.heightAnchor.constraint(equalToConstant: 234)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height,
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            keys.heightAnchor.constraint(greaterThanOrEqualToConstant: 40)
        ])
    }

    private func row(_ views: [UIView]) -> UIStackView {
        let row = UIStackView(arrangedSubviews: views)
        row.distribution = .fillEqually
        row.spacing = 6
        return row
    }

    private func key(_ label: String, action: Selector) -> UIButton {
        let button = UIButton(configuration: .gray())
        button.setTitle(label, for: .normal)
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        visible = true
        globe.isHidden = !needsInputModeSwitchKey
        status.text = hasFullAccess ? "仅合成样本，听写请切换键盘" : "完全访问已关，可用 Apple 本地测试"
    }

    override func viewWillDisappear(_ animated: Bool) {
        visible = false
        stop()
        super.viewWillDisappear(animated)
    }

    override func textWillChange(_ textInput: UITextInput?) { stop() }
    override func selectionWillChange(_ textInput: UITextInput?) { stop() }

    @objc private func space() {
        stop()
        textDocumentProxy.insertText(" ")
    }

    @objc private func newline() {
        stop()
        textDocumentProxy.insertText("\n")
    }

    @objc private func deleteKey() {
        stop()
        textDocumentProxy.deleteBackward()
    }

    private func stop() {
        guard let task else { return }
        playback?.cancel()
        task.cancel()
        status.text = "已停止"
        setIdle()
    }

    private func setIdle() {
        task = nil
        playback = nil
        for control in [routes, lengths, counts] { control.isEnabled = true }
        start.setTitle("发送合成样本", for: .normal)
    }

    @objc private func toggle() {
        guard task == nil else {
            stop()
            return
        }
        let tap = Handoff.now
        let route = Route.allCases[routes.selectedSegmentIndex]
        let count = [1, 2, 20][counts.selectedSegmentIndex]
        let long = lengths.selectedSegmentIndex == 1
        let access = hasFullAccess
        guard access || route == .apple else {
            status.text = "共享测试需要完全访问，或切换到 Apple"
            return
        }
        let document = textDocumentProxy.documentIdentifier
        for control in [routes, lengths, counts] { control.isEnabled = false }
        start.setTitle("停止", for: .normal)
        status.text = "正在准备合成样本"
        task = Task { [self] in
            defer { if !Task.isCancelled { setIdle() } }
            do {
                let audio = try await Self.sample(long: long)
                let channel = access ? try? await openChannel() : nil
                guard !Task.isCancelled else { return }
                guard route != .probe || channel != nil else {
                    status.text = "共享目录不可用，请检查完全访问和应用群组"
                    return
                }
                let session = Playback(
                    document: document, route: route, count: count, channel: channel,
                    currentDocument: { [weak self] in
                        guard let self, visible, hasFullAccess == access else { return nil }
                        return textDocumentProxy.documentIdentifier
                    },
                    insert: { [weak self] in self?.textDocumentProxy.insertText($0) },
                    preview: { [weak self] in self?.status.text = $0 }
                )
                playback = session
                let result = try await session.play(audio, tapped: tap, recognize: ApplePass.recognize)
                guard !Task.isCancelled else { return }
                let issued = result.samples.count { $0.issued != nil }
                if result.cancelled {
                    status.text = "输入位置或权限已变化，已停止"
                } else if route == .apple {
                    status.text = "本地完成 \(issued) 句"
                } else {
                    status.text = "回传 \(result.replies)/\(count)  超时 \(result.timeouts)  上屏请求 \(issued)"
                }
            } catch {
                guard !Task.isCancelled else { return }
                if error is ApplePass.Failure || error is Playback.Failure {
                    status.text = "本地识别不可用，请检查普通话资源或切换到传输"
                } else {
                    status.text = "测试已停止，请检查样本与共享权限"
                }
            }
        }
    }

    func openChannel() async throws -> Channel {
        try await Channel.shared()
    }

    @concurrent
    private nonisolated static func sample(long: Bool) async throws -> Data {
        guard let url = Bundle(for: KeyboardController.self).url(forResource: "fixture", withExtension: "pcm") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let short = try Data(contentsOf: url)
        if !long { return short }
        var audio = Data()
        for _ in 0..<5 { audio.append(short) }
        return audio
    }
}
