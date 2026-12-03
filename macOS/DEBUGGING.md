# Debugging index

Known failures: symptom, cause, fix, and where to look. Git history has the full investigation notes.
See [application contracts](Docs/ApplicationContracts.md) and the [test harness notes](Docs/TestHarnessContracts.md) for implementation details.

## Logs and diagnostic archives

Unified log subsystem `io.damao.inputmethod.inkflow`; categories `startup`, `input`, `dictionary`, `ai`, `voice`, `termination`:

```sh
/usr/bin/log show --last 1h --style compact \
  --predicate 'subsystem == "io.damao.inputmethod.inkflow" AND category == "input"'
/usr/bin/log stream --style compact \
  --predicate 'subsystem == "io.damao.inputmethod.inkflow" AND category == "ai"'
ps -Ao pid=,etime=,comm= | rg '/InkFlow.app/Contents/MacOS/InkFlow$'   # match PID to the installed app
```

Logs contain only fixed labels, random correlation IDs, status and timing — never text, Pinyin, candidates, keys or URLs. Keep it that way.

- **Startup:** one `run` UUID per process; each stage has a paired begin/end `span`. A begin without an end means pending work or a process exit, not necessarily a deadlock.
- **Input:** per activation, `firstKeyEntered` → `firstKeyCompleted` (with outcome), then `deactivationEntered/BeforeSuper/AfterSuper/Finished`. A missing checkpoint points at that interval; correlate PID/time with `~/Library/Logs/DiagnosticReports/` before blaming InkFlow or macOS.
- **AI:** gate → `scheduled` → `dispatched` → HTTP status/elapsed → `shown` → `adoptionRequested` → `insertionIssued` → `insertionReturned`, all with the same attempt ID. No dispatch: check the gate reason (config, secure input, candidate visibility, mark). `insertionReturned` doesn't prove the editor displayed the text. Paid live check (explicit approval only): `test-ai-headless.sh --live /abs/path/ignored/.env`.
- **Dictionary:** errors at error level, long payloads split into `part=i/n` chunks sharing an event ID.

**Diagnostic archive:** Settings → 反馈与诊断 → 导出日志: pick 最近半小时, 最近24小时 or 最近七天, then **导出** saves a ZIP (open `manifest.json` first, then `events.jsonl`, `summary.json`; timestamps are UTC Unix ms). Stored in `~/Library/Application Support/InkFlow/Diagnostics/`, capped at 7 days / 50 MiB. If InkFlow can't start, copy only that directory plus matching DiagnosticReports. Archives exclude `quality.sqlite3`, preferences, document text and audio. Nothing is uploaded automatically.

## Input disappears until switching to ABC and back

**Cause:** `EXC_BAD_ACCESS` in `-[_IMKServerLegacy deactivateServer_CommonWithClientWrapper:controller:] + 368`. The IMK server keeps a non-zeroing pointer to the last `IMKCandidates`; after a controller released its panel, deactivation messaged the freed panel (`isVisible`). Seen on macOS 26.6.2 with v0.4.1 and v0.4.4.

**Fix:** `NativeCandidateLifetime` (owned by bootstrap) retains the latest registered panel per server, linked weakly via an Objective-C association. Controller teardown hides its panel and submits an empty candidate array. `test-controller-initialization.sh` covers release → native deactivation. To reproduce the OS behavior (unlocked GUI session, outside the sandbox): `probe-imk-candidate-lifetime.sh --inspect | --keep-alive | --zombie`.

## Settings disappears after first microphone authorization (GitHub #3)

**Cause:** Settings used accessory activation; the permission prompt handed activation back to the previous regular app, leaving Settings behind it.

**Fix:** `IFSettingsWindowController.present()` switches to regular activation (Dock icon and Cmd-Tab while open); closing returns to accessory. No focus retries or floating levels. Diagnostics: `test-settings-ui.sh --settings-window-lifecycle`, or `--microphone-reproduction` for a real prompt (bundle ID `io.damao.inkflow.microphone-reproduction`; reset with `tccutil reset Microphone <that ID>`, never production).

## Slow cold start vs app-switch delay

The bundled `RimePrebuilt` engine starts before the IMK server is created, and the Rust core reads the context-ranking index (`pinyin_simp.context.bin`, generated with the dictionary and read whole into memory) while it starts, so candidate order is ranked from the first key. Downloaded-dictionary recovery loads in the background and switches in only when all sessions are idle. Activation spans in the same run/PID are client callbacks, not a new process. `RimePrebuilt/inkflow-cache.json` binds bundled resources; an invalid packaged cache reports the engine unavailable rather than running synchronous maintenance. Tests: `test.sh startup-diagnostics dictionary-activation`; `test-serving-startup.sh --native` for a real candidate panel.

## English mixed input drops or reorders Pinyin

