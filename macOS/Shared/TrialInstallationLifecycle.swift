import AppKit
import Darwin

package enum IFAtomicAppReplacement {
    package static func replace(candidate: URL, target: URL) throws {
        let flags = UInt32(FileManager.default.fileExists(atPath: target.path) ? RENAME_SWAP : RENAME_EXCL)
        guard renameatx_np(AT_FDCWD, candidate.path, AT_FDCWD, target.path, flags) == 0 else {
            throw IFInputError.api("Atomic application replacement", errno)
        }
    }
}

@MainActor package protocol IFInstallationProcess {
    var processIdentifier: pid_t { get }
    var isTerminated: Bool { get }
    func terminate() -> Bool
}

extension NSRunningApplication: IFInstallationProcess {}

package enum IFInstallationTerminationError: Error {
    case declined(pid_t)
    case timeout
}

@MainActor package enum IFInstallationProcessLifecycle {
    package static let terminationTimeout: Duration = .seconds(10)

    package static func hasExited(applicationTerminated: Bool, processID: pid_t,
                                  probe: (pid_t) -> Int32 = { pid in
                                      Darwin.kill(pid, 0) == 0 ? 0 : errno
                                  }) -> Bool {
        if applicationTerminated { return true }
        guard processID > 0 else { return false }
        return probe(processID) == ESRCH
    }

    private static func hasExited(_ process: any IFInstallationProcess) -> Bool {
        hasExited(applicationTerminated: process.isTerminated, processID: process.processIdentifier)
    }

    package static func terminate(_ processes: [any IFInstallationProcess],
                                  timeout: Duration = terminationTimeout) async throws {
        for process in processes where !hasExited(process) {
            guard process.terminate() || hasExited(process) else {
                throw IFInstallationTerminationError.declined(process.processIdentifier)
            }
        }
        let deadline = ContinuousClock.now + timeout
        while processes.contains(where: { !hasExited($0) }) {
            guard ContinuousClock.now < deadline else { throw IFInstallationTerminationError.timeout }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

struct IFTrialInstallationState: Codable {
    let target: String
    let build: String
    let enabledIDs: [String]
    let selectedID: String
    let oldPIDs: [Int32]
    let firstInstall: Bool
}

struct IFTrialFinish {
    let pid: Int32
    let confirmed: Bool
}

@MainActor protocol IFTrialProcessOperations {
    func installedPIDs(at target: URL) throws -> [Int32]
    func stop(_ pids: [Int32], at target: URL) async throws
    func stopStale(at target: URL) async throws
    func launchAndVerify(at target: URL, excluding: [Int32]) async throws -> Int32
}

@MainActor final class IFTrialInstallation {
    let sources: any IFInputSourceOperations
    let processes: any IFTrialProcessOperations
    let pause: @MainActor () async throws -> Void
    init(sources: any IFInputSourceOperations, processes: any IFTrialProcessOperations,
         pause: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(250)) }) {
        self.sources = sources; self.processes = processes
        self.pause = pause
    }

    private func confirms(_ predicate: (IFInputRoster) -> Bool) async throws -> Bool {
        for attempt in 0..<8 {
            if predicate(try sources.snapshot()) { return true }
            if attempt < 7 { try await pause() }
        }
        return false
    }

    private func waitForState(_ predicate: (IFInputRoster) -> Bool) async throws {
        guard try await confirms(predicate) else {
            throw IFInputError.unavailable("input-source state not confirmed after bounded retry")
        }
    }

    private func currentPIDs(at target: URL) throws -> [Int32] {
        do { return try processes.installedPIDs(at: target) }
        catch IFInputError.unavailable(let message) {
            throw IFInputError.unavailable("\(message); installation unchanged")
        }
    }

    func prepare(target: URL, build: String) async throws -> IFTrialInstallationState {
        let roster = try sources.snapshot()
        let ids = [IFInputIdentity.bundleID, IFInputIdentity.modeID]
        let pids = try currentPIDs(at: target)
        let state = IFTrialInstallationState(target: target.path, build: build,
            enabledIDs: ids.filter { roster.isEnabled($0) }, selectedID: roster.selectedID, oldPIDs: pids,
            firstInstall: roster.installed.isEmpty && pids.isEmpty)
        do {
            if ids.contains(roster.selectedID) {
                guard let fallback = roster.enabled.first(where: {
                    $0.bundleID != IFInputIdentity.bundleID && $0.enabled && $0.selectable && $0.ascii
                }) else { throw IFInputError.unavailable("enabled ASCII fallback; installation not changed") }
                try sources.select(fallback.id)
                try await waitForState { $0.selectedID == fallback.id }
            }
            try await processes.stop(pids, at: target)
            guard try currentPIDs(at: target).isEmpty else {
                throw IFInputError.unavailable("old process restarted before replacement")
            }
            return state
        } catch {
            try? sources.select(roster.selectedID)
            throw error
        }
    }

    func finish(target: URL, state: IFTrialInstallationState, installedBuild: String) async throws -> IFTrialFinish {
        guard state.target == target.path, state.build == installedBuild else {
            throw IFInputError.unavailable("installed target/build differs from prepared candidate")
        }
        try sources.register(at: target)
        try await waitForState { $0.source(IFInputIdentity.modeID) != nil }
        let first = state.firstInstall
        let ids = first ? [IFInputIdentity.bundleID, IFInputIdentity.modeID] : state.enabledIDs
        let selectedID = first ? IFInputIdentity.modeID : state.selectedID
        var confirmed = true
        for id in ids where confirmed {
            if !(try sources.snapshot().isEnabled(id)) { try sources.enable(id) }
            confirmed = try await confirms { $0.isEnabled(id) }
        }
        try await processes.stopStale(at: target)
        let pid = try await processes.launchAndVerify(at: target, excluding: state.oldPIDs)
        if confirmed {
            try sources.select(selectedID)
            confirmed = try await confirms { roster in
                ids.allSatisfy { roster.isEnabled($0) } && roster.selectedID == selectedID
            }
        }
        guard try processes.installedPIDs(at: target).contains(pid) else {
            throw IFInputError.unavailable("new process exited before verification")
        }
        return IFTrialFinish(pid: pid, confirmed: confirmed)
    }
}

@MainActor protocol IFTrialInstalledProcess: IFInstallationProcess {
    var executableURL: URL? { get }
    var bundleURL: URL? { get }
    var isFinishedLaunching: Bool { get }
}

extension NSRunningApplication: IFTrialInstalledProcess {}

@MainActor package final class IFTrialSystemProcesses: IFTrialProcessOperations {
    private let application: (pid_t) -> (any IFTrialInstalledProcess)?
    private let installedApplications: () -> [any IFTrialInstalledProcess]
    private let terminationTimeout: Duration
    private let launchTimeout: Duration
    private let holdTime: Duration
    private let launch: ((URL) async throws -> Int32)?
    private let processPath: (pid_t) -> String?
    private let legacy: URL?

    init(legacy: URL? = nil, application: @escaping (pid_t) -> (any IFTrialInstalledProcess)? = {
        NSRunningApplication(processIdentifier: $0)
    }, installedApplications: @escaping () -> [any IFTrialInstalledProcess] = {
        NSRunningApplication.runningApplications(withBundleIdentifier: IFInputIdentity.bundleID)
    }, processPath: @escaping (pid_t) -> String? = { IFTrialSystemProcesses.executablePath($0) },
       terminationTimeout: Duration = IFInstallationProcessLifecycle.terminationTimeout,
       launchTimeout: Duration = .seconds(15), holdTime: Duration = .seconds(5),
       launch: ((URL) async throws -> Int32)? = nil) {
        self.launch = launch
        self.legacy = legacy
        self.launchTimeout = launchTimeout
        self.holdTime = holdTime
        self.processPath = processPath
        self.application = application
        self.installedApplications = installedApplications
        self.terminationTimeout = terminationTimeout
    }

    package convenience init() { self.init(legacy: nil) }

    nonisolated package static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func owns(path: String, target: URL) -> Bool {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        let targetPath = target.standardizedFileURL.path
        if normalized == targetPath || normalized == targetPath + "/Contents/MacOS/InkFlow" { return true }
        let parent = target.deletingLastPathComponent().standardizedFileURL.path + "/"
        guard normalized.hasPrefix(parent) else { return false }
        let parts = normalized.dropFirst(parent.count).split(separator: "/").map(String.init)
        guard let stage = parts.first, stage.hasPrefix(".inkflow-install."), stage.count > ".inkflow-install.".count else { return false }
        let rest = Array(parts.dropFirst())
        return ["previous", "InkFlow.app"].contains { rest == [$0] || rest == [$0, "Contents", "MacOS", "InkFlow"] }
    }

    static func ownsRunningProcess(executablePath: String?, cachedPath: String?, target: URL) -> Bool? {
        if let executablePath { return owns(path: executablePath, target: target) }
        if let cachedPath { return owns(path: cachedPath, target: target) }
        return nil
    }

    private func owned(_ path: String, target: URL) -> Bool {
        Self.owns(path: path, target: target) || legacy.map { Self.owns(path: path, target: $0) } == true
    }

    package func installedPIDs(at target: URL) throws -> [Int32] {
        var pids: [Int32] = []
        for app in installedApplications() where !IFInstallationProcessLifecycle.hasExited(
            applicationTerminated: app.isTerminated, processID: app.processIdentifier
        ) {
                if let path = processPath(app.processIdentifier) {
                    if owned(path, target: target) { pids.append(app.processIdentifier) }
                    continue
                }
                guard let cached = app.executableURL ?? app.bundleURL else {
                    throw IFInputError.unavailable("cannot identify InkFlow process \(app.processIdentifier)")
                }
                if owned(cached.path, target: target) { pids.append(app.processIdentifier) }
        }
        return pids
    }

    package func stop(_ pids: [Int32], at target: URL) async throws {
        var apps: [any IFTrialInstalledProcess] = []
        for pid in pids {
            guard let app = application(pid) else {
                if IFInstallationProcessLifecycle.hasExited(applicationTerminated: false, processID: pid) { continue }
                throw IFInputError.unavailable("cannot identify InkFlow process \(pid); installation unchanged")
            }
            if IFInstallationProcessLifecycle.hasExited(applicationTerminated: app.isTerminated, processID: pid) { continue }
            let cachedPath = (app.executableURL ?? app.bundleURL)?.path
            let live = processPath(pid)
            let owners = [target] + (legacy.map { [$0] } ?? [])
            guard owners.contains(where: {
                Self.ownsRunningProcess(executablePath: live, cachedPath: cachedPath, target: $0) == true
            }) else {
                throw IFInputError.unavailable("process \(pid) identity changed before termination; installation unchanged")
            }
            apps.append(app)
        }
        try await terminate(apps, unchanged: true)
    }

    package func stopStale(at target: URL) async throws {
        let expected = target.appendingPathComponent("Contents/MacOS/InkFlow").standardizedFileURL.path
        let stale = installedApplications().filter { app in
            !IFInstallationProcessLifecycle.hasExited(applicationTerminated: app.isTerminated,
                                                      processID: app.processIdentifier)
                && processPath(app.processIdentifier) != expected
        }
        try await terminate(stale, unchanged: false)
    }

    private func terminate(_ apps: [any IFTrialInstalledProcess], unchanged: Bool) async throws {
        let suffix = unchanged ? "; installation unchanged" : ""
        do {
            try await IFInstallationProcessLifecycle.terminate(apps, timeout: terminationTimeout)
        } catch IFInstallationTerminationError.declined(let pid) {
            throw IFInputError.unavailable("process \(pid) declined normal termination\(suffix)")
        } catch IFInstallationTerminationError.timeout {
            throw IFInputError.unavailable("normal termination timed out\(suffix)")
        }
    }

    package func launchAndVerify(at target: URL, excluding: [Int32]) async throws -> Int32 {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        let app = try await NSWorkspace.shared.openApplication(at: target, configuration: configuration)
        try await Task.sleep(for: .milliseconds(500))
        let expected = target.appendingPathComponent("Contents/MacOS/InkFlow").standardizedFileURL.path
        guard !app.isTerminated, !excluding.contains(app.processIdentifier),
              Self.executablePath(app.processIdentifier) == expected else {
            throw IFInputError.unavailable("fresh installed executable could not be verified")
        }
        return app.processIdentifier
    }

    package func verifyStarted(_ pid: Int32) async throws {
        guard let app = application(pid) else {
            throw IFInputError.unavailable("cannot identify InkFlow process \(pid)")
        }
        func ensureRunning() throws {
            if IFInstallationProcessLifecycle.hasExited(applicationTerminated: app.isTerminated, processID: pid) {
                throw IFInputError.unavailable("InkFlow process \(pid) exited after it started")
            }
        }
        let clock = SuspendingClock()
        let launchDeadline = clock.now + launchTimeout
        while true {
            try ensureRunning()
            if app.isFinishedLaunching { break }
            guard clock.now < launchDeadline else {
                throw IFInputError.unavailable("InkFlow process \(pid) did not finish launching")
            }
            try await Task.sleep(for: .milliseconds(100), clock: clock)
        }
        let holdDeadline = clock.now + holdTime
        while clock.now < holdDeadline {
            try await Task.sleep(for: .milliseconds(100), clock: clock)
            try ensureRunning()
        }
    }

    package func startAndVerify(at target: URL) async throws {
        var checked: Int32?
        do {
            let pid = try await launchOne(at: target)
            checked = pid
            try await verifyStarted(pid)
        } catch {
            let others = ((try? installedPIDs(at: target)) ?? []).filter { $0 != checked }
            guard let other = others.first else { throw error }
            try await verifyStarted(other)
        }
    }

    private func launchOne(at target: URL) async throws -> Int32 {
        if let launch { return try await launch(target) }
        return try await launchAndVerify(at: target, excluding: [])
    }
}
