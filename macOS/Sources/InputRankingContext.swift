import InkFlowRime
@preconcurrency import InputMethodKit

@MainActor
enum IFInputRankingContext {
    static func prepareForKey(_ engine: IFEngine, client: IMKTextInput?, ownsMarkedText: Bool,
                              secureInput: () -> Bool = IsSecureEventInputEnabled) -> String {
        guard engine.snapshot().preedit.isEmpty else { return "" }
        let text = IFPrecedingText.read(from: client, ownsMarkedText: ownsMarkedText, secureInput: secureInput)
        engine.setPrecedingText(text)
        return text
    }
}
