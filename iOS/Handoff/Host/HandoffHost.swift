import SwiftUI

@main
struct HandoffHost: App {
    var body: some Scene {
        WindowGroup { HostView() }
    }
}

private struct HostView: View {
    @State private var fields = ["", ""]
    @FocusState private var active: Int?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(fields.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(index == 0 ? "输入框 A" : "输入框 B")
                                    .font(.headline)
                                Spacer()
                                Text("\(fields[index].count) 字")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            TextField("点此开始测试", text: $fields[index], axis: .vertical)
                                .focused($active, equals: index)
                                .lineLimit(2...4)
                                .autocorrectionDisabled()
                                .accessibilityIdentifier("field.\(index)")
                        }
                        .padding(.vertical, 6)
                    }
                } footer: {
                    Text("在一句结束前切换输入框，确认旧句不会写到新位置。内容只在本次打开时保留。")
                }
                Button("清空两处输入", role: .destructive) {
                    active = nil
                    fields = ["", ""]
                }
            }
            .navigationTitle("输入测试")
            .toolbar {
                Button("收起键盘") { active = nil }
                    .disabled(active == nil)
            }
        }
    }
}
