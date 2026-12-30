---
name: inkflow-quality-analysis
description: Review InkFlow's recorded input quality with calendar trends, version annotations, charts and evidence from prior compositions. Use for recorded quality, including scoring a ranking change on recorded decisions; not for live input diagnosis or designing ranking changes.
---

# InkFlow Quality Analysis

Run [quality.py](scripts/quality.py) with `python3`; each command has `--help`.

## Routine review

Use 7 days for a short check and 28 days for a broader review. Example for 7 days:

```sh
query=.agents/skills/inkflow-quality-analysis/scripts/quality.py
charts=$(mktemp -d)
python3 "$query" trend --days 7 --chart "$charts"/inkflow-quality-7d.svg --format json
```

Present the SVG and daily, 7-day and 28-day Top1 and Top3 rates with the time scope, valid and unknown evidence,
the shared known-rank denominator and version markers. Show R-adj beside Top1 overall and by selection length,
with its own observed-window denominator and the count of reverted first choices. Report each rate with its 95%
Wilson interval and a zero denominator as unavailable. Use the task's temporary directory for charts unless the
user requests a durable artifact.

Use calendar date as the primary axis and app versions as annotations. The routine series uses the applicable
measurement fingerprint and never pools rates across fingerprints. Call it “统计口径” in user-facing reports.
Read [interpretation](references/interpretation.md) before reporting rates or comparing configurations.

## Ranking acceptance

Freeze the model, including any distilled model, and thresholds before the independent assessment window.
Keep training, teacher scoring and tuning outside it. Use the same time zone and exclusive local end date
for both arms. This example assesses the 84 complete days through December 15, 2026.

```sh
query=.agents/skills/inkflow-quality-analysis/scripts/quality.py
cases="$(mktemp -d)/cases.jsonl"
python3 "$query" replay-cases --formal --until 2026-12-16 --output "$cases"
```

Choose a new file outside the repository. It contains typed text. Delete it after scoring. Report the window,
days with cases and first and last case dates. A day without cases need not indicate missing history.
Treat partial history as exploratory. For exploration, omit `--formal` and optionally set `--since` and `--until`.

## Diagnostic checkpoints

Before the window, record the candidate and baseline revisions, frozen parameters, device, measurement fingerprint,
local dates and pass rule in the candidate issue. Use `quality.ReplayCheckpoint` from the scripts directory with
`issue` (number), `candidate`, `parameters` (tuple of frozen arguments), `pass_rule`, `measurement`, `days` and
`until` (exclusive local `datetime.date`). Use one retained local database per device. Between checkpoints report
only `plan.coverage(db_path)` to #327. Readiness refers to the calendar. Text-free decisions and gaps stay separate.

On or after the declared date, call `plan.score(db_path, rule)`. The trusted offline function
`rule(occurred_at, raw_input, preceding_context, candidates, *parameters)` returns the baseline and proposed
leading texts as a tuple for every list. Keep both unchanged when the rule does not apply. For history, pass
`observe=callback` to score. It receives the same four inputs followed by the selected text only after scoring that
decision. Start each run with fresh in-memory state. Neither callback may log, save or transmit inputs. The helper
rebuilds a private replay and removes it on exit. Report only aggregate coverage, exclusions and paired counts.
`distinct` uses the first observation of each (raw input, selected text) pair in the window. `repeat` counts later
ones. Checkpoints are exploratory even at 84 days. Use the independent formal replay above for release.

## Other questions

| Task | Command and evidence |
| --- | --- |
| Check coverage or measurement identities | `summary`. See [units and filters](references/interpretation.md#units-filters-and-the-calendar). |
| Investigate recurring alternatives to first-page Top1 | `ranking-issues`. Use `--min-count 1` for individual cases, then `inspect COMPOSITION_ID` with the returned IDs. Check compositions before calling a pair a ranking issue. |
| Measure key intervals, last-edit waits or candidate visibility | `timing`. |
| Check how quickly learning takes effect and how long it lasts | `learning --days 28`; check `pair_coverage` before trusting rates. |
| Score the replay file | Once the portable core is built, `cargo run --release --manifest-path Core/Portable/Cargo.toml --bin replay` prints its usage and reports fixed, broken and McNemar p on distinct pairs for the ship rule in AGENTS.md. Report `reverted_relabelled` and `reverted_excluded` beside it. |
| Analyze one or more devices' exports | Use repeatable `--input` with a file or a folder of weekly exports. Add `--exports-only` to analyze those files alone, and always on the exporting Mac when reading its own weekly folder: with the local database the overlap is refused (exit 2). See [cross-device analysis](../../../macOS/QUALITY-EXPORT.md#analyze-on-another-computer). |

Use `--format json` for inspectable results. Missing evidence stays unknown. Disclose text-free coverage
when `coverage.text_free` is nonzero. Results from a test database describe the fixture.

`export --output NEW.json` can write raw input history from records with text capture enabled. Run it only
when explicitly asked. See [text-free evidence](references/interpretation.md#text-free-records) and
[export and transfer](../../../macOS/QUALITY-EXPORT.md#export-and-transfer).
