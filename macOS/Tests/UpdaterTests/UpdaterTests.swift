import CryptoKit
import Darwin
import Foundation
import InkFlowUpdate
import Security

private struct TestFailure: Error { let message: String }
private func check(_ value: Bool, _ message: String) throws {
    if !value { throw TestFailure(message: "TEST: \(message)") }
}

private let appIdentifier = "io.damao.inputmethod.inkflow"
private let testRequirement = "identifier \"\(appIdentifier)\""

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    var all: [String] { lock.withLock { entries } }
    func add(_ entry: String) { lock.withLock { entries.append(entry) } }
}

private final class Hook: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (@Sendable () -> Void)?
    func set(_ new: @escaping @Sendable () -> Void) { lock.withLock { action = new } }
    func run() { lock.withLock { action }?() }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}

private func buildNumber(_ app: String) -> String {
    let plist = NSDictionary(contentsOfFile: app + "/Contents/Info.plist")
    return plist?["CFBundleVersion"] as? String ?? "none"
}

private func run(_ path: String, _ arguments: [String]) throws {
    let status = ifUpdateRun(path, arguments)
    try check(status == 0, "\(path) \(arguments) failed with \(status)")
}

private func makeScratch() throws -> String {
    var template = Array((NSTemporaryDirectory() + "inkflow-updater-tests.XXXXXX").utf8CString)
    guard mkdtemp(&template) != nil, let resolved = realpath(template, nil) else {
        throw TestFailure(message: "TEST: scratch directory")
    }
    defer { free(resolved) }
    return String(cString: resolved)
}

private func makeApp(_ app: String, identifier: String, build: Int, publicKey: String? = nil) throws {
    let fm = FileManager.default
    try fm.createDirectory(atPath: app + "/Contents/MacOS", withIntermediateDirectories: true)
    try fm.createDirectory(atPath: app + "/Contents/Resources", withIntermediateDirectories: true)
    var plist: [String: Any] = [
        "CFBundleIdentifier": identifier, "CFBundleVersion": String(build), "CFBundleExecutable": "InkFlow",
        "CFBundlePackageType": "APPL", "CFBundleName": "InkFlow",
    ]
    plist["SUPublicEDKey"] = publicKey
    try (plist as NSDictionary).write(to: URL(fileURLWithPath: app + "/Contents/Info.plist"))
    try Data("#!/bin/sh\n".utf8).write(to: URL(fileURLWithPath: app + "/Contents/MacOS/InkFlow"))
    try Data("build \(build)\n".utf8).write(to: URL(fileURLWithPath: app + "/Contents/Resources/shared.dat"))
    try fm.createSymbolicLink(atPath: app + "/Contents/Resources/alias", withDestinationPath: "shared.dat")
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app + "/Contents/MacOS/InkFlow")
    try fm.setAttributes([.posixPermissions: 0o666], ofItemAtPath: app + "/Contents/Resources/shared.dat")
}

private func sign(_ app: String) throws {
    try run("/usr/bin/codesign", ["--force", "--sign", "-", app])
}

private struct Fixture {
    let scratch: String
    let key = Curve25519.Signing.PrivateKey()
    let owner: String
    let group: gid_t
    let target: String
    let stage: String
    let events = Events()

    init(users: [uid_t] = [], declineQuit: uid_t? = nil,
         failStart: @escaping @Sendable (uid_t, String) -> Bool = { _, _ in false },
         requirement: String = testRequirement, onQuit: Hook = Hook(), onStart: Hook = Hook()) throws {
        scratch = try makeScratch()
        let user = String(cString: getpwuid(getuid()).pointee.pw_name)
        var groups = [gid_t](repeating: 0, count: 64)
        let count = Int(getgroups(Int32(groups.count), &groups))
        guard let second = groups.prefix(max(count, 0)).first(where: { $0 != getgid() }),
              let name = getgrgid(second) else { throw TestFailure(message: "TEST: a second group of this user") }
        group = second
        owner = user + ":" + String(cString: name.pointee.gr_name)
        target = scratch + "/Library/Input Methods/InkFlow.app"
        stage = scratch + "/Library/Application Support/io.damao.inputmethod.inkflow.updater"
        try FileManager.default.createDirectory(atPath: scratch + "/Library/Application Support",
                                                withIntermediateDirectories: true)
        let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        try makeApp(target, identifier: appIdentifier, build: 5, publicKey: publicKey)
        installation = IFUpdateInstallation(
            target: target, stage: stage, owner: owner, requirement: requirement,
            sessions: IFUpdateSessions(
                users: { users },
                quit: { [events, target] uid in
                    onQuit.run()
                    events.add("quit \(uid) build \(buildNumber(target))")
                    return uid != declineQuit
                },
                start: { [events, target] uid in
                    let build = buildNumber(target)
                    events.add("start \(uid) build \(build)")
                    onStart.run()
                    return !failStart(uid, build)
                },
                kill: { [events, target, stage] path in
                    let staged = path == stage + "/InkFlow.app/Contents/MacOS/InkFlow"
                    events.add("kill \(staged ? "staged" : path) build \(buildNumber(target))")
                }))
    }

