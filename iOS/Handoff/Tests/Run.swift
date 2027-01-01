import Foundation

@main
enum Run {
    @MainActor
    static func main() async throws {
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "--receiver" {
            let watcher = Task {
                try await Task.sleep(for: .seconds(45))
                exit(1)
            }
            await PlaybackTests.receive(root: URL(fileURLWithPath: args[2]))
            watcher.cancel()
            return
        }
        DecisionTests.run()
        try MailboxTests.run()
        try await PlaybackTests.run()
        if args.count == 2, args[1] == "--speech" {
            try await PlaybackTests.speech(url: URL(fileURLWithPath: ".build/fixture.pcm"))
        }
    }
}
