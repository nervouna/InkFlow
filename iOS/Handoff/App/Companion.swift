import SwiftUI
import UIKit

@main
struct Companion: App {
    var body: some Scene {
        WindowGroup { Dashboard() }
    }
}

private struct Dashboard: View {
    @State private var status = "正在检查共享目录"
    @State private var last: Report?
    @State private var channel: Channel?
    @State private var launch = Date.now
    @State private var background: Double?
    @State private var interval: Range<Double>?
    @State private var memory = Footprint.read()
    @State private var model = CompanionModel()
    @State private var modelStatus = CompanionModel.initialStatus

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(status, systemImage: channel == nil ? "exclamationmark.circle" : "waveform")
                    Text(modelStatus)
                        .foregroundStyle(.secondary)
                    if CompanionModel.installed {
                        Button("载入本地模型") {
                            Task { modelStatus = await model.prepare() }
                        }
                    }
                } header: {
                    Text("伴侣")
                } footer: {
                    Text("在输入测试或 Safari 中选择实验键盘，发送合成样本。这里不录音，也不维持后台运行。")
                }
                if let last {
                    trial(last)
                } else {
                    Label("等待键盘完成第一轮测试", systemImage: "keyboard")
                        .foregroundStyle(.secondary)
                }
                Section("进程内存") {
                    footprint("伴侣", memory)
                    footprint("键盘", last?.keyboard)
                }
            }
            .navigationTitle("语音传输实验")
            .task { await receive() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                background = Handoff.now
                interval = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                if let background { interval = background..<Handoff.now }
                background = nil
                Task { await refresh() }
            }
        }
    }

    @ViewBuilder
    private func trial(_ report: Report) -> some View {
        Section {
            LabeledContent("模式", value: report.route.title)
            LabeledContent("尝试", value: "\(report.samples.count)")
            LabeledContent("请求上屏", value: "\(report.samples.count { $0.issued != nil })")
            if report.route != .apple {
                let confirmed = report.samples.count { report.created >= launch && $0.confirmed(in: interval) }
                LabeledContent("采用回传", value: "\(report.replies)")
                LabeledContent("本次后台已证实", value: "\(confirmed)")
                LabeledContent("无可用模型结果", value: "\(report.samples.count { $0.declined })")
                if report.route == .paired {
                    let fallbacks = report.samples.count { $0.issued != nil && $0.consumed == nil }
                    LabeledContent("回退到 Apple", value: "\(fallbacks)")
                }
                LabeledContent("超时", value: "\(report.timeouts)")
                LabeledContent("传输错误", value: "\(report.samples.count { $0.transportFailed })")
                LabeledContent("拒绝回复", value: "\(report.rejected)")
            }
            if report.cancelled { Text("本轮中断").foregroundStyle(.orange) }
        } header: {
            Text("最近一轮   \(report.created.formatted())")
        } footer: {
            Text("只统计本进程最近一次离开到返回前的完整往返。请求上屏不代表宿主已收到文字。")
        }
        Section("样本数   P50 / P95") {
            LabeledContent("开始到首块", value: report.timings(\.began, \.audio))
            LabeledContent("句尾到接收", value: report.timings(\.end, \.received))
            LabeledContent("伴侣处理", value: report.timings(\.started, \.finished))
            LabeledContent("返回到采用", value: report.timings(\.finished, \.consumed))
            LabeledContent("首块到预览请求", value: report.timings(\.audio, \.firstPartial))
            if report.route != .probe {
                LabeledContent("句尾到本地终稿", value: report.timings(\.end, \.local))
            }
            if report.route == .paired {
                LabeledContent("本地终稿到上屏请求", value: report.timings(\.local, \.issued))
            }
            LabeledContent("句尾到请求上屏", value: report.timings(\.end, \.issued))
        }
        .font(.subheadline.monospacedDigit())
    }

    private func footprint(_ title: String, _ sample: Footprint?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            if let sample {
                Text("当前 \(sample.current) MiB，进程峰值 \(sample.peak) MiB")
                if let free = sample.available {
                    Text("余量 \(free) MiB，热状态 \(sample.thermal)")
                }
            } else {
                Text("未记录")
            }
        }
        .font(.subheadline.monospacedDigit())
    }

    private func refresh() async {
        guard let channel else { return }
        memory = Footprint.read()
        do {
            try await channel.sweep()
            last = try await channel.load()
        } catch {
            status = "无法读取结果，请检查共享目录"
        }
    }

    private func receive() async {
        do {
            let connection = try await Channel.shared()
            channel = connection
            status = "共享目录可用，等待请求"
            await refresh()
            let responder = Responder(
                channel: connection, recognize: { [model] data in try await model.decode(data) },
                backgroundStart: { UIApplication.shared.applicationState == .background ? background : nil },
                status: { status = $0 }
            )
            async let listener: Void = responder.listen()
            let reports = try await connection.notifications(.report)
            for await _ in reports { await refresh() }
            await listener
        } catch {
            status = "共享目录不可用，请核对应用群组签名"
        }
    }
}
