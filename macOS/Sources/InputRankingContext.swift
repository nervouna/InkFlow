import InkFlowRime
@preconcurrency import InputMethodKit

extension InkFlowInputController {
    func validateRankingContext(client: IMKTextInput?, secure: Bool) {
        if secure || client == nil || rankingClient !== client as AnyObject? {
            rankingClient = nil
            engine?.endDocumentContext()
        }
    }

    func prepareRankingContext(_ engine: IFEngine, client: IMKTextInput?, event: NSEvent) -> PairedPunctuation? {
        let state = engine.snapshot()
        let composing = !state.preedit.isEmpty
        let key = PairedPunctuation.Key.matching(event, engine: engine, composing: composing)
        let candidate: String
        if composing {
            guard key != nil, ownsMarkedText, rankingClient === client as AnyObject?,
                  state.preedit == deliveredPreedit,
                  state.candidates.indices.contains(state.highlight) else { return nil }
            let highlighted = state.candidates[state.highlight]
            if state.hasSelectedPrefix {
                guard let prefix = engine.aiInputIdentity()?.selectedPrefix, !prefix.isEmpty else { return nil }
                candidate = prefix + highlighted
            } else {
                candidate = highlighted
            }
        } else {
            rankingClient = client as AnyObject?
            candidate = ""
        }
        let limit = key?.lookback ?? IFPrecedingText.limit
        let revision = inputRevision
        let prefix = IFPrecedingText.read(from: client, ownsMarkedText: ownsMarkedText,
            secureInput: { revision != self.inputRevision || self.secureInput() },
            limit: limit, markedLength: composing ? state.preedit.utf16.count : nil)
        guard revision == inputRevision, self.engine === engine,
              rankingClient === client as AnyObject? else { return nil }
        let bounded = IFPrecedingText.bounded(prefix ?? "")
        if !composing { engine.startDocumentContextPreservingFirst(bounded) }
        guard let key, let prefix, !prefix.isEmpty || !candidate.isEmpty else { return nil }
        let context = limit > IFPrecedingText.limit ? prefix : bounded
        return PairedPunctuation(key: key, prefix: context, candidate: candidate)
    }
}
