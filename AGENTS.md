# Workspace Instructions

Solo project. Keep changes small and direct; prefer deleting code over adding guards, layers or process.

Goals that decide trade-offs, toward the fastest and most intelligent IME:

- No regressions in cold-start time, key-press latency or text-rendering latency.
- Ranking: 28-day Chinese top-1 at least 95.5% (Wilson lower bound 95.0%), top-3 at least 99%, paged selections at
  most 0.4%, and per selected length 1 char 93%, 2 chars 96.5%, 3+ chars 99%; 97% is the long-term goal. A ranking
  change ships when paired replay gives fixed - broken > 0 with McNemar p < 0.05 on 84 complete local days
  (`quality.py replay-cases --formal --until YYYY-MM-DD --output FILE`, exclusive end). Freeze models, including
  distilled models, and thresholds before that independent window. Partial history is exploratory.
- Offline Rime typing works without AI, downloads and telemetry. Network, disk and SQLite work stays off the
  key-event path.
- Try existing Rime capabilities and configuration first for dictionary, learning and ranking changes.
- No new platform or frontend without a device the owner types on every day.
- Quality telemetry improves ranking and English mixing; it stays observational and free of secrets. AI stays off
  by default.

## Code

- Run `bash scripts/check.sh` before committing: the comment, style and documentation lints CI runs.
- Leave untouched code formatting as it is.
- Shared core: `bash Core/Portable/test.sh`; Swift core: `bash Core/scripts/test.sh`.
- macOS: `bash macOS/scripts/build.sh` stages `build/InkFlow.app`; `bash macOS/scripts/test.sh --help` lists the
  test units.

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
