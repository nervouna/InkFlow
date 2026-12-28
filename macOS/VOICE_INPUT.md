# Voice input

Shipped in 0.4.0. Experiments and measurements are in the git history: `e029c6a3^:docs/archive/`.

## Usage

- Hold Right Shift for about 250 ms to dictate; release to stop.
- Double-tap Right Shift to start or stop continuous dictation. It also stops after 30 seconds without new recognized text or at 30 minutes.
- A short tap or Right Shift with other keys does nothing; Left Shift keeps toggling Chinese/English.
- With polish off, each finished segment is inserted as you speak. With polish on, you see a live preview until you stop or a complete thought is ready in long dictation. Esc discards pending text. Use the host's Undo for text already inserted.
- Keys are handled only inside the current InkFlow session; there is no global listener.

## Contract

- Apple `SpeechTranscriber` recognizes `zh_CN` on device. Resource preparation and microphone authorization never run on the key-event path; audio and transcripts are never logged.
- Each finalized span is consumed once in speaking order. Only pending segments and the volatile tail remain marked. Changing the input box, app, input-method state or secure input cancels the session; late results are never written to a new target.
- The first commit replaces the selection. Later commits follow it. If cancelled, failed or empty before the first commit over a selection, InkFlow leaves the mark to the host. InkFlow never reads selected text, keeps no per-app selection exceptions and persists no target state. A zero-length mark left by the host must not block typing, Left Shift or the next voice session.
- The voice lexicon snapshot is built at idle from Rime learning data and custom phrases. It only reranks homophones Apple already returned.
- Voice polish shares the AI service configuration but has its own switch, default off. Voice aliases apply first. With polish off, each final segment commits immediately. With polish on, InkFlow collects short utterances, including finals that arrive after stopping, and polishes them in one request. The model follows the script, punctuation and quote settings captured when dictation started.
- Long dictation starts background polishing at 500 finalized characters. Only a complete prefix is inserted. Unfinished thoughts stay in the preview. The model receives bounded prior voice context and, when available, a read-only look at later finalized speech. It chooses whether to start a new paragraph. Requests run one at a time.
- Service errors or a 20 s deadline fall back to the pending transcript with aliases. The same deadline applies to all work after stop. If recognition fails, pending finalized speech is inserted without the unfinished preview when the target is still valid.
- Per-app polish rules (`VoicePolishRule`) replace the default polish style for every request in that app. A rule is keyed by the exact, case-sensitive bundle identifier of the focused app. Rules travel with the personal-data backup on macOS only and are not in the portable backup.
- If recognition does not finish within 10 s of stopping, pending text including the last preview commits with aliases and without further polish. A session with no text fails.
- Offline Pinyin typing does not depend on voice resources, microphone permission or AI.

## Manual check

In a native editor and a browser, turn on polish, hold Right Shift and speak one short sentence. Check that the preview becomes one insertion after release. Then double-tap and dictate for five minutes. Start over a selection and check that only the first segment replaces it. Watch for flicker, repeated context and stalled commits. Repeat with Esc partway through, then switch fields or apps mid-session. Earlier commits should remain and late results must never enter the new field.

Implementation invariants are in [application contracts](Docs/ApplicationContracts.md#voice-input-invariants).
