# Contributing

InkFlow is a personal project, developed and used daily by one person. Bug reports and fixes are welcome. For a new feature or a larger change, open an issue first so we can agree on it before you write code.

## Reporting a bug

Use **反馈** (Feedback) in InkFlow's Settings: it opens a GitHub issue with your version and system details filled in, and can attach the last ten minutes of logs. You can also open a [bug report](https://github.com/nervouna/InkFlow/issues/new/choose) directly. Leave out anything you typed that you would not want public.

Security problems go through [SECURITY.md](SECURITY.md), not issues.

## Building and checks

[AGENTS.md](AGENTS.md) holds the project's rules and the commands for building and testing. Before you open a pull request, run:

```bash
bash scripts/check.sh
```

and the tests for the part you changed: `bash Core/Portable/test.sh` for the shared core, `bash Core/scripts/test.sh` for the Swift core, `bash macOS/scripts/test.sh --help` for the macOS test units. CI runs the same checks.

Changes to ranking need evidence from paired replay, as AGENTS.md describes; a change that only looks better on a few examples will not be merged.

## Pull requests

- Commit messages follow lowercase [Conventional Commits](https://www.conventionalcommits.org/): `fix(dictionary): …`, `docs: …`.
- The PR body must reference an issue with `Fixes #N` or `Refs #N`; CI checks this.
- The template's delivery record is for the maintainer; leave it empty.
- Keep a pull request to one change. Untouched code keeps its formatting.
