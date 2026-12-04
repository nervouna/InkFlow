import Darwin
import Foundation
import InkFlowInputSources
import InkFlowUpdate

func refuse(_ message: String) -> Never {
    IFUpdateLog.refuse(message)
    exit(1)
}

@MainActor func runSessionStep(_ step: String) async throws {
    let processes = IFTrialSystemProcesses()
    let target = IFRegisterInputSourceBootstrap.installedTarget
    if step == "--quit" {
        try await processes.stop(try processes.installedPIDs(at: target), at: target)
    } else {
        try await processes.stopStale(at: target)
        let pid = try await processes.launchAndVerify(at: target, excluding: [])
        try await processes.verifyStarted(pid)
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments == ["--quit"] || arguments == ["--start"] {
    guard geteuid() != 0 else { refuse("\(arguments[0]) refuses to run as root") }
    do { try await runSessionStep(arguments[0]) }
    catch { refuse("\(arguments[0]) failed: \(error)") }
    exit(0)
}
guard arguments.isEmpty else { refuse("usage: InkFlowUpdater [--quit | --start]") }
guard geteuid() == 0 else { refuse("the daemon runs as root only") }
let service = IFUpdaterService(installation: IFUpdateProduction.installation, finish: { exit(0) })
let listener = NSXPCListener(machServiceName: IFUpdateProduction.name)
listener.setConnectionCodeSigningRequirement(IFUpdateProduction.requirement)
listener.delegate = service
listener.resume()
DispatchQueue.main.asyncAfter(deadline: .now() + IFUpdateProduction.idleTimeout) { service.idle() }
IFUpdateLog.note("listening")
dispatchMain()