    let installation: IFUpdateInstallation

    func archive(
        identifier: String = appIdentifier, build: Int = 7, breakSeal: Bool = false, hostile: Bool = false
    ) throws -> Data {
        let directory = scratch + "/archive-\(UUID().uuidString)"
        let app = directory + "/InkFlow.app"
        try makeApp(app, identifier: identifier, build: build)
        if hostile {
            try run("/bin/chmod", ["+a", "everyone allow add_file,delete_child", app + "/Contents/MacOS"])
            try run("/bin/chmod", ["u+s", app + "/Contents/Resources/shared.dat"])
        }
        try sign(app)
        if breakSeal {
            try Data("tampered".utf8).write(to: URL(fileURLWithPath: app + "/Contents/Resources/shared.dat"))
        }
        let zip = directory + ".zip"
        try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", app, zip])
        return try Data(contentsOf: URL(fileURLWithPath: zip))
    }

    func signature(_ data: Data) throws -> String { try key.signature(for: data).base64EncodedString() }

    func request(_ data: Data, signature: String? = nil) throws -> String? {
        let file = scratch + "/request-\(UUID().uuidString).zip"
        try data.write(to: URL(fileURLWithPath: file))
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: file))
        defer { try? handle.close() }
        return installation.install(handle, signature: try signature ?? self.signature(data))
    }

    func expectRefusal(_ reply: String?, _ fragment: String, _ message: String) throws {
        try check(reply?.contains(fragment) == true, "\(message): reply \(String(describing: reply))")
        try check(buildNumber(target) == "5", "\(message): installed app changed")
        try check(events.all.allSatisfy { !$0.contains("build 7") }, "\(message): a session saw the new app")
        try check(!FileManager.default.fileExists(atPath: stage), "\(message): staging folder left")
    }
}

@main struct UpdaterTests {
    static func validInstallation() throws {
        let fixture = try Fixture(users: [501, 502])
        defer { try? FileManager.default.removeItem(atPath: fixture.scratch) }
        try check(try fixture.request(try fixture.archive()) == nil, "valid higher build installs")
        try check(buildNumber(fixture.target) == "7", "new build in place")
        let order = ["quit 501 build 5", "quit 502 build 5", "start 501 build 7", "start 502 build 7"]
        try check(fixture.events.all == order, "quit, swap, start for every user: \(fixture.events.all)")
        try check(!FileManager.default.fileExists(atPath: fixture.stage), "staging folder removed")
        let paths = [fixture.target] + (FileManager.default.subpaths(atPath: fixture.target) ?? []).map {
            fixture.target + "/" + $0
        }
        try check(paths.count > 5, "the installed app has files")
        for path in paths {
            var info = stat()
            try check(lstat(path, &info) == 0, "lstat \(path)")
            try check(info.st_uid == getuid() && info.st_gid == fixture.group, "owner and group of \(path)")
            try check(info.st_mode & 0o022 == 0, "group or others can write \(path)")
        }
        let shared = fixture.target + "/Contents/Resources/shared.dat"
        try check((try FileManager.default.attributesOfItem(atPath: shared))[.posixPermissions] as? Int == 0o644,
                  "world-writable file in the archive was made 644")
    }

    static func hasACL(_ path: String) -> Bool { acl_get_link_np(path, ACL_TYPE_EXTENDED) != nil }

