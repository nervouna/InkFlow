import UIKit
import XCTest

@MainActor
private final class Field: NSObject, UITextDocumentProxy {
    let documentContextBeforeInput: String? = nil
    let documentContextAfterInput: String? = nil
    let documentInputMode: UITextInputMode? = nil
    let selectedText: String? = nil
    var documentIdentifier = UUID()
    var hasText: Bool { !text.isEmpty }
    var text = ""

    func insertText(_ text: String) { self.text += text }
    func deleteBackward() { if hasText { text.removeLast() } }
    func adjustTextPosition(byCharacterOffset offset: Int) { XCTFail("Unexpected edit") }
    func setMarkedText(_ markedText: String, selectedRange: NSRange) { XCTFail("Unexpected edit") }
    func unmarkText() { XCTFail("Unexpected edit") }
}

@MainActor
private final class TestKeyboard: KeyboardController {
    let field = Field()
    var access = false
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    override var textDocumentProxy: UITextDocumentProxy { field }
    override var hasFullAccess: Bool { access }
    override var needsInputModeSwitchKey: Bool { true }
    override func openChannel() async throws -> Channel { Channel(root: directory) }
}

final class KeyboardTests: XCTestCase {
    @MainActor
    func testControls() async throws {
        let scenes = UIApplication.shared.connectedScenes
        let scene = try XCTUnwrap(scenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        let keyboard = TestKeyboard()
        let directory = keyboard.directory
        defer {
            window.isHidden = true
            try? FileManager.default.removeItem(at: directory)
        }
        host.addChild(keyboard)
        let panel = try XCTUnwrap(keyboard.view)
        panel.frame = CGRect(x: 0, y: 100, width: 375, height: 234)
        host.view.addSubview(panel)
        keyboard.didMove(toParent: host)
        try await Task.sleep(for: .milliseconds(100))
        panel.layoutIfNeeded()
        let stack = try XCTUnwrap(panel.subviews.compactMap { $0 as? UIStackView }.first)
        let rows = stack.arrangedSubviews
        let status = try XCTUnwrap(rows.first as? UILabel)
        let start = try XCTUnwrap(rows.compactMap { $0 as? UIButton }.first)
        let keys = try XCTUnwrap(rows.last as? UIStackView)
        let buttons = keys.arrangedSubviews.compactMap { $0 as? UIButton }
        XCTAssertEqual(buttons.count, 4)
        XCTAssertFalse(stack.hasAmbiguousLayout)
        XCTAssertTrue(panel.bounds.contains(stack.frame))
        XCTAssertTrue(buttons.allSatisfy { !$0.isHidden && $0.bounds.height >= 40 })
        start.sendActions(for: .touchUpInside)
        XCTAssertTrue(status.text?.contains("需要完全访问") == true)
        buttons[1].sendActions(for: .touchUpInside)
        buttons[2].sendActions(for: .touchUpInside)
        XCTAssertEqual(keyboard.field.text, " \n")
        buttons[3].sendActions(for: .touchUpInside)
        XCTAssertEqual(keyboard.field.text, " ")
        keyboard.access = true
        let connection = Channel(root: directory)
        try await connection.sweep()
        let responder = Responder(channel: connection, recognize: { _ in nil },
                                  backgroundStart: { nil }, status: { _ in })
        let listener = Task { await responder.listen() }
        defer { listener.cancel() }
        start.sendActions(for: .touchUpInside)
        try await Task.sleep(for: .milliseconds(200))
        start.sendActions(for: .touchUpInside)
        XCTAssertEqual(status.text, "已停止")
        start.sendActions(for: .touchUpInside)
        try await Task.sleep(for: .seconds(3.5))
        XCTAssertEqual(keyboard.field.text, " 〔1〕", status.text ?? "Missing status")
        start.sendActions(for: .touchUpInside)
        try await Task.sleep(for: .milliseconds(200))
        keyboard.field.documentIdentifier = UUID()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(status.text?.contains("已停止") == true)
        XCTAssertEqual(keyboard.field.text, " 〔1〕", status.text ?? "Missing status")
        start.sendActions(for: .touchUpInside)
        try await Task.sleep(for: .milliseconds(200))
        keyboard.access = false
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(status.text?.contains("已停止") == true)
        XCTAssertEqual(keyboard.field.text, " 〔1〕", status.text ?? "Missing status")
    }
}
