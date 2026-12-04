import CryptoKit
import Darwin
import Foundation
import InkFlowInputSources
import Security

package struct IFUpdateRefusal: Error, CustomStringConvertible {
    package let description: String
    init(_ description: String) { self.description = description }
}

package struct IFUpdateInstallation: Sendable {
    package static let maximumArchiveSize: off_t = 256 << 20
    let target: String
    let stage: String
    let owner: String
    let requirement: String
    let sessions: IFUpdateSessions

    package init(target: String, stage: String, owner: String, requirement: String, sessions: IFUpdateSessions) {
        self.target = target
        self.stage = stage
        self.owner = owner
        self.requirement = requirement
        self.sessions = sessions
    }

    package func install(_ archive: FileHandle, signature: String) -> String? {
        do {
            try perform(archive, signature)
            IFUpdateLog.note("installed")
            return nil
        } catch {
            IFUpdateLog.refuse("\(error)")
            return "\(error)"
        }
    }

    private func perform(_ archive: FileHandle, _ signature: String) throws {
        let data = try read(archive)
        IFUpdateLog.note("read \(data.count) bytes")
        try verify(signature: signature, of: data)
        IFUpdateLog.note("archive signature verified")
        try? FileManager.default.removeItem(atPath: stage)
        guard mkdir(stage, 0o700) == 0 else { throw IFUpdateRefusal("cannot create the staging folder: \(errno)") }
        defer { removeStage() }
        let zip = stage + "/archive.zip"
        guard FileManager.default.createFile(atPath: zip, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw IFUpdateRefusal("cannot write the archive")
        }
        try run("/usr/bin/ditto", ["-x", "-k", "--norsrc", zip, stage])
        let app = stage + "/InkFlow.app"
        var info = stat()
        guard lstat(app, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw IFUpdateRefusal("the archive has no InkFlow.app directory")
        }
        try run("/usr/sbin/chown", ["-R", owner, app])
        try run("/bin/chmod", ["-R", "ug-s,go-w", app])
        IFUpdateLog.note("extracted and owned by \(owner)")
        try verifyCode(of: app)
        let new = try build(of: app), old = try build(of: target)
        guard new > old else { throw IFUpdateRefusal("build \(new) is not above the installed build \(old)") }
        IFUpdateLog.note("verified build \(new) over \(old)")
        try replace(app, build: new)
    }

    private func read(_ archive: FileHandle) throws -> Data {
        var info = stat()
        guard fstat(archive.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw IFUpdateRefusal("the archive is not a regular file")
        }
        guard info.st_size <= Self.maximumArchiveSize else { throw IFUpdateRefusal("the archive is too large") }
        return try archive.read(upToCount: Int(info.st_size)) ?? Data()
    }

    private func verify(signature: String, of data: Data) throws {
        let plist = NSDictionary(contentsOfFile: target + "/Contents/Info.plist")
        guard let key = (plist?["SUPublicEDKey"] as? String).flatMap({ Data(base64Encoded: $0) }),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
              let signature = Data(base64Encoded: signature),
              publicKey.isValidSignature(signature, for: data) else {
            throw IFUpdateRefusal("the archive signature is not valid")
        }
    }

    private func removeStage() {
        do { try FileManager.default.removeItem(atPath: stage) }
        catch { IFUpdateLog.refuse("cannot remove the staging folder: \(error)") }
    }

    private func run(_ path: String, _ arguments: [String]) throws {
        let status = ifUpdateRun(path, arguments)
        guard status == 0 else { throw IFUpdateRefusal("\(path) failed with status \(status)") }
    }

    private func verifyCode(of app: String) throws {
        var code: SecStaticCode?
        var requirementRef: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: app) as CFURL, [], &code) == errSecSuccess,
              let code,
              SecRequirementCreateWithString(requirement as CFString, [], &requirementRef) == errSecSuccess,
              let requirementRef,
              SecStaticCodeCheckValidity(code, flags, requirementRef) == errSecSuccess else {
            throw IFUpdateRefusal("the code signature does not satisfy the requirement")
        }
        IFUpdateLog.note("code signature verified")
    }

    private func build(of app: String) throws -> Int {
        let plist = NSDictionary(contentsOfFile: app + "/Contents/Info.plist")
        guard let build = (plist?["CFBundleVersion"] as? String).flatMap({ Int($0) }) else {
            throw IFUpdateRefusal("\(app) has no integer build number")
        }
        return build
    }

    private func replace(_ app: String, build: Int) throws {
        let users = sessions.users()
        IFUpdateLog.note("InkFlow runs for \(users)")
        var stopped: [uid_t] = []
        for uid in users {
            guard sessions.quit(uid) else {
                restart(stopped)
                throw IFUpdateRefusal("the session of user \(uid) did not quit")
            }
            stopped.append(uid)
            IFUpdateLog.note("quit for \(uid)")
        }
        do {
            try IFAtomicAppReplacement.replace(
                candidate: URL(fileURLWithPath: app), target: URL(fileURLWithPath: target))
        } catch {
            restart(stopped)
            throw IFUpdateRefusal("the swap failed: \(error)")
        }
        IFUpdateLog.note("swapped")
        guard restart(users) || users.isEmpty else {
            throw rollBack(app, users: users, message: "build \(build) did not start")
        }
    }

    private func rollBack(_ app: String, users: [uid_t], message: String) -> IFUpdateRefusal {
        do {
            try IFAtomicAppReplacement.replace(
                candidate: URL(fileURLWithPath: app), target: URL(fileURLWithPath: target))
        } catch {
            return IFUpdateRefusal("\(message) and the previous app could not be put back: \(error)")
        }
        IFUpdateLog.note("swapped back")
        sessions.kill(app + "/Contents/MacOS/InkFlow")
        restart(users)
        return IFUpdateRefusal("\(message); the previous app is back")
    }

    @discardableResult
    private func restart(_ users: [uid_t]) -> Bool {
        var started = false
        for uid in users {
            if sessions.start(uid) {
                IFUpdateLog.note("started for \(uid)")
                started = true
            } else { IFUpdateLog.refuse("start failed for \(uid)") }
        }
        return started
    }
}
