struct VoicePolishInput: Sendable {
    enum Mode: Sendable { case whole, background, tail }

    let mode: Mode
    let source: String
    let left: String
    let leftRaw: String
    let look: String
}

enum VoicePolishDecision: Equatable, Sendable {
    case wait
    case commit(text: String, keepFrom: String?, newParagraph: Bool)
}

struct VoicePolishFormat: Sendable {
    let traditional: Bool
    let englishPunctuation: Bool
    let cornerQuotes: Bool
}
