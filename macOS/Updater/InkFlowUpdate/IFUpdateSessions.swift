import Darwin
import Foundation
import InkFlowInputSources

package func ifUpdateRun(_ path: String, _ arguments: [String], timeout: TimeInterval? = nil) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return -1 }
    let pid = process.processIdentifier
    if let timeout {
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
    process.waitUntilExit()
    return process.terminationStatus
}

package struct IFUpdateSessions: Sendable {
    package let users: @Sendable () -> [uid_t]
    package let quit: @Sendable (uid_t) -> Bool
    package let start: @Sendable (uid_t) -> Bool

    package init(users: @escaping @Sendable () -> [uid_t], quit: @escaping @Sendable (uid_t) -> Bool,
                 start: @escaping @Sendable (uid_t) -> Bool) {
        self.users = users
        self.quit = quit
        self.start = start
    }

    package static func users(running executable: String) -> [uid_t] {
        var pids = [pid_t](repeating: 0, count: 16384)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var found = Set<uid_t>()
        for pid in pids.prefix(max(Int(count), 0)) where IFTrialSystemProcesses.executablePath(pid) == executable {
            var info = proc_bsdinfo()
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 {
                found.insert(info.pbi_uid)
            }
        }
        return found.sorted()
    }

    package static func command(uid: uid_t, helper: String, step: String) -> [String] {
        ["asuser", "\(uid)", "/usr/bin/sudo", "-u", "#\(uid)", "-H", helper, step]
    }

    package static func system(executable: String, helper: String, timeout: TimeInterval) -> IFUpdateSessions {
        @Sendable func step(_ uid: uid_t, _ flag: String) -> Bool {
            let arguments = command(uid: uid, helper: helper, step: flag)
            return ifUpdateRun("/bin/launchctl", arguments, timeout: timeout) == 0
        }
        return IFUpdateSessions(
            users: { users(running: executable) }, quit: { step($0, "--quit") }, start: { step($0, "--start") })
    }
}
