@preconcurrency import InputMethodKit
import Carbon
import InkFlowDomain

enum IFPrecedingText {
    static let limit = IFContextRanker.contextLimit

    @MainActor static func read(from client: IMKTextInput?, ownsMarkedText: Bool,
                                secureInput: Bool = IsSecureEventInputEnabled()) -> String {
        read(from: client, ownsMarkedText: ownsMarkedText, secureInput: { secureInput }) ?? ""
    }

    @MainActor static func read(from client: IMKTextInput?, ownsMarkedText: Bool,
                                secureInput: () -> Bool, limit: Int = IFPrecedingText.limit,
                                markedLength: Int? = nil) -> String? {
        guard !secureInput(), let client else { return nil }
        let selection = client.selectedRange()
        guard !secureInput(), valid(selection) else { return nil }
        let mark = client.markedRange()
        guard !secureInput() else { return nil }
        let anchor: Int
        if ownsMarkedText {
            guard valid(mark), mark.length > 0, selection.location >= mark.location,
                  NSMaxRange(selection) <= NSMaxRange(mark) else { return nil }
            if let markedLength, mark.length != markedLength { return nil }
            anchor = mark.location
        } else {
            let unmarked = mark.location >= 0 && mark.length == 0
            guard unmarked || mark == NSRange(location: NSNotFound, length: NSNotFound) else { return nil }
            anchor = selection.location
        }
        guard anchor > 0 else { return "" }
        let request = NSRange(location: max(0, anchor - limit), length: min(anchor, limit))
        var actual = request
        guard !secureInput(), let text = client.string(from: request, actualRange: &actual), !secureInput(), valid(actual),
              actual.length == text.utf16.count,
              limit <= Self.limit || (actual.location >= request.location && NSMaxRange(actual) == anchor),
              actual.location >= max(0, request.location - 1), actual.location < anchor,
              NSMaxRange(actual) >= anchor, NSMaxRange(actual) - anchor <= 1
        else { return nil }
        let units = text.utf16
        let end = units.index(units.startIndex, offsetBy: anchor - actual.location)
        guard end == units.endIndex || !(0xDC00...0xDFFF).contains(units[end]) else { return nil }
        return String(decoding: units[..<end], as: UTF16.self)
    }

    static func bounded(_ text: String, to limit: Int = Self.limit) -> String {
        var units = text.utf16.suffix(limit)
        guard units.startIndex != text.startIndex else { return text }
        if let first = units.first, (0xDC00...0xDFFF).contains(first) { units = units.dropFirst() }
        return String(decoding: units, as: UTF16.self)
    }

    private static func valid(_ range: NSRange) -> Bool {
        range.location >= 0 && range.location != NSNotFound && range.length >= 0 &&
        range.length != NSNotFound && range.length <= Int.max - range.location
    }
}
