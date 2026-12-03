import Foundation
import InkFlowUpdate
import os

package nonisolated func askHelper(_ connection: NSXPCConnection, _ file: FileHandle, _ signature: String,
                       _ completion: @escaping @MainActor (IFHelperReply) -> Void) {
    nonisolated(unsafe) let connection = connection
    connection.remoteObjectInterface = NSXPCInterface(with: IFUpdaterProtocol.self)
    let answered = OSAllocatedUnfairLock(initialState: false)
    let answer: @Sendable (IFHelperReply) -> Void = { reply in
        guard answered.withLock({ taken in defer { taken = true }
            return !taken }) else { return }
        connection.invalidate()
        DispatchQueue.main.async { MainActor.assumeIsolated { completion(reply) } }
    }
    connection.interruptionHandler = { @Sendable in answer(.unreachable) }
    connection.invalidationHandler = { @Sendable in answer(.unreachable) }
    connection.resume()
    let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable _ in
        answer(.unreachable)
    } as? any IFUpdaterProtocol
    guard let proxy else { return answer(.unreachable) }
    proxy.install(file, signature: signature) { @Sendable message in
        answer(message == nil ? .installed : .refused)
    }
}
