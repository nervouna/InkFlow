import Foundation
import InkFlowInputSources
import os

@objc package protocol IFUpdaterProtocol {
    func install(_ archive: FileHandle, signature: String, reply: @escaping @Sendable (String?) -> Void)
}

package enum IFUpdateLog {
    private static let logger = Logger(subsystem: IFInputIdentity.bundleID, category: "updater")
    package static func note(_ message: String) { logger.notice("\(message, privacy: .public)") }
    package static func refuse(_ message: String) { logger.error("\(message, privacy: .public)") }
}

package enum IFUpdateProduction {
    package static let name = "io.damao.inputmethod.inkflow.updater"
    package static let team = "T7976FL2LP"
    package static let target = IFRegisterInputSourceBootstrap.installedTarget.path
    package static let stage = "/Library/Application Support/" + name
    package static let owner = "root:wheel"
    package static let helper = target + "/Contents/MacOS/InkFlowUpdater"
    package static let sessionTimeout: TimeInterval = 30
    package static let idleTimeout: TimeInterval = 60
    package static let requirement = "anchor apple generic"
        + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
        + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        + " and certificate leaf[subject.OU] = \"\(team)\""
        + " and identifier \"\(IFInputIdentity.bundleID)\""

    package static var installation: IFUpdateInstallation {
        IFUpdateInstallation(
            target: target, stage: stage, owner: owner, requirement: requirement,
            sessions: .system(executable: target + "/Contents/MacOS/InkFlow", helper: helper, timeout: sessionTimeout))
    }
}
