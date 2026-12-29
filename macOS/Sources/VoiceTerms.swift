import Foundation

struct VoiceTerms {
    struct Rule: Codable, Equatable {
        let trigger: String
        let replacement: String
    }

    struct ValidationError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private struct Node {
        var next: [Character: Int] = [:]
        var replacement: String?
    }

    private struct Match {
        let range: Range<Int>
        let length: Int
        let replacement: String
    }

    static let maximumCount = 64
    private(set) var rules: [Rule] = []
    private var nodes = [Node()]

    init() {}

    init(_ rules: [Rule]) throws {
        guard rules.count <= Self.maximumCount else {
            throw ValidationError("最多可保存 \(Self.maximumCount) 条语音专名。")
        }
        for rule in rules {
            let trigger = rule.trigger.trimmingCharacters(in: .whitespaces)
            let replacement = rule.replacement.trimmingCharacters(in: .whitespaces)
            let forbidden = CharacterSet.controlCharacters.union(.newlines)
            guard !trigger.isEmpty, trigger.utf16.count <= 64,
                  trigger.unicodeScalars.allSatisfy({ $0 == "\t" || !forbidden.contains($0) }) else {
                throw ValidationError("识别原文须为单行，长度为 1 至 64 个字符。")
            }
            guard !replacement.isEmpty, replacement.utf16.count <= 128,
                  replacement.rangeOfCharacter(from: forbidden) == nil else {
                throw ValidationError("专名须为单行，长度为 1 至 128 个字符。")
            }
            let key = trigger.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            var node = 0
            for letter in key.map(Self.fold) {
                if let next = nodes[node].next[letter] {
                    node = next
                } else {
                    nodes[node].next[letter] = nodes.count
                    node = nodes.count
                    nodes.append(Node())
                }
            }
            guard nodes[node].replacement == nil else {
                throw ValidationError("识别原文重复，英文大小写和连续空格视为相同。")
            }
            nodes[node].replacement = replacement
            self.rules.append(Rule(trigger: trigger, replacement: replacement))
        }
    }

    private static func fold(_ letter: Character) -> Character {
        if letter.isWhitespace && !letter.isNewline { return " " }
        if letter.isASCII && letter.isUppercase { return Character(letter.lowercased()) }
        return letter
    }

    private static func isWord(_ letter: Character) -> Bool {
        if letter.unicodeScalars.first?.properties.isIdeographic == true { return false }
        return letter == "_" || letter.isNumber || letter.isLetter
    }

    func expand(_ text: String, limit: Int) -> String? {
        guard !rules.isEmpty else { return nil }
        let source = Array(text)
        let folded = source.map(Self.fold)
        let protected = Self.protectedCharacters(folded)
        func embedded(at index: Int, step: Int) -> Bool {
            guard source.indices.contains(index) else { return false }
            let character = source[index]
            if Self.isWord(character) { return true }
            guard character == "." || character == "-", source.indices.contains(index + step) else { return false }
            return Self.isWord(source[index + step])
        }
        func longest(from start: Int, before limit: Int) -> Match? {
            var node = 0
            var end = start
            var length = 0
            var longest: Match?
            while end < limit, !protected[end], let next = nodes[node].next[folded[end]] {
                node = next
                length += 1
                end += 1
                while end < limit && folded[end - 1] == " " && folded[end] == " " { end += 1 }
                if let replacement = nodes[node].replacement, !embedded(at: end, step: 1) {
                    longest = Match(range: start..<end, length: length, replacement: replacement)
                }
            }
            return longest
        }
        var matches: [Match] = []
        for start in source.indices where !embedded(at: start - 1, step: -1) {
            if let match = longest(from: start, before: source.count) { matches.append(match) }
        }
        let selected = Self.unambiguous(&matches, count: source.count, longest: longest)
        guard !selected.isEmpty else { return nil }
        var result = ""
        var size = 0
        var cursor = 0
        for index in selected {
            let match = matches[index]
            let prefix = String(source[cursor..<match.range.lowerBound])
            size += prefix.utf16.count + match.replacement.utf16.count
            guard size <= limit else { return nil }
            result += prefix
            result += match.replacement
            cursor = match.range.upperBound
        }
        result += source[cursor...]
        return result.utf16.count <= limit ? result : nil
    }

