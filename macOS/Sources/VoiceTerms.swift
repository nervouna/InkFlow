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
        var matches: [Match] = []
        for start in source.indices where !embedded(at: start - 1, step: -1) {
            var node = 0
            var end = start
            var length = 0
            var longest: Match?
            while end < source.count, !protected[end], let next = nodes[node].next[folded[end]] {
                node = next
                length += 1
                end += 1
                while end < source.count && folded[end - 1] == " " && folded[end] == " " { end += 1 }
                if let replacement = nodes[node].replacement, !embedded(at: end, step: 1) {
                    longest = Match(range: start..<end, length: length, replacement: replacement)
                }
            }
            if let longest { matches.append(longest) }
        }
        guard !matches.isEmpty else { return nil }
        let selected = Self.unambiguous(matches, count: source.count)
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

    private static func unambiguous(_ matches: [Match], count: Int) -> IndexSet {
        var owners = [Int?](repeating: nil, count: count)
        var selected = IndexSet()
        for index in matches.indices.sorted(by: { matches[$0].length > matches[$1].length }) {
            let match = matches[index]
            let overlaps = match.range.compactMap { owners[$0] }
            if overlaps.contains(where: { matches[$0].length > match.length }) { continue }
            if overlaps.isEmpty { selected.insert(index) }
            for other in overlaps { selected.remove(other) }
            for position in match.range { owners[position] = index }
        }
        return selected
    }

    private static func protectedCharacters(_ text: [Character]) -> [Bool] {
        var protected = [Bool](repeating: false, count: text.count)
        func protect(_ range: Range<Int>) {
            for index in range { protected[index] = true }
        }
        let separators = "，。、！？；（）「」『』“”‘’\"'`"
        let tokens = text.indices.split { text[$0].isWhitespace || separators.contains(text[$0]) }
        for token in tokens {
            let range = token.startIndex..<token.endIndex
            let value = text[range]
            if value.contains("/") || value.contains("\\") || value.contains("@") || value.starts(with: "www.") {
                protect(range)
            }
        }
        let quotes: [Character: Character] = ["\"": "\"", "'": "'", "“": "”", "‘": "’", "「": "」", "『": "』"]
        var start: Int?
        var codeFence = 0
        for index in text.indices {
            let letter = text[index]
            if letter == "`" {
                protected[index] = true
                if index > 0 && text[index - 1] == letter { continue }
                let width = text[index...].prefix(while: { $0 == letter }).count
                if codeFence == 0 { codeFence = width }
                else if codeFence == width { codeFence = 0 }
            } else if codeFence != 0 {
                protected[index] = true
            } else if let opening = start {
                if letter == quotes[text[opening]] || letter.isNewline {
                    let range = opening..<index
                    if text[range].contains("/") || text[range].contains("\\") { protect(range) }
                    start = nil
                }
            } else if letter == "'", index > 0, isWord(text[index - 1]) {
                continue
            } else if quotes[letter] != nil {
                start = index
            }
        }
        if let start, text[start...].contains("/") || text[start...].contains("\\") {
            protect(start..<text.count)
        }
        return protected
    }
}
