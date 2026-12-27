import AppKit
@testable import InkFlowCore
import InkFlowTestSupport

@MainActor
private final class RecordingCandidateWindow: CandidateWindow {
    var level = NSWindow.Level.mainMenu
}

extension ControllerTests {
    @MainActor static func candidateWindowLevels(settings: IFSettings) {
        let client = RecordingClient()
        let controller = InkFlowInputController(server: nil, delegate: nil, client: client,
            settings: settings, settingsWindow: IFSettingsWindowController(settings: settings))!
        let levels = controller.candidateLevels
        let row = RecordingCandidateWindow()
        let column = RecordingCandidateWindow()
        let aboveStatus = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        for level in [NSWindow.Level.normal, .floating, .screenSaver] {
            client.reportedWindowLevel = CGWindowLevel(level.rawValue)
            controller.activateServer(client)
            levels.apply(to: row)
            check(row.level == .mainMenu)
        }
        client.reportedWindowLevel = CGWindowLevel(NSWindow.Level.statusBar.rawValue)
        controller.activateServer(client)
        let reads = client.windowLevelReads
        levels.apply(to: nil)
        for window in [row, column] {
            levels.apply(to: window)
            check(window.level == aboveStatus)
            window.level = .mainMenu
            levels.apply(to: window)
            check(window.level == aboveStatus)
            levels.apply(to: window)
            levels.restore()
            check(window.level == .mainMenu)
        }
        check(client.windowLevelReads == reads)
        levels.apply(to: row)
        row.level = .popUpMenu
        levels.restore()
        check(row.level == .popUpMenu)
        levels.apply(to: row)
        check(row.level == .popUpMenu)
        row.level = .mainMenu
        client.reportedWindowLevel = 0
        client.testBundleID = "com.openai.sky.app"
        controller.activateServer(client)
        levels.apply(to: row)
        check(row.level == aboveStatus)
        levels.apply(to: column)
        check(row.level == .mainMenu && column.level == aboveStatus)
        controller.deactivateServer(client)
        check(column.level == .mainMenu)
        client.testBundleID = "com.openai.chat"
        controller.activateServer(client)
        levels.apply(to: column)
        check(column.level == .mainMenu)
        client.reportedWindowLevel = CGWindowLevel(NSWindow.Level.popUpMenu.rawValue)
        controller.activateServer(client)
        levels.apply(to: row)
        check(row.level.rawValue == NSWindow.Level.popUpMenu.rawValue + 1)
        let other = RecordingClient()
        client.reportedWindowLevel = CGWindowLevel(NSWindow.Level.statusBar.rawValue)
        client.onWindowLevel = { controller.activateServer(other) }
        controller.activateServer(client)
        client.onWindowLevel = nil
        levels.apply(to: row)
        check(row.level == .mainMenu)
        print("PASS candidate window levels: menu clients, Dot, refresh, restoration and reentrant activation")
    }
}
