import Foundation
@testable import InkFlowCore
import InkFlowTestSupport

extension SettingsTests {
    @MainActor static func voiceTerms() throws {
        let isolated = IsolatedSettings()
        defer { isolated.cleanup() }
        let settings = isolated.settings
        let defaults = isolated.defaults
        check(settings.voiceTerms.rules.isEmpty && settings.voiceTermsLoadError == nil)
        try settings.saveVoiceTerm(trigger: "git hub", replacement: "GitHub")
        try settings.saveVoiceTerm(trigger: "node js", replacement: "Node.js")
        let stored = defaults.data(forKey: "voiceTerms")!
        for trigger in ["", " \t", "git\tHUB", " GIT   hub ", "bad\nterm", String(repeating: "x", count: 65)] {
            rejects { try settings.saveVoiceTerm(trigger: trigger, replacement: "conflict") }
        }
        for replacement in ["", "   ", "a\nb", "\u{0}", String(repeating: "🙂", count: 65)] {
            rejects { try settings.saveVoiceTerm(trigger: "valid", replacement: replacement) }
        }
        rejects { try settings.saveVoiceTerm(originalTrigger: "node js", trigger: "git hub", replacement: "new") }
        rejects { try settings.deleteVoiceTerm(trigger: "missing") }
        check(defaults.data(forKey: "voiceTerms") == stored && settings.voiceTerms.rules.count == 2)
        try settings.saveVoiceTerm(originalTrigger: "node js", trigger: "new term", replacement: "New")
        try settings.deleteVoiceTerm(trigger: "git hub")
        let reload = IFSettings(defaults: defaults)
        check(reload.voiceTerms.rules == [.init(trigger: "new term", replacement: "New")])
        try reload.deleteVoiceTerm(trigger: "new term")
        check(IFSettings(defaults: defaults).voiceTerms.rules.isEmpty)

        let rules = (0..<VoiceTerms.maximumCount).map { VoiceTerms.Rule(trigger: "a\($0)", replacement: "A") }
        _ = try VoiceTerms(rules)
        rejects { _ = try VoiceTerms(rules + [.init(trigger: "b", replacement: "B")]) }
        let conflict = try JSONEncoder().encode([rules[0], .init(trigger: "A0", replacement: "B")])
        defaults.set(conflict, forKey: "voiceTerms")
        let damaged = IFSettings(defaults: defaults)
        check(damaged.voiceTermsLoadError != nil && damaged.voiceTerms.rules.isEmpty)
        rejects { try damaged.saveVoiceTerm(trigger: "valid", replacement: "B") }
        check(defaults.data(forKey: "voiceTerms") == conflict)
    }
}
