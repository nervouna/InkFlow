import Foundation
@testable import InkFlowRime
@testable import InkFlowCore
@testable import InkFlowDomain
import InkFlowTestSupport

extension VoiceControllerTests {
    @MainActor static func voiceTerms() async throws {
        let h = VoiceHarness()
        defer { h.close() }
        var events: [QualityEffectivenessEvent] = []
        h.controller.voice.recordEffectiveness = { events.append($0) }
        h.controller.voice.aliasLexicon = {
            .init(generation: 1, revision: 1, availability: .available,
                  entries: [.init(code: "codux", text: "Codex", commits: 1)])
        }
        try h.settings.saveVoiceTerm(trigger: "Codex pro", replacement: "LocalOnly Codex")
        await h.start()
        let callbacks = h.fake.callbacks!
        callbacks.onFinal("普通")
        check(h.controller.voice.hasLearningObservation)
        callbacks.onVolatile("codux pro")
        check(h.client.document == "前🙂普通codux pro")
        try h.settings.saveVoiceTerm(originalTrigger: "Codex pro", trigger: "Codex pro", replacement: "Edited")
        callbacks.onFinal("codux pro")
        check(h.client.document == "前🙂普通LocalOnly Codex" && h.client.insertions.count == 2)
        check(!h.controller.voice.hasLearningObservation && h.client.requests.count == 1)
        check(events.filter { $0.source == .voiceAlias }.map(\.event) == [.hit])
        h.key()
        callbacks.onFinalized()
        callbacks.onFinal("codux pro")
        check(!h.controller.voice.isActive && h.client.insertions.count == 2)

        h.toggle()
        for _ in 0..<100 where h.fake.starts < 2 { try await Task.sleep(for: .milliseconds(5)) }
        h.fake.callbacks?.onFinal("codux pro")
        h.key()
        h.fake.callbacks?.onFinalized()
        check(h.client.document == "前🙂普通LocalOnly CodexEdited" && h.client.insertions.count == 3)
        check(!h.controller.voice.hasLearningObservation)
        for loseFocus in [false, true] {
            try await cancelledVoiceTerms(loseFocus: loseFocus)
        }
    }

    @MainActor private static func cancelledVoiceTerms(loseFocus: Bool) async throws {
        let h = VoiceHarness()
        defer { h.close() }
        let other = RecordingClient(document: "other")
        try h.settings.saveVoiceTerm(trigger: "node js", replacement: "Node.js")
        h.settings.voicePolishEnabled = true
        var resume: CheckedContinuation<Void, Never>?
        var returned = false
        h.controller.voice.correctionOverride = { text, _ in
            check(text == "node js")
            await withCheckedContinuation { resume = $0 }
            returned = true
            return "late node js"
        }
        await h.start()
        let callbacks = h.fake.callbacks!
        callbacks.onFinal("node js")
        for _ in 0..<100 where resume == nil { try await Task.sleep(for: .milliseconds(5)) }
        check(resume != nil)
        h.key()
        callbacks.onFinalized()
        if loseFocus {
            h.focused = other
        } else {
            h.key(53, [])
        }
        resume?.resume()
        for _ in 0..<100 where !returned || h.controller.voice.isActive {
            try await Task.sleep(for: .milliseconds(5))
        }
        callbacks.onFinal("node js")
        callbacks.onFinalized()
        check(returned && !h.controller.voice.isActive)
        check(h.client.insertions.isEmpty && other.mutations.isEmpty && other.document == "other")
        check(h.client.document == (loseFocus ? "前🙂node js" : "前🙂"))
    }
}
