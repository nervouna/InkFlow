import InkFlowRime
@preconcurrency import InputMethodKit

extension InkFlowInputController {
    func validateRankingContext(client: IMKTextInput?, secure: Bool) {
        if secure || client == nil || rankingClient !== client as AnyObject? {
            engine?.endDocumentContext()
        }
    }

    func prepareRankingContext(_ engine: IFEngine, client: IMKTextInput?) -> String {
        guard engine.snapshot().preedit.isEmpty else { return "" }
        rankingClient = client as AnyObject?
        let prefix = IFPrecedingText.read(from: client, ownsMarkedText: ownsMarkedText, secureInput: secureInput)
        engine.startDocumentContextPreservingFirst(prefix)
        return prefix
    }
}
