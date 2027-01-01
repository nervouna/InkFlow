import Darwin
import Foundation

enum Signal: String {
    case request
    case reply
    case report

    private func descriptor(_ root: URL) throws -> Int32 {
        let path = root.appending(path: "handoff." + rawValue)
        let fd = open(path.path, O_CREAT | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        return fd
    }

    func post(in root: URL) throws {
        let fd = try descriptor(root)
        defer { close(fd) }
        var marker: UInt8 = 1
        guard write(fd, &marker, 1) == 1 else { throw CocoaError(.fileWriteUnknown) }
    }

    func notifications(in root: URL) throws -> AsyncStream<Void> {
        let fd = try descriptor(root)
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: .write, queue: .global(qos: .userInitiated)
        )
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            source.setEventHandler { continuation.yield() }
            source.setCancelHandler { close(fd) }
            continuation.onTermination = { _ in source.cancel() }
            source.activate()
            continuation.yield()
        }
    }
}
