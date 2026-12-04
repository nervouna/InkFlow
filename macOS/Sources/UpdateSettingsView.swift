import SwiftUI

struct UpdateSettingsView: View {
    @ObservedObject var updaterAccess: IFUpdaterAccess

    private var automaticChecks: Binding<Bool> {
        Binding(
            get: { updaterAccess.automaticallyChecksForUpdates },
            set: { updaterAccess.automaticallyChecksForUpdates = $0 }
        )
    }

    private var automaticInstall: Binding<Bool> {
        Binding(
            get: { updaterAccess.automaticallyDownloadsUpdates },
            set: { updaterAccess.automaticallyDownloadsUpdates = $0 }
        )
    }

    private var dateStyle: Date.FormatStyle {
        .dateTime.month().day().locale(Locale(identifier: "zh_Hans"))
    }

    var body: some View {
        Form {
            if let problem = updaterAccess.problem {
                Section {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(problem.date.formatted(dateStyle))更新失败")
                            Text(problem.message)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("settings.updates.problem")
                        Spacer()
                        Link("下载安装包", destination: URL(string: "https://github.com/nervouna/InkFlow/releases/latest")!)
                            .accessibilityIdentifier("settings.updates.package")
                    }
                }
            }
            Section {
                Toggle("自动检查更新", isOn: automaticChecks)
                    .help("启用后每日检查一次新版本")
                    .accessibilityIdentifier("settings.updates.check")
                Toggle("自动下载并安装更新", isOn: automaticInstall)
                    .help("启用后自动下载更新，在 Mac 闲置时安装")
                    .accessibilityIdentifier("settings.updates.download")
                    .disabled(!updaterAccess.allowsAutomaticUpdates)
                Button("立即检查更新…") {
                    updaterAccess.checkForUpdates()
                }
                .accessibilityIdentifier("settings.updates.check-now")
                .disabled(!updaterAccess.canCheckForUpdates)
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("settings.updates")
    }
}
