import Foundation
import InkFlowDomain

struct VoicePolishBatch {
    let input: VoicePolishInput
    let segment: VoiceSession.Segment
    let pendingCount: Int

    init(pending: String, threshold: Int, mode: VoicePolishInput.Mode,
         aliases: VoiceAliasSnapshot, left: String, leftRaw: String) {
        pendingCount = pending.count
        var cut = pending.endIndex
        if mode == .background && pendingCount > threshold {
            cut = pending.index(cut, offsetBy: -min(pendingCount - threshold, 48))
            if Self.insideWord(cut, in: pending) { cut = pending.endIndex }
        }
        let raw = String(pending[..<cut])
        let result = VoiceAliasRewriter.result(raw, snapshot: aliases)
        segment = .init(raw: raw, aliases: result)
        let look = String(pending[cut...])
        input = .init(mode: mode, source: result.text, left: left, leftRaw: leftRaw, look: look)
    }

    private static func insideWord(_ index: String.Index, in text: String) -> Bool {
        func isWord(_ character: Character) -> Bool {
            character.isASCII && (character.isLetter || character.isNumber)
        }
        return index > text.startIndex && index < text.endIndex &&
            isWord(text[text.index(before: index)]) && isWord(text[index])
    }

    func prefix(for decision: VoicePolishDecision) -> (raw: String, text: String)? {
        guard case let .commit(text, anchor, newParagraph) = decision,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let source = input.source
        let cut: String.Index
        if let anchor {
            guard input.mode == .background, !anchor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let match = source.range(of: anchor, options: .literal),
                  match == source.range(of: anchor, options: [.literal, .backwards]),
                  match.lowerBound > source.startIndex, source.indices.contains(match.lowerBound),
                  match.upperBound == source.endIndex || source.indices.contains(match.upperBound),
                  !Self.insideWord(match.lowerBound, in: source) else { return nil }
            cut = match.lowerBound
        } else {
            cut = source.endIndex
        }
        let held = String(source[cut...])
        if input.mode == .background {
            let remaining = held + input.look
            guard remaining.contains(where: { !$0.isPunctuation && !$0.isWhitespace }) else { return nil }
        }
        guard let raw = segment.aliases.rawPrefix(throughUTF16: cut.utf16Offset(in: source), in: segment.raw),
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let current = String(source[..<cut])
        guard !echoesContext(text, current: current, held: held) else { return nil }
        let separator = newParagraph && !input.left.isEmpty ? "\n\n" : ""
        return (raw, separator + text)
    }

    private func echoesContext(_ result: String, current: String, held: String) -> Bool {
        func words(_ text: String) -> String { text.filter { $0.isLetter || $0.isNumber }.lowercased() }
        let output = words(result)
        let spoken = words(current)
        for previous in [input.left, input.leftRaw] {
            let prefix = words(previous)
            if !prefix.isEmpty && output.hasPrefix(prefix) && !spoken.hasPrefix(prefix) { return true }
        }
        for later in [held, input.look, held + input.look] {
            let suffix = words(later)
            if suffix.count >= 3 && output.contains(suffix) && !spoken.contains(suffix) { return true }
        }
        return false
    }
}
