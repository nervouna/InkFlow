import AppKit
import CoreGraphics
import InkFlowRime

@MainActor
package final class IFUpdateIdleInstaller {
    package struct Environment {
        package var secondsSinceLastInput: @MainActor () -> TimeInterval
        package var inputIdle: @MainActor () -> Bool

        package init(secondsSinceLastInput: @escaping @MainActor () -> TimeInterval,
                     inputIdle: @escaping @MainActor () -> Bool) {
            self.secondsSinceLastInput = secondsSinceLastInput
            self.inputIdle = inputIdle
        }

        package static var live: Environment { Environment(
            secondsSinceLastInput: {
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
            },
            inputIdle: {
                IFEngine.allSessionsIdle && !IFEngine.personalDataSuspended && IFInputControllerVoice.personalDataIdle
                    && !NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) }
            }) }
    }

    package static let quietPeriod: TimeInterval = 600
    package static let checkInterval: TimeInterval = 60

    private let environment: Environment
    private let checksPeriodically: Bool
    private var install: (@MainActor () -> Void)?
    private var timer: Timer?

    package init(environment: Environment = .live, checksPeriodically: Bool = true) {
        self.environment = environment
        self.checksPeriodically = checksPeriodically
    }

    package var isScheduled: Bool { install != nil }

    package func schedule(_ install: @escaping @MainActor () -> Void) {
        self.install = install
        guard checksPeriodically, timer == nil else { return }
        let timer = Timer(timeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.check() }
        }
        timer.tolerance = Self.checkInterval / 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    package func cancel() {
        install = nil
        timer?.invalidate()
        timer = nil
    }

    @discardableResult
    package func check() -> Bool {
        guard let install, environment.secondsSinceLastInput() >= Self.quietPeriod,
              environment.inputIdle() else { return false }
        cancel()
        install()
        return true
    }
}
