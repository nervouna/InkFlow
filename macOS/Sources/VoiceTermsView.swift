import SwiftUI

struct VoiceTermsView: View {
    @ObservedObject var settings: IFSettings
    @Environment(\.dismiss) private var dismiss
    @State private var original: String?
    @State private var trigger = ""
    @State private var replacement = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("语音专名").font(.headline)
            Text("每段听写结束后，在本机替换完整词组。修改从下次听写生效，专名不随墨流备份导出。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("识别原文", text: $trigger)
                    .accessibilityIdentifier("voice.terms.trigger")
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                TextField("写入的专名", text: $replacement)
                    .accessibilityIdentifier("voice.terms.replacement")
                if original != nil {
                    Button("取消") { edit(nil) }
                }
                Button(original == nil ? "添加" : "保存", action: save)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("voice.terms.save")
            }
            .disabled(settings.voiceTermsLoadError != nil)
            if let message = settings.voiceTermsLoadError ?? error {
                Text(message).foregroundStyle(.red)
            }
            List(settings.voiceTerms.rules, id: \.trigger) { rule in
                HStack {
                    Text(rule.trigger).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text(rule.replacement).frame(maxWidth: .infinity, alignment: .leading)
                    Button("编辑") { edit(rule) }
                    Button("删除", systemImage: "trash", role: .destructive) { delete(rule) }
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .lineLimit(1)
            }
            .overlay {
                if settings.voiceTerms.rules.isEmpty {
                    Text("尚无语音专名").foregroundStyle(.secondary)
                }
            }
            HStack {
                Text("\(settings.voiceTerms.rules.count) / \(VoiceTerms.maximumCount) 条")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("完成", action: dismiss.callAsFunction)
            }
        }
        .padding()
        .frame(width: 520, height: 360)
    }

    private func edit(_ rule: VoiceTerms.Rule?) {
        original = rule?.trigger
        trigger = rule?.trigger ?? ""
        replacement = rule?.replacement ?? ""
        error = nil
    }

    private func save() {
        do {
            try settings.saveVoiceTerm(originalTrigger: original, trigger: trigger, replacement: replacement)
            edit(nil)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete(_ rule: VoiceTerms.Rule) {
        do {
            try settings.deleteVoiceTerm(trigger: rule.trigger)
            if original == rule.trigger { edit(nil) }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
