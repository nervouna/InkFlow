# macOS application contracts

## InputMethodKit and presentation

`InputController` implements synchronous legacy callbacks on the main thread. The superclass prevents
inferred Sendable conformance. Keep non-Sendable arguments within synchronous `MainActor.assumeIsolated`
scopes. The menu is returned synchronously to IMK through a local slot because the actor callback
requires a Sendable result. Menu actions receive IMK action dictionaries. The server may retain the last
panel after controller teardown, so teardown hides it and clears its data. The process owns one
immutable selection-key layout because the panel borrows it. The lifetime owner retains the most
recent panel and reaches the owner through a weak association because the panel retains the server.

Swift always sets the public panel attributes. The guarded Objective-C binding
uses the protected SDK reference to adjust vertical width after direction and font changes, which
rebuild native traits.

`InputControllerCore` lets AI consume only plain Tab. Presentation follows the offline state
transition. Mirror the engine's applied settings, which can lag the requested settings until the
composition boundary. Reserve or end the old composition before delivering text to an IMK client,
because a client callback can synchronously start another composition. Cmd+Z and Cmd+V pass through
Rime like unsupported chords. Their distinct recorder event codes retain the edit classification.

`Context` takes a bounded UTF-16 prefix of committed text. The client can widen a request to include
a full surrogate pair. Only text strictly before the anchor qualifies, outside an existing mark or
selection. `InputRankingContext` captures it at composition start only. Later keys, selections and
flushes retain displayed order. The engine clears the prefix when composition ends. This glue is
kept separate from AI so the build can audit offline ranking inputs by file.

The active composition's visibility tick reads the native panel state even when AI is disabled.
IMK can show the panel asynchronously. The tick reads no document text. Status feedback is passive
and anchored by the public caret API. Panel geometry uses bottom-left screen coordinates and
falls back to the same horizontal anchor below the caret. The thunder effect reuses a click-through
overlay with a few animation layers per action, after delivery, and honors Reduce Motion.

## AI suggestions

`AISuggestionCoordinator` owns one attempt per unchanged composition, including failures. Document
and UI callbacks remain synchronous on the main actor, with only the service operation asynchronous.
Range reads can reenter the controller. The validation hook runs before controller-authored edits
and on the visibility tracker without reading document text or starting inference. After a validated
mark edit, rebind only the presentation ranges and keep the original request and deadline. Wait for a
native panel with the same deadline and a weak session reference so an abandoned session can deallocate.
Capture surrounding text once per request. Missing text is valid and reported only as availability.
An inconsistent document length can clip the suffix only when consistent with the controller's mark.

The companion AI panel takes neither focus nor pointer input. Place it where the entire panel fits
without covering candidates or skip presentation. Include the text field inset in the width calculation.