    static func archivedPrivileges() throws {
        let fixture = try Fixture(users: [501])
        defer { try? FileManager.default.removeItem(atPath: fixture.scratch) }
        let data = try fixture.archive(hostile: true)
        let plain = fixture.scratch + "/plain"
        let zip = fixture.scratch + "/plain.zip"
        try data.write(to: URL(fileURLWithPath: zip))
        try run("/usr/bin/ditto", ["-x", "-k", zip, plain])
        try check(hasACL(plain + "/InkFlow.app/Contents/MacOS"), "the archive carries the ACL")
        try check(try fixture.request(data) == nil, "archive with an ACL and a setuid bit installs")
        let installed = (FileManager.default.subpaths(atPath: fixture.target) ?? []).map { fixture.target + "/" + $0 }
        for path in [fixture.target] + installed {
            var info = stat()
            try check(lstat(path, &info) == 0, "lstat \(path)")
            try check(!hasACL(path), "ACL on \(path)")
            try check(info.st_mode & (S_ISUID | S_ISGID) == 0, "setuid or setgid on \(path)")
        }
    }

    static func refusals() throws {
        let fixture = try Fixture(users: [501])
        defer { try? FileManager.default.removeItem(atPath: fixture.scratch) }
        let data = try fixture.archive()
        var changed = data
        changed[changed.count / 2] ^= 1
        try fixture.expectRefusal(try fixture.request(changed, signature: try fixture.signature(data)),
                                  "signature", "changed byte")
        let other = try Curve25519.Signing.PrivateKey().signature(for: data).base64EncodedString()
        try fixture.expectRefusal(try fixture.request(data, signature: other), "signature", "other key")
        try fixture.expectRefusal(try fixture.request(data, signature: ""), "signature", "no signature")
        try fixture.expectRefusal(try fixture.request(data, signature: "not base64!"), "signature", "garbled signature")

        let big = fixture.scratch + "/big.zip"
        try check(FileManager.default.createFile(atPath: big, contents: nil), "create big file")
        let bigHandle = try FileHandle(forUpdating: URL(fileURLWithPath: big))
        try bigHandle.truncate(atOffset: UInt64(IFUpdateInstallation.maximumArchiveSize) + 1)
        let oversized = fixture.installation.install(bigHandle, signature: "")
        try fixture.expectRefusal(oversized, "too large", "oversized archive")
        try bigHandle.close()

        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: data.prefix(64))
        let piped = fixture.installation.install(pipe.fileHandleForReading, signature: try fixture.signature(data))
        try fixture.expectRefusal(piped, "regular file", "pipe")
        try pipe.fileHandleForWriting.close()