    private static func unambiguous(_ matches: inout [Match], count: Int, longest: (Int, Int) -> Match?) -> IndexSet {
        guard let maximum = matches.map(\.length).max() else { return [] }
        var byLength = [[Int]](repeating: [], count: maximum + 1)
        for index in matches.indices { byLength[matches[index].length].append(index) }
        var owners = [Int?](repeating: nil, count: count)
        var selected = IndexSet()
        for length in byLength.indices.reversed() {
            for index in byLength[length] {
                let range = matches[index].range
                let overlaps = range.compactMap { owners[$0] }
                if let blocker = overlaps.first(where: { matches[$0].length > length }) {
                    let end = matches[blocker].range.lowerBound
                    if range.lowerBound < end, let shorter = longest(range.lowerBound, end) {
                        matches[index] = shorter
                        byLength[shorter.length].append(index)
                    }
                    continue
                }
                if overlaps.isEmpty { selected.insert(index) }
                for other in overlaps { selected.remove(other) }
                for position in range { owners[position] = index }
            }
        }
        return selected
    }

    private static func protectedCharacters(_ text: [Character]) -> [Bool] {
        var protected = [Bool](repeating: false, count: text.count)
        func protect(_ range: Range<Int>) {
            for index in range { protected[index] = true }
        }
        func protectMailboxes(in range: Range<Int>) {
            let separators = ";:()<>[]：【】《》〈〉"
            for address in range.split(whereSeparator: { separators.contains(text[$0]) }) {
                if address.contains(where: { text[$0] == "@" }) { protect(address) }
            }
        }
        var escaped = [Bool](repeating: false, count: text.count)
        for index in text.indices.dropFirst() {
            escaped[index] = !escaped[index - 1] && text[index - 1] == "\\"
        }
        let separators = "，。、！？；：（）<>「」『』“”‘’\""
        func boundary(_ index: Int) -> Bool {
            !escaped[index] && (text[index].isWhitespace || separators.contains(text[index]))
        }
        func mailboxSuffix(after end: Int) -> Bool {
            for index in end..<text.count {
                if text[index] == "@" { return true }
                if boundary(index) || text[index] == "," || text[index] == "`" { break }
            }
            return false
        }
        var openingFence: Range<Int>?
        let fences = text.indices.split { text[$0] != "`" }
        for (index, run) in fences.enumerated() {
            if let opening = openingFence {
                guard opening.count == run.count else { continue }
                openingFence = nil
                let span = opening.lowerBound..<run.endIndex
                if mailboxSuffix(after: run.endIndex), !span.contains(where: boundary) { continue }
                protect(span)
                continue
            }
            if mailboxSuffix(after: run.endIndex) {
                guard let next = fences.dropFirst(index + 1).first,
                      !boundary(next.startIndex - 1), !mailboxSuffix(after: next.endIndex) else { continue }
            }
            openingFence = run.startIndex..<run.endIndex
        }
        let code = protected
        let tokens = text.indices.split { code[$0] || boundary($0) }
        for token in tokens {
            var inDomainLiteral = false
            for index in token.dropFirst() {
                if text[index] == "[" && text[index - 1] == "@" { inDomainLiteral = true }
                guard inDomainLiteral else { continue }
                protected[index] = true
                if text[index] == "]" && !escaped[index] { inDomainLiteral = false }
            }
            for part in token.split(whereSeparator: { text[$0] == "," && !escaped[$0] }) {
                let range = part.startIndex..<part.endIndex
                let value = text[range]
                if value.contains("/") || value.contains("\\") || value.starts(with: "www.") {
                    protect(range.lowerBound..<token.endIndex)
                    break
                }
                if value.contains("@") { protectMailboxes(in: range) }
            }
        }
        if let start = openingFence?.lowerBound, start == 0 || !protected[start] || !protected[start - 1] {
            protect(start..<text.count)
        }
        let quotes: [Character: Character] = ["\"": "\"", "'": "'", "“": "”", "‘": "’", "「": "」", "『": "』"]
        var openings = [Character: Int]()
        func finishLine(at end: Int) {
            for opening in openings.values where opening + 1 < end && protected[opening + 1] {
                let first = text[(opening + 1)..<end].prefix { !$0.isWhitespace }
                if first.contains("/") || first.contains("\\") { protect(opening..<end) }
            }
            openings.removeAll(keepingCapacity: true)
        }
        for index in text.indices where !escaped[index] && !code[index] {
            let letter = text[index]
            if letter.isNewline {
                finishLine(at: index)
            } else {
                if let opening = openings.removeValue(forKey: letter) {
                    let range = opening..<index
                    let mailbox = index + 1 < text.count && text[index + 1] == "@"
                    if mailbox || text[range].contains("/") || text[range].contains("\\") { protect(range) }
                }
                guard let closing = quotes[letter] else { continue }
                if letter == closing, index > 0, isWord(text[index - 1]),
                   index + 1 == text.count || text[index + 1].isWhitespace { continue }
                openings[closing] = index
            }
        }
        finishLine(at: text.count)
        return protected
    }
}