`AIChatCompletions` shares a process-lifetime ephemeral session across controllers, with each task
independently cancellable. HTTPS is required away from the loopback host and redirects are refused.
On the local Ollama endpoint, Qwen 3 and 3.5 use the thinking override (GitHub #4).
`AISettings` suppresses Keychain UI at startup and publishes updated settings only after the
credential write succeeds. Diagnostics emit allowlisted names and scalar metadata, never document
text, provider bodies, configuration or arbitrary errors. Notice-level events remain available
for investigation. Tests receive the same allowlisted events as the system log.

## Diagnostics and lifecycle

`StartupDiagnostics` reports only fixed labels, timing and Boolean delivery facts. First-key timing
sections emit after the synchronous operation returns. Logs contain no key metadata, text, candidates,
document values, client identifiers, paths or error descriptions. Tests read the same safe records.
AppKit exits after termination notifications, so `ApplicationLifecycle` owns cleanup. Interrupt
recorders and destroy sessions before closing the store. Startup-failure cleanup bounds the synchronous
bridge in addition to its individual store budgets. Diagnostics flushing is best-effort at termination.

`LocalDiagnostics` serializes disk work off the caller and never holds the submission lock during
I/O. A directory lock coordinates distinct process runs. Export lock contention keeps the bounded
queue for a later retry. Walk directory components with `O_NOFOLLOW`. Leave ancestor modes and
contents alone. Failed bookkeeping must preserve data already read. Compare timestamps in
the archive's integer Unix-millisecond time base to avoid fractional boundary errors. Decoding on-disk
records excludes unknown fields and corrupt records. Version/build metadata is restricted to release tokens.
Leftover `incident_*` files from builds that saved incidents stay in the rolling log's age and
capacity budget so cleanup still deletes them; they are never read. A leftover `incident.next`
temporary file is deleted under the directory lock.

`DiagnosticArchive` cleans old staging directories at activation and export. A process lease keeps
an active export alive. A lease-free stage is abandoned if found while holding the root lock, which
serializes stage and lease creation. Project bounded regular `.ips` files into a finite summary at
read time, without following symlinks in the report path. Classify `EXC_RESOURCE` and `EXC_GUARD` as
unsupported because their fatality varies. Accept string, Boolean and numeric forms of crash flags.
Settings dependencies perform side effects only on explicit actions, with fixtures supplying the
store, filesystem and reporting boundaries.

## Dictionary and personal data

`DictionaryCoordinator` owns requests across Settings window closure. Restrict its unified logs to
source, protocol and worker diagnostics and split payloads at scalar boundaries to stay within the
OS's roughly 1 KiB log entry size. Document context and learning data are excluded. `IFSandboxedWorkerLauncher`,
used by `DictionaryWorkerRunner` and the personal-data backup worker, launches each worker through `sandbox-exec`.
Preparation, the worker runner and its sandbox, activation and startup recovery are in the
[dictionary lifecycle](../../Core/Docs/dictionary-lifecycle.md).

The personal-data backup uses an explicit missing value for an absent dictionary, distinct from an
empty dictionary. Validate nested round-trips because Codable silently ignores unknown fields.
The sandboxed worker closes staged copies before the core snapshots them. It stages inside the
candidate root because replacing a file through the normal atomic writer uses a directory outside
that root. Preserve ambiguous or unreadable artifacts for recovery, without following links. Native
diagnostics can carry dictionary text and stay out of macOS log and feedback records. The backup's
UserDefaults wrapper transfers access to the existing thread-safe owner.

The rollback-first journal covers exactly three native dictionaries and the allowlisted preferences.
Write the original-presence record before moving staged files. Recovery can see an interrupted
forward move before its rename and a restoring phase after its rename. Atomic writes and file
synchronization handle process interruption. If finalization fails, hold the reservation and block
further input and personal-data writes until the next startup resolves the authoritative journal.

## Settings and updates

The process-local argument domain alone can select the isolated credential store used by the
production initializer harness. Canonicalize old independent input preferences before publishing
a composition snapshot. Persist the user's quality-recording preference even if the writer has failed
for the current process. See [quality export](../QUALITY-EXPORT.md) for retention and scheduling.

Accessory apps have no storyboard main menu. An Edit-only menu handles Command-V but leaves Command-W and
Command-M unbound. Settings and personal-learning presentation install the application, File, Edit and Window
menus with standard nil-target actions, so AppKit routes commands to the active window or field editor.
Repeated presentation reuses the same menu items. The background input method has no Quit command. Check
closing, minimizing, hiding and field editing in the app.

AppKit owns the window constraints across SwiftUI pages. Shortcut capture uses the native button
under the accessibility proxy and receives events only while the button is first responder. Permission prompts need regular activation (GitHub #3).
The About view uses the version and build to locate the corresponding source archive attached
to the release.

An input method rarely quits during normal use. `IFUpdateIdleInstaller` checks a waiting update's handler on a
timer outside input processing. The handler sends the downloaded archive to the
[root update helper](UpdateHelper.md#app-side).

## Diagnostic events

Diagnostic storage is platform-injected. Importing the engine creates no persistent diagnostics.
Automatic events accept source-defined finite labels, UUIDs and numbers. Run ID and PID separate
client switches from process startups. Do not conform user-text wrappers as labels or include
arbitrary error descriptions, URL or app identifiers, paths, SQL, configuration or document text.
Dictionary source and worker errors cross process boundaries with string codes. Only the allowlisted
codes reach diagnostics. Omit uncontrolled `userInfo`, file names and stderr. Diagnostic fields
stay separate from the dictionary journal and manifest.

## Voice input invariants

The ASR feed is deliberately off-main. Lock converter access and stream termination together.
The input callback consumes a borrowed tap buffer only within the locked synchronous conversion;
no borrowed buffer escapes. Signal real end-of-stream to drain converter priming and trailing samples.
Stop the feed explicitly even when `SpeechAnalyzer.start` returns after analysis begins. Validate the
transcriber's range contract before correction or insertion. Final segments arrive once and in order.
Only the last eight characters feed the next reranking decision. The session bounds pending
text and marked text, excluding earlier commits. The volatile text is the unfinished suffix.
Only continuous dictation has silence and backstop timers. Both request ordinary finalization.
Finalize only after the result stream and audio finalization have both ended. A completion
callback can synchronously start the next session.

InputMethodKit can activate a replacement controller before deactivating the old one. Only the
synchronous notification for the original client can address it, and no later cleanup retains that
client. Range reads, native input identifiers, diagnostic sinks and service cancellation can reenter
the controller. Remove the token before cancelling the service, recheck ownership after each external
call, and relinquish mark ownership before inserting each segment.
Keep the target through the stream, replace any initial selection only once and mark the remaining
queue and volatile suffix after each insertion. Capture learning and alias retention per insertion.
Recheck focus, epoch, app and secure input after the native identifier lookup. The optional TSM
document interface can leave the selection unknown without blocking typing. Selected-text
transactions leave the mark with the host and perform no post-delivery read for learning. Unknown
learned values keep their generation for ASR fallback invalidation.

A chord modifier release ends held dictation without counting as a tap, and taps can release them
between presses. Pass through a reentrant edit while preserving the release edge of a held key.
The platform schedules wakes, and the core owns the deadline so an early wake can be rescheduled.
Preparation is explicit or uses the authorized startup task. The process-only diagnostic fixture opens
neither audio nor network resources. Without polishing each final commits immediately. With polishing,
finals accumulate until recognition ends or 500 characters are pending. Subsequent background requests
start at 100 pending characters. A wait or unsafe boundary requires 40 more finalized characters before
retrying. Three consecutive deferrals fall back to the pending transcript with aliases.

A single in-flight request can see the aliased source, up to 120 characters each of prior raw and
inserted speech, and up to 48 later finalized characters. It excludes volatile speech, document context,
Pinyin and prediction statistics. Only a unique verbatim anchor outside aliases can split the source.
Without lookahead the model must hold the final semantic unit. On stop, let background work finish
and polish all remaining finals together. Errors and deadlines fall back in speaking order. Cancelling the
task stops oversized or unsuccessful response bodies. Voice diagnostics retain fixed names, random
session IDs, segment counts and elapsed time, with each repeated reason rate-limited.