        try fixture.expectRefusal(try fixture.request(try fixture.archive(build: 5)), "not above", "same build")
        try fixture.expectRefusal(try fixture.request(try fixture.archive(build: 4)), "not above", "lower build")
        try fixture.expectRefusal(try fixture.request(try fixture.archive(identifier: "io.damao.inputmethod.other")),
                                  "code signature", "another identifier")
        try fixture.expectRefusal(try fixture.request(try fixture.archive(breakSeal: true)),
                                  "code signature", "broken seal")
        try check(fixture.events.all.isEmpty, "no session was touched by a refusal: \(fixture.events.all)")
    }

    static func archiveShapes() throws {
        let fixture = try Fixture(users: [501])
        defer { try? FileManager.default.removeItem(atPath: fixture.scratch) }
        let directory = fixture.scratch + "/shape"
        try makeApp(directory + "/real/InkFlow.app", identifier: appIdentifier, build: 7)
        try sign(directory + "/real/InkFlow.app")
        try FileManager.default.createSymbolicLink(
            atPath: directory + "/InkFlow.app", withDestinationPath: "real/InkFlow.app")
        let linked = directory + "/linked.zip"
        try run("/bin/sh", ["-c", "cd '\(directory)' && /usr/bin/zip -q -y -r '\(linked)' real InkFlow.app"])
        try fixture.expectRefusal(try fixture.request(try Data(contentsOf: URL(fileURLWithPath: linked))),
                                  "no InkFlow.app directory", "InkFlow.app as a symlink")
        let renamed = fixture.scratch + "/Other.app"
        try makeApp(renamed, identifier: appIdentifier, build: 7)
        try sign(renamed)
        let zip = fixture.scratch + "/other.zip"
        try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", renamed, zip])
        try fixture.expectRefusal(try fixture.request(try Data(contentsOf: URL(fileURLWithPath: zip))),
                                  "no InkFlow.app directory", "archive without InkFlow.app")
        try check(fixture.events.all.isEmpty, "no session was touched: \(fixture.events.all)")
    }

    static func nothingBeforeSignature() throws {
        let fixture = try Fixture(users: [501])
        defer { try? FileManager.default.removeItem(atPath: fixture.scratch) }
        try FileManager.default.createDirectory(atPath: fixture.stage, withIntermediateDirectories: true)
        let marker = fixture.stage + "/marker"
        try Data("leftover".utf8).write(to: URL(fileURLWithPath: marker))
        let data = try fixture.archive()
        var changed = data
        changed[changed.count / 2] ^= 1
        let reply = try fixture.request(changed, signature: try fixture.signature(data))
        try check(reply?.contains("signature") == true, "bad signature refused")
        try check(FileManager.default.fileExists(atPath: marker), "the staging folder is untouched before the check")
    }

    static func leftoverStage() throws {
        let fixture = try Fixture(users: [501])
        defer { try? FileManager.default.removeItem(atPath: fixture.scratch) }
        try FileManager.default.createDirectory(
            atPath: fixture.stage + "/old/deeper", withIntermediateDirectories: true)
        try Data("leftover".utf8).write(to: URL(fileURLWithPath: fixture.stage + "/InkFlow.app"))
        try check(try fixture.request(try fixture.archive()) == nil, "a leftover staging folder does not stop it")
        try check(buildNumber(fixture.target) == "7", "installed despite the leftover")
        try check(!FileManager.default.fileExists(atPath: fixture.stage), "staging folder removed")
    }

    static func sessionOutcomes() throws {
        let declined = try Fixture(users: [501, 502], declineQuit: 502)
        defer { try? FileManager.default.removeItem(atPath: declined.scratch) }
        try declined.expectRefusal(try declined.request(try declined.archive()), "did not quit", "declined quit")
        try check(declined.events.all == ["quit 501 build 5", "quit 502 build 5", "start 501 build 5"],
                  "a declined quit starts the stopped sessions again: \(declined.events.all)")

        let rolled = try Fixture(users: [501, 502], failStart: { _, build in build == "7" })
        defer { try? FileManager.default.removeItem(atPath: rolled.scratch) }
        let reply = try rolled.request(try rolled.archive())
        try check(reply?.contains("build 7 did not start; the previous app is back") == true,
                  "the reply names the build: \(String(describing: reply))")
        try check(buildNumber(rolled.target) == "5", "the previous app is back")
        try check(!FileManager.default.fileExists(atPath: rolled.stage), "staging folder removed after the rollback")
        let order = ["quit 501 build 5", "quit 502 build 5", "start 501 build 7", "start 502 build 7",
                     "kill staged build 5", "start 501 build 5", "start 502 build 5"]
        try check(rolled.events.all == order, "swap back, kill, start the previous app: \(rolled.events.all)")

        for failing: uid_t in [501, 502] {
            let partial = try Fixture(users: [501, 502], failStart: { uid, build in uid == failing && build == "7" })
            defer { try? FileManager.default.removeItem(atPath: partial.scratch) }
            try check(try partial.request(try partial.archive()) == nil, "one session that starts proves the build")
            try check(buildNumber(partial.target) == "7", "the new app stays when \(failing) does not start")
            let kept = ["quit 501 build 5", "quit 502 build 5", "start 501 build 7", "start 502 build 7"]
            try check(partial.events.all == kept, "both sessions are tried, nothing is killed: \(partial.events.all)")
        }

        let broken = try Fixture(users: [501, 502], failStart: { _, _ in true })
        defer { try? FileManager.default.removeItem(atPath: broken.scratch) }
        let answer = try broken.request(try broken.archive())
        try check(answer?.contains("build 7 did not start") == true, "the failure names the build")
        try check(buildNumber(broken.target) == "5", "the previous app is back although it does not start either")
        try check(broken.events.all == order, "each old app is tried once and nothing more: \(broken.events.all)")

        let stuck = Hook()
        let fixed = try Fixture(users: [501], failStart: { _, build in build == "7" }, onStart: stuck)
        defer { try? FileManager.default.removeItem(atPath: fixed.scratch) }
        let folder = fixed.scratch + "/Library/Input Methods"
        stuck.set { _ = chmod(folder, 0o555) }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        let kept = try fixed.request(try fixed.archive())
        try check(kept?.contains("build 7 did not start and") == true, "the reply names the build: \(kept ?? "")")
        try check(kept?.contains("the previous app could not be put back") == true, "the reply says so: \(kept ?? "")")
        try check(buildNumber(fixed.target) == "7", "a failed swap back keeps the new app")
        try check(fixed.events.all == ["quit 501 build 5", "start 501 build 7"], "not killed: \(fixed.events.all)")

        let plain = try Fixture(users: [], failStart: { _, _ in true })
        defer { try? FileManager.default.removeItem(atPath: plain.scratch) }
        try check(try plain.request(try plain.archive()) == nil, "no session means no start and no check")
        try check(buildNumber(plain.target) == "7" && plain.events.all.isEmpty, "not started: \(plain.events.all)")

        let swap = try Fixture(users: [501])
        defer { try? FileManager.default.removeItem(atPath: swap.scratch) }
        let parent = swap.scratch + "/Library/Input Methods"
        let data = try swap.archive()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent) }
        try swap.expectRefusal(try swap.request(data), "swap failed", "failed swap")
        try check(swap.events.all == ["quit 501 build 5", "start 501 build 5"], "failed swap: \(swap.events.all)")
    }

    static func productionRequirement() throws {
        var requirement: SecRequirement?
        let status = SecRequirementCreateWithString(IFUpdateProduction.requirement as CFString, [], &requirement)
        try check(status == errSecSuccess, "the production requirement compiles")
        let fixture = try Fixture(users: [501], requirement: IFUpdateProduction.requirement)
        defer { try? FileManager.default.removeItem(atPath: fixture.scratch) }
        try fixture.expectRefusal(try fixture.request(try fixture.archive()), "code signature",
                                  "ad hoc signature with InkFlow's identifier")
        try check(fixture.events.all.isEmpty, "no session was touched: \(fixture.events.all)")
        try check(IFUpdateProduction.requirement.contains("T7976FL2LP") && IFUpdateProduction.target
                  == "/Library/Input Methods/InkFlow.app" && IFUpdateProduction.stage
                  == "/Library/Application Support/io.damao.inputmethod.inkflow.updater", "production constants")
    }

    static func processes() throws {
        let scratch = try makeScratch()
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        var children: [Process] = []
        defer {
            for child in children {
                child.terminate()
                child.waitUntilExit()
            }
        }
        func launch(_ directory: String) throws -> String {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            let copy = directory + "/InkFlow"
            try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: copy)
            try sign(copy)
            let child = Process()
            child.executableURL = URL(fileURLWithPath: copy)
            child.arguments = ["60"]
            try child.run()
            children.append(child)
            return copy
        }
        let other = try launch(scratch + "/other")
        let wanted = scratch + "/wanted/InkFlow"
        try check(IFUpdateSessions.users(running: wanted).isEmpty, "nobody runs a path that nothing runs")
        let running = try launch(scratch + "/wanted")
        try check(running == wanted, "launched copy")
        try check(IFUpdateSessions.users(running: wanted) == [getuid()], "the user running the path is found")
        try check(IFUpdateSessions.users(running: other) == [getuid()], "the other copy is found at its own path only")
        try check(IFUpdateSessions.users(running: scratch + "/wanted/Other").isEmpty, "a name alone finds nothing")
        try check(children.allSatisfy(\.isRunning), "the copies were running while they were looked up")
        IFUpdateSessions.kill(running: wanted)
        try check(IFUpdateSessions.users(running: wanted).isEmpty, "the system kill ends the copy at the path")
        try check(IFUpdateSessions.users(running: other) == [getuid()] && children[0].isRunning,
                  "the copy at another path is left alone")
        children[1].waitUntilExit()
        try check(children[1].terminationStatus == SIGKILL, "the copy was killed")

        try check(IFUpdateSessions.command(uid: 501, helper: "/h", step: "--quit")
                  == ["asuser", "501", "/usr/bin/sudo", "-u", "#501", "-H", "/h", "--quit"], "session command")
        try check(ifUpdateRun("/usr/bin/true", []) == 0 && ifUpdateRun("/usr/bin/false", []) != 0, "exit status")
        try check(ifUpdateRun(scratch + "/missing", []) != 0, "missing tool fails")
        let began = Date()
        try check(ifUpdateRun("/bin/sleep", ["30"], timeout: 0.3) != 0 && Date().timeIntervalSince(began) < 10,
                  "a step that outlives its timeout is stopped")
    }

    static func service() throws {
        let fixture = try Fixture(users: [501])
        defer { try? FileManager.default.removeItem(atPath: fixture.scratch) }
        let finished = Counter()
        let service = IFUpdaterService(installation: fixture.installation, finish: { finished.add() })
        let listener = NSXPCListener.anonymous()
        listener.delegate = service
        listener.resume()
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: IFUpdaterProtocol.self)
        connection.resume()
        defer { connection.invalidate() }
        func call(_ data: Data) throws -> String? {
            let file = fixture.scratch + "/xpc-\(UUID().uuidString).zip"
            try data.write(to: URL(fileURLWithPath: file))
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: file))
            let done = DispatchSemaphore(value: 0)
            let result = Events()
            let proxy = connection.remoteObjectProxyWithErrorHandler {
                result.add("error \($0)")
                done.signal()
            }
            (proxy as? IFUpdaterProtocol)?.install(handle, signature: try fixture.signature(data)) {
                result.add($0 ?? "installed")
                done.signal()
            }
            try check(done.wait(timeout: .now() + 60) == .success, "the reply arrives")
            return result.all.first
        }
        let data = try fixture.archive()
        try check(try call(data) == "installed", "a request through XPC installs")
        try check(buildNumber(fixture.target) == "7", "installed through XPC")
        for _ in 0..<100 where finished.count == 0 { usleep(50_000) }
        try check(finished.count == 1, "the process finishes after its request was answered")
        try check(try call(data)?.contains("one request") == true, "a second request is refused")
        service.idle()
        usleep(200_000)
        try check(finished.count == 1, "idle never finishes a process that served a request")
        let quiet = IFUpdaterService(installation: fixture.installation, finish: { finished.add() })
        quiet.idle()
        try check(finished.count == 2, "idle finishes a process nobody asked")
    }

    static func callerGone() throws {
        let hook = Hook()
        let fixture = try Fixture(users: [501], onQuit: hook)
        defer { try? FileManager.default.removeItem(atPath: fixture.scratch) }
        let finished = Counter()
        let service = IFUpdaterService(installation: fixture.installation, finish: { finished.add() })
        let listener = NSXPCListener.anonymous()
        listener.delegate = service
        listener.resume()
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: IFUpdaterProtocol.self)
        connection.resume()
        nonisolated(unsafe) let client = connection
        hook.set { client.invalidate() }
        let data = try fixture.archive()
        let file = fixture.scratch + "/gone.zip"
        try data.write(to: URL(fileURLWithPath: file))
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: file))
        let proxy = connection.remoteObjectProxyWithErrorHandler { _ in }
        (proxy as? IFUpdaterProtocol)?.install(handle, signature: try fixture.signature(data)) { _ in }
        for _ in 0..<200 where finished.count == 0 { usleep(50_000) }
        try check(buildNumber(fixture.target) == "7", "installed although the caller quit meanwhile")
        try check(finished.count == 1, "the process finishes although the caller is gone")
    }

    static func main() throws {
        let cases: [(String, () throws -> Void)] = [
            ("valid installation", validInstallation), ("archived privileges", archivedPrivileges),
            ("refusals", refusals), ("archive shapes", archiveShapes),
            ("nothing before the signature", nothingBeforeSignature), ("leftover staging", leftoverStage),
            ("session outcomes", sessionOutcomes), ("production requirement", productionRequirement),
            ("processes", processes), ("service", service), ("caller gone", callerGone),
        ]
        for (name, body) in cases {
            do { try body() }
            catch {
                FileHandle.standardError.write(Data("FAIL \(name): \(error)\n".utf8))
                exit(1)
            }
            print("ok \(name)")
        }
        print("PASS updater: verification order, ownership, refusals, sessions, lifetime")
    }
}
