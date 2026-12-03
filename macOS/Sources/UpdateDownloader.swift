import Foundation

package final class IFUpdateDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: IFHelperUpdates.Environment.Progress?
    private let completion: IFHelperUpdates.Environment.Finished
    private var file: FileHandle?
    private var failure: (any Error)?

    private init(_ progress: IFHelperUpdates.Environment.Progress?,
                 _ completion: @escaping IFHelperUpdates.Environment.Finished) {
        self.progress = progress
        self.completion = completion
    }

    package static func start(
        _ url: URL, _ progress: IFHelperUpdates.Environment.Progress?,
        _ completion: @escaping IFHelperUpdates.Environment.Finished
    ) -> @MainActor () -> Void {
        let session = URLSession(configuration: .ephemeral, delegate: IFUpdateDownloader(progress, completion),
                                 delegateQueue: nil)
        let task = session.downloadTask(with: url)
        task.resume()
        return { task.cancel() }
    }

    package func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                            didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                            totalBytesExpectedToWrite: Int64) {
        progress?(UInt64(bytesWritten))
    }

    package func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                            didFinishDownloadingTo location: URL) {
        do {
            if let status = (downloadTask.response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
                throw URLError(.badServerResponse)
            }
            file = try FileHandle(forReadingFrom: location)
            try FileManager.default.removeItem(at: location)
        } catch {
            failure = error
        }
    }

    package func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        session.finishTasksAndInvalidate()
        let error = error ?? failure
        let file = file
        let completion = completion
        let result: Result<FileHandle, any Error>
        if let error {
            try? file?.close()
            result = .failure(error)
        } else if let file {
            result = .success(file)
        } else {
            result = .failure(URLError(.unknown))
        }
        DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
    }
}
