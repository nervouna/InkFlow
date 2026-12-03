import Foundation
import os

package final class IFUpdaterService: NSObject, IFUpdaterProtocol, NSXPCListenerDelegate {
    private let installation: IFUpdateInstallation
    private let finish: @Sendable () -> Void
    private let claimed = OSAllocatedUnfairLock(initialState: false)

    package init(installation: IFUpdateInstallation, finish: @escaping @Sendable () -> Void) {
        self.installation = installation
        self.finish = finish
    }

    private func claim() -> Bool {
        claimed.withLock { taken in
            defer { taken = true }
            return !taken
        }
    }

    package func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: IFUpdaterProtocol.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    package func install(_ archive: FileHandle, signature: String, reply: @escaping @Sendable (String?) -> Void) {
        guard claim() else {
            IFUpdateLog.refuse("a request is already being served")
            reply("the updater serves one request per run")
            return
        }
        let connection = NSXPCConnection.current()
        reply(installation.install(archive, signature: signature))
        guard let connection else { return finish() }
        let finish = finish
        connection.scheduleSendBarrierBlock { finish() }
    }

    package func idle() {
        guard claim() else { return }
        IFUpdateLog.note("no request arrived; exiting")
        finish()
    }
}
