# Voice input

Shipped in 0.4.0. Experiments and measurements are in the git history: `e029c6a3^:docs/archive/`.

## Usage

- Hold Right Shift for about 250 ms to dictate; release to stop.
- Double-tap Right Shift to start or stop continuous dictation. It also stops after 30 seconds without new recognized text or at 30 minutes.
- A short tap or Right Shift with other keys does nothing; Left Shift keeps toggling Chinese/English.
- Each finished segment is inserted as you speak. Esc discards pending text. Use the host's Undo for text already inserted.
- Keys are handled only inside the current InkFlow session; there is no global listener.

## Contract

- Apple `SpeechTranscriber` recognizes `zh_CN` on device. Resource preparation and microphone authorization never run on the key-event path; audio and transcripts are never logged.
- Each nonempty final segment commits exactly once in speaking order. Only pending segments and the volatile tail remain marked. Changing the input box, app, input-method state or secure input cancels the session; late results are never written to a new target.
- The first commit replaces the selection. Later commits follow it. If cancelled, failed or empty before the first commit over a selection, InkFlow leaves the mark to the host. InkFlow never reads selected text, keeps no per-app selection exceptions and persists no target state. A zero-length mark left by the host must not block typing, Left Shift or the next voice session.
- The voice lexicon snapshot is built at idle from Rime learning data and custom phrases. It only reranks homophones Apple already returned.
- Voice polish shares the AI service configuration but has its own switch, default off. Voice aliases apply first. With polish off, each final segment commits immediately. With polish on, requests run one at a time during dictation. Only the previous raw segment accompanies the current one as read-only context. Failure or a 20-second timeout falls back to the aliased segment. At 20 seconds after stop, any remaining segments also fall back.
- Per-app polish rules (`VoicePolishRule`) replace the default polish prompt for every segment in that app. A rule is keyed by the exact, case-sensitive bundle identifier of the focused app. Rules travel with the personal-data backup on macOS only and are not in the portable backup.
- If recognition does not finish within 10 s of stopping, pending text including the last preview commits with aliases and without further polish. A session with no text fails.
- Offline Pinyin typing does not depend on voice resources, microphone permission or AI.

## Manual check

In a native editor and a browser, check hold and release, then double-tap and dictate for five minutes with polish on. Start over a selection and check that only the first segment replaces it. Watch for flicker, repeated context and stalled commits. Repeat with Esc partway through, then switch fields or apps mid-session. Earlier commits should remain and late results must never enter the new field.

Implementation invariants are in [application contracts](Docs/ApplicationContracts.md#voice-input-invariants).