Uppercase English dropping the following Pinyin, and English stealing unfinished Pinyin or filling later positions, are governed by rules 2 and 5-7 of [Candidate behavior and ownership](../.agents/skills/inkflow-mixed-input-maintenance/references/rules.md#candidate-behavior-and-ownership). Tests: `test-prepare-rime.sh`, `DeploymentTests.swift`, `engine-english`.

## AI: local Ollama Qwen reports an incomplete suggestion (GitHub #4)

**Cause:** With `qwen3`/`qwen3.5` on Ollama, thinking consumed all 256 tokens (`finish_reason=length`, empty content).

**Fix:** For those families on loopback port 11434, send `reasoning_effort: "none"` (Ollama maps it to `think: false`). Other hosts, ports and models are unchanged.

## AI: Tab removes the Pinyin but the suggestion doesn't appear

**Cause:** Adoption refreshed an empty composition (clearing the client's mark) before inserting at a cached explicit offset; Codex dropped that insertion.

**Fix:** Same order as ordinary commits: clear Rime internally, release mark ownership, `insertText` once with `NSNotFound` while the mark is still present, then refresh.

## Vertical candidate panel minimum width

No public API. After setting font and direction (which rebuild traits), set `lineDefaultLength = 150` through the guarded private `_private` → `candidateWindowController` → `layoutTraits` path (`double` ABI). Skipped if a selector is missing. `setPopoverMinimumSize:`, `setWindowShouldAdjustToTotalCandidateSize:` and `setWindowSizeCanShrink:` don't work.

## Candidate font setting doesn't change rendered text

`setAttributes:` stores the font but the native `itemLayout` stays at 16 pt. Also call the private `setFontSize:` (`double`) when the panel responds to it.

## Cursor input switcher icon disappears when selected

**Fix:** `TISIconIsTemplate = true` at bundle and mode level (the `Template` filename suffix isn't enough). The switcher still shows the Ink badge rather than a bare glyph — accepted. `tsInputModePaletteIconFileKey` and `TISIconLabels` have no effect. Don't kill `CursorUIViewService`.

## Input menu disappears after a local update (macOS 27)

**Cause:** While the bundle path was briefly missing during replacement, macOS rebuilt its private UI-order cache (`AppleInputSourcesInUIOrderPasteboard`) with only ABC. Restarting `TextInputMenuAgent` also causes a brief flicker, so `bash macOS/scripts/refresh-menu.sh` (which restarts it to refresh a stale name or icon) stays a manual step, never part of an install.

**Fix:** `install.sh` and the package use `register-input-source`'s atomic replacement (see the [input-source lifecycle](Docs/InputSourceLifecycle.md)) and no longer restart the menu agent. Installer's own bundle replacement leaves the path missing for a few hundred milliseconds (probe, 2026-10-16), so the package stages its payload in `/Library/Application Support/io.damao.inkflow.installer` and `postinstall` swaps it in. **Manual recovery:** remove and re-add InkFlow in Keyboard Settings. AX dumps and menu-bar screenshots are unreliable detectors here.

## Blank name or icon in Keyboard Settings

Keyboard Settings has its own stale cache. Quit System Settings and its `KeyboardSettings` extension, back up and remove `com.apple.IntlDataCache.le` and `.le.kbdx` from `$(getconf DARWIN_USER_CACHE_DIR)/com.apple.Keyboard-Settings.extension`, then re-add InkFlow.

## InkFlow greyed out or bounced back to ABC (GitHub #310, #312)

**Cause:** while any app holds Secure Event Input (typically a browser with a focused password field, even in the background), macOS 27 revokes input methods installed in `~/Library/Input Methods` within milliseconds of activation. Apple's Pinyin and package-installed input methods in `/Library/Input Methods` keep working. InkFlow stays enabled in TIS and the AI gate logs `reason=secureInput`. **Check:** the 安全输入 line of a 反馈 report, or `ioreg -l -w 0 | grep SecureInput`. Neither names the holder: the PID is whichever app was frontmost when Secure Input was turned on. **Fix (#312):** InkFlow installs in `/Library/Input Methods`; an app new there needs one logout and login first. **Workaround on an older per-user copy:** leave the password field, close its tab or quit the app, or run the package.

## Enable API succeeds but the input method stays disabled

`TISEnableInputSource` only opens System Settings for third-party IMEs. Add InkFlow there, then check: `macOS/scripts/register.sh "/Library/Input Methods/InkFlow.app" --verify-enabled`.

## Dictionary activation waits or falls back

The switch waits until every live session (including inactive clients) has no composition or pending commit; a controller holds a delivery lease during `insertText`/marked-text callbacks. Finish or cancel composition in each client. After an interrupted process, recovery validates the confirmed cache, then tries the previous version, then the bundled dictionary. Test: `test.sh dictionary-activation` (needs `build.sh`).

## Settings GUI tests: no accessible content or window won't activate

Run in a logged-in, unlocked session with Accessibility access. The harness reads SwiftUI's lazy accessibility tree from a child process ([fixture notes](Docs/TestHarnessContracts.md#native-controller-and-settings-fixtures)). A timeout reports the foreground app's bundle ID/PID.

## Disabled prediction item looks clickable in the input menu

IMK serialization enables any item with an action. An unavailable item needs both `isEnabled = false` and a nil action.

## Dictionary error details missing from accessibility

An `accessibilityIdentifier` on a SwiftUI `DisclosureGroup` overrides its descendants' identifiers. Put the identifier on the diagnostic text instead.
