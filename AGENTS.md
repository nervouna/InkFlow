# Workspace Instructions

Solo project. Keep changes small and direct; prefer deleting code over adding guards, layers or process.

Goals that decide trade-offs, toward the fastest and most intelligent IME:

- No regressions in cold-start time, key-press latency or text-rendering latency.
- Ranking: the [first-choice target and ship rule](docs/input-quality-metrics.md#the-first-choice-target).
- Offline Rime typing works without AI, downloads and telemetry. Network, disk and SQLite work stays off the
  key-event path.
- Try existing Rime capabilities and configuration first for dictionary, learning and ranking changes.
- Quality telemetry improves ranking and English mixing; it stays observational and free of secrets. AI stays off
  by default.

## Code

- Run `bash scripts/check.sh` before committing: the comment, style and documentation lints CI runs.
- Leave untouched code formatting as it is.
- Shared core: [portable runtime guide](Core/Portable/README.md); new platforms:
  [migration design](docs/portable-core-migration.md); module ownership: [architecture map](docs/architecture.md).
- macOS: [build](macOS/DEVELOPMENT.md#build-and-try-the-development-version),
  [tests](macOS/TESTING.md#which-tests-to-run), [known failures](macOS/DEBUGGING.md).

## Verify

- Verify changes to default input behavior with a user action and an observable result under default settings;
  verify PRs that touch one input path together.
- The user checks typing, focus and Settings behavior. Give them one or two lines on what to try and leave
  follow-up to them. Installing or activating an input method requires explicit user approval.

## Git and GitHub

- Follow the `orchestrate` skill and the [PR template](.github/pull_request_template.md). A small change (docs, a
  single-file fix) may skip its own issue; its PR says `Refs #N` to a tracking issue.
- Use `Fixes #N` if the PR completes the issue and `Refs #N` otherwise.
- Use `.worktrees/<name>/` for extra worktrees. Stage files by name.
