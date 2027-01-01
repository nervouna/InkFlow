import Foundation

@MainActor
final class Responder {
    let channel: Channel
    private let recognize: @Sendable (Request) async throws -> String?
    private let backgroundStart: () -> Double?
    private let status: (String) -> Void

    init(channel: Channel, recognize: @escaping @Sendable (Request) async throws -> String?,
         backgroundStart: @escaping () -> Double?, status: @escaping (String) -> Void) {
        self.channel = channel
        self.recognize = recognize
        self.backgroundStart = backgroundStart
        self.status = status
    }

    func listen() async {
        guard let events = try? await channel.notifications(.request) else {
            status("无法监听共享目录")
            return
        }
        for await _ in events {
            do {
                let requests = try await channel.requests(includeDrafts: true)
                let received = Handoff.now
                let interval = backgroundStart()
                for request in requests {
                    guard !Task.isCancelled else { return }
                    do {
                        try await respond(to: request, received: received, interval: interval)
                    } catch {
                        status("请求已撤销或无法发送")
                    }
                }
            } catch {
                status("请求已失效或共享目录忙")
            }
        }
        if !Task.isCancelled { status("通知不可用，请重新打开伴侣") }
    }

    private func respond(to request: Request, received: Double, interval: Double?) async throws {
        let start = Handoff.now
        let text: String?
        switch request.id.route {
        case .apple:
            return
        case .probe:
            text = "〔\(request.id.number + 1)〕"
        case .paired:
            let result = try? await recognize(request)
            guard request.final else { return }
            text = result?.isEmpty == false ? result : nil
        }
        try Task.checkCancellation()
        let background = interval != nil && interval == backgroundStart()
        let reply = request.answer(text, received: received, started: start, background: background)
        try await channel.publish(reply)
        if text == nil {
            status("模型未就绪，已通知键盘保留本地结果")
            return
        }
        status(background ? "已在后台应答" : "已应答，未确认后台往返")
    }
}
