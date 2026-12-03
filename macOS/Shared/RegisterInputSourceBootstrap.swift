import Foundation

package enum IFRegisterInputSourceBootstrap {
    static let firstInstallInstruction = "首次安装：在系统设置 → 键盘 → 文本输入 → 编辑中添加墨流拼音（英文系统显示 InkFlow Pinyin），然后从输入菜单选择。"
    static let unconfirmedInstruction = "请在系统设置 → 键盘 → 文本输入 → 编辑中确认已添加墨流拼音（英文系统显示 InkFlow Pinyin），然后从输入菜单选择。"

    @MainActor package static func run(arguments: [String]) async {
        func fail(_ message: String, _ code: Int32) -> Never {
            FileHandle.standardError.write(Data("\(message)\n".utf8))
            exit(code)
        }
        if arguments.count >= 3, ["--prepare-update", "--commit-update", "--finish-update"].contains(arguments[2]) {
            do { try await trialUpdate(arguments) }
            catch { fail("Installation lifecycle failed: \(error)", 1) }
            return
        }
        let verify = arguments.count == 3 && arguments[2] == "--verify-enabled"
        guard arguments.count == 2 || verify else {
            fail("Usage: register-input-source /path/to/InkFlow.app [--verify-enabled]", 2)
        }
        let url = URL(fileURLWithPath: arguments[1], isDirectory: true)
        guard Bundle(url: url)?.bundleIdentifier == IFInputIdentity.bundleID else {
            fail("Unexpected input method bundle identifier.", 2)
        }
        do {
            let system = IFSystemInputSources()
            if !verify {
                try system.register(at: url)
                print("launch_services_status=0\nregistration_status=0")
            }
            let roster = try system.snapshot()
            print("registered_mode_count=\(roster.installed.filter { $0.id == IFInputIdentity.modeID }.count)")
            guard let mode = roster.source(IFInputIdentity.modeID) else {
                throw IFInputError.unavailable(IFInputIdentity.modeID)
            }
            print("mode_name=\(mode.name)\nmode_select_capable=\(mode.selectable ? 1 : 0)")
            if verify {
                let parent = roster.source(IFInputIdentity.bundleID)
                let parentEnabled = parent?.enabled == true && roster.isEnabled(IFInputIdentity.bundleID)
                let modeEnabled = mode.enabled && roster.isEnabled(IFInputIdentity.modeID)
                print("parent_enabled=\(parentEnabled ? "1" : "unconfirmed")\nmode_enabled=\(modeEnabled ? "1" : "unconfirmed")")
                guard parentEnabled && modeEnabled else { throw IFInputError.unavailable("enabled parent/mode") }
            } else {
                print("Registered only. Add InkFlow in System Settings, then run --verify-enabled. Registration does not enable or select it.")
            }
        } catch {
            fail("\(error)", 1)
        }
    }

    package static let installedTarget = URL(fileURLWithPath: "/Library/Input Methods/InkFlow.app")

    package static func isAllowedTarget(_ url: URL) -> Bool {
        url.standardizedFileURL.path == installedTarget.path
    }

    @MainActor private static func trialUpdate(_ arguments: [String]) async throws {
        let prepare = arguments[2] == "--prepare-update", commit = arguments[2] == "--commit-update"
        guard arguments.count == (prepare || commit ? 5 : 4) else {
            throw IFInputError.unavailable(
                "Usage: register-input-source target --prepare-update state.json build"
                + " | target --commit-update candidate build | target --finish-update state.json")
        }
        let target = URL(fileURLWithPath: arguments[1]).standardizedFileURL
        guard isAllowedTarget(target) else {
            throw IFInputError.unavailable("installation must target /Library/Input Methods/InkFlow.app")
        }
        if commit {
            let candidate = URL(fileURLWithPath: arguments[3])
            guard let bundle = Bundle(url: candidate), bundle.bundleIdentifier == IFInputIdentity.bundleID,
                  bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String == arguments[4] else {
                throw IFInputError.unavailable("candidate identity differs from the expected build")
            }
            try IFAtomicAppReplacement.replace(candidate: candidate, target: target)
            print("application_replaced_atomically=1")
            return
        }
        let stateURL = URL(fileURLWithPath: arguments[3])
        let legacy = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Input Methods/InkFlow.app")
        let lifecycle = IFTrialInstallation(
            sources: IFSystemInputSources(), processes: IFTrialSystemProcesses(legacy: legacy))
        if prepare {
            let build = arguments[4]
            guard !build.isEmpty else { throw IFInputError.unavailable("expected build number") }
            let state = try await lifecycle.prepare(target: target, build: build)
            try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
            print("old_processes_stopped=\(state.oldPIDs.map(String.init).joined(separator: ","))")
        } else {
            let state = try JSONDecoder().decode(IFTrialInstallationState.self, from: Data(contentsOf: stateURL))
            guard let bundle = Bundle(url: target), bundle.bundleIdentifier == IFInputIdentity.bundleID,
                  let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
                throw IFInputError.unavailable("installed candidate identity")
            }
            let result = try await lifecycle.finish(target: target, state: state, installedBuild: build)
            print("running_pid=\(result.pid)\nrunning_executable=\(target.path)/Contents/MacOS/InkFlow\ninstalled_build=\(build)")
            if state.firstInstall {
                if result.confirmed {
                    print("first_install=1\nmode_enabled_and_selected=1")
                } else {
                    print("first_install=1\nmode_enabled_and_selected=unconfirmed\n\(firstInstallInstruction)")
                }
            } else if result.confirmed {
                print("input_source_state_restored=1")
            } else {
                print("input_source_state_restored=unconfirmed\n\(unconfirmedInstruction)")
            }
        }
    }
}
