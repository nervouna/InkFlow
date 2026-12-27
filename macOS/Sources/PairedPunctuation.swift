import AppKit
import InkFlowRime

struct PairedPunctuation {
    enum Key: String {
        case round = ")", square = "]", brace = "}", angle = ">", open = "{", double = "\"", single = "'"

        @MainActor static func matching(_ event: NSEvent, engine: IFEngine, composing: Bool) -> Key? {
            guard let characters = event.characters, let key = Key(rawValue: characters),
                  event.modifierFlags.intersection([.command, .control, .option, .function]).isEmpty,
                  !engine.asciiMode, let preferences = engine.inputPreferences,
                  !preferences[.englishPunctuation] else { return nil }
            if (key == .brace || key == .open) && !preferences[.cornerQuotes] { return nil }
            if composing && (key == .single || (key == .square && preferences[.bracketPaging])) { return nil }
            return key
        }

        var lookback: Int {
            switch self {
            case .open, .brace, .double, .single: 256
            default: IFPrecedingText.limit
            }
        }

        var output: String {
            switch self {
            case .round: "）"
            case .square: "】"
            case .brace: "」"
            case .angle: "》"
            case .open: "「"
            case .double: "“”"
            case .single: "‘’"
            }
        }
    }

    private struct Pair {
        let key: Key
        let close: Unicode.Scalar
    }

    private static let pairs: [Unicode.Scalar: Pair] = {
        let groups: [(Key, String)] = [
            (.round, "()（）﹙﹚︵︶｟｠⁽⁾₍₎❨❩❪❫⟮⟯⦅⦆⸨⸩⹙⹚⹛⹜⹢⹣༺༻༼༽﴾﴿﴿﴾"),
            (.square, "[]［］【】〔〕〖〗〘〙〚〛﹝﹞︗︘︹︺︻︼﹇﹈⁅⁆⌈⌉⌊⌋❲❳⟦⟧⟬⟭⦇⦈⦉⦊⦋⦌⦍⦐⦏⦎⦗⦘⸢⸣⸤⸥⸦⸧⹕⹖⹗⹘⸂⸃⸄⸅⸉⸊⸌⸍⸜⸝⸠⸡"),
            (.brace, "{}｛｝「」『』｢｣﹛﹜︷︸﹁﹂﹃﹄❴❵⟅⟆⦃⦄⧘⧙⧚⧛"),
            (.angle, "<>＜＞﹤﹥《》〈〉«»‹›︽︾︿﹀᚛᚜〈〉❬❭❮❯❰❱⟨⟩⟪⟫⦑⦒⦓⦔⦕⦖⧼⧽"),
            (.double, "\"\"＂＂“”〝〞❝❞„“‟”⹂”🙶🙷❠❝🙸🙶"),
            (.single, "''＇＇‘’❛❜‚‘‛’❟❛")
        ]
        var pairs: [Unicode.Scalar: Pair] = [:]
        for (key, group) in groups {
            var scalars = group.unicodeScalars.makeIterator()
            while let left = scalars.next(), let right = scalars.next() {
                pairs[left] = Pair(key: key, close: right)
            }
        }
        return pairs
    }()

    private static let closers = Set(pairs.values.map(\.close))
    let key: Key
    let prefix: String
    let candidate: String

    func replacingDelimiter(in commit: String) -> String {
        guard let last = commit.unicodeScalars.last, key.output.unicodeScalars.contains(last),
              commit.unicodeScalars.dropLast().elementsEqual(candidate.unicodeScalars),
              let replacement = matchingDelimiter() else { return commit }
        return candidate + String(replacement)
    }

    private static func word(_ scalar: Unicode.Scalar) -> Bool {
        !scalar.properties.isIdeographic && CharacterSet.alphanumerics.contains(scalar)
    }

    private static func comparison(in text: String.UnicodeScalarView, at i: String.Index, key: Key) -> Bool {
        let before = text[..<i]
        let after = text[text.index(after: i)...]
        guard let left = before.last(where: { !CharacterSet.whitespaces.contains($0) }),
              let right = after.first(where: { !CharacterSet.whitespaces.contains($0) }) else { return false }
        if text[i] == ">", before.last == "=" || before.last == "-" {
            return CharacterSet.letters.contains(right)
        }
        guard CharacterSet.alphanumerics.contains(left) || left == ")" || left == "]" else { return false }
        if right == "=" || right == "＝" { return true }
        guard CharacterSet.alphanumerics.contains(right) else { return false }
        guard let opening = pairs[text[i]] else { return true }
        if before.last == left && after.first == right {
            guard key != .angle, word(left), word(right) else { return false }
        }
        return !after.contains(opening.close)
    }

    private func matchingDelimiter() -> Unicode.Scalar? {
        let remaining = key.lookback - candidate.utf16.suffix(key.lookback).count
        let document = IFPrecedingText.bounded(prefix, to: remaining)
        let tail = IFPrecedingText.bounded(candidate, to: key.lookback)
        let scalars = (document + tail).unicodeScalars
        let prefixLength = document.unicodeScalars.count
        var stack: [Pair] = []
        var closedQuote = false
        for (offset, i) in scalars.indices.enumerated() {
            let scalar = scalars[i]
            if CharacterSet.newlines.contains(scalar) {
                stack.removeAll()
                closedQuote = false
                continue
            }
            let previous = i > scalars.startIndex ? scalars[scalars.index(before: i)] : nil
            let next = scalars.index(after: i)
            if scalar == "'" || scalar == "’", let previous, Self.word(previous),
               next < scalars.endIndex, Self.word(scalars[next]) { continue }
            if stack.last?.close == scalar || (scalar == "〟" && stack.last?.close == "〞") {
                if stack.removeLast().key == key { closedQuote = true }
            } else if "<>＜＞﹤﹥".unicodeScalars.contains(scalar), Self.comparison(in: scalars, at: i, key: key) {
                continue
            } else if scalar == "’" || scalar == "”", let previous, CharacterSet.decimalDigits.contains(previous) {
                continue
            } else if scalar == "’", previous == "s" || previous == "S",
                      next == scalars.endIndex || scalars[next].properties.isWhitespace {
                continue
            } else if let pair = Self.pairs[scalar] {
                if pair.close == scalar, let previous, Self.word(previous) { continue }
                stack.append(pair)
            } else if offset < prefixLength, Self.closers.contains(scalar) || scalar == "〟" {
                stack.removeAll()
                closedQuote = false
            }
        }
        if key == .open {
            guard let corner = stack.last(where: { $0.close == "」" || $0.close == "』" }),
                  corner.close == "」" else { return nil }
            return "『"
        }
        if let match = stack.last, match.key == key { return match.close }
        if closedQuote && (key == .double || key == .single) { return key == .double ? "“" : "‘" }
        return nil
    }
}
