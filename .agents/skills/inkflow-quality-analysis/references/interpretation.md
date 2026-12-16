# Interpreting recorded quality

How to read `quality.py` results; the script's SQL defines the fields.

## Units, filters and the calendar

Filters keep whole compositions that contain a matching decision; decision, composition and commit totals have
different units.

## Measurement fingerprints and pooled rates

`ranking_fingerprint` is forensic provenance, not the series dimension; `measurement_fingerprint` (schema, metric
and collection rules) is the 统计口径; `build_identity` is traceability only.
Personalization/user dictionaries remain mutable and are not frozen by a
fingerprint, so identical fingerprints do not establish identical learned state.

Pooled raw counts remain available, but `top1_rate`, `radj_rate`, `top3_rate` and `top1_match_rate` are null unless the
entire pooled cohort has exactly one known measurement fingerprint. `quality_rate_status` and
`composition_rate_status` say why a rate is null.

## Denominators and ranking evidence

| Field | Exact cohort or meaning |
| --- | --- |
| top1_kept / known_rank_with_window / radj_rate | R-adj (T3), the kept first-choice rate. Divide regular rank-1 decisions kept under C-rev by all regular known-rank decisions with an observed commit window. Each segment decision shares its commit's outcome. |
| top1_reverted | Observed rank-1 decisions taken back by leading Cmd+Z or leading deletions covering a positive commit length. Unobserved decisions count toward neither kept nor reverted. |
| pair_unavailable | `pair_id` is missing for pre-hash records, selected prefixes, unknown consumed spans and records written without the key |
| learned_misses / learned_miss_share | misses whose selected candidate `type` is `user_phrase`, `english_personal_1` to `english_personal_3` or `mixed_personal_0` to `mixed_personal_3` (the learned set); share over `misses`, the interim L-avoid proxy, which undercounts because a learned word can also be a first-time dictionary miss |
| misses_with_provenance | misses whose selected candidate has a non-empty `type`: the evidence coverage of the share. Records from before candidate types (#129) and candidates without evidence carry none, so the share undercounts until they leave retention |

`trend` and `summary` report R-adj beside R1, including `by_selection_length` and the 95% bounds
`radj_wilson_low` and `radj_wilson_high`. A wrong choice left in place still counts as kept.

No presentation value proves visual exposure; issued insertion is not document readback.

An arrow across a page counts as a page turn and a move; never sum them.

### Deletions and post-commit windows

`operations_json.inputBeforeDeletion` is absent in text-free and older records, so absence is no evidence of no
deletion; only `inspect` shows it.

A window rides the next composition; read it by its commit (`inspect` `windows`, `observations` `window_*`). It
counts Backspace, Forward Delete, Cmd+Z, printable ASCII and Cmd+V until `next_code`, `client_changed`,
`deactivated` or `timeout` after `QualityLimits.postCommitWindowSeconds`; `leading_*` stop at the first typed or
pasted key.

A commit with no window was not observed, which is not zero deletions: records written before the field existed, a
commit without an insertion, secure input, engine teardown and a record the store dropped all leave none.

### Composition and commit counters

A composition without decisions takes its run's fingerprint, because those versions are build constants of a
process.

| Field | Exact cohort or meaning |
| --- | --- |
| commits_with_window / reverted_commits / revert_rate | C-rev. Counted from `commits` and `windows`, not `observations`, which repeats a window on every decision; a NULL or 0 length reverts only by Cmd+Z; a carrier after `--until` is still read |

### Learning effectiveness

Voice-alias deletions are not recorded; candidate filters make the section unavailable because events carry no
candidate identity.

## Text-free records

`ranking-issues` and `inspect` text need text mode; `coverage.text_free` counts what was left out.

## Coverage limits

Only visited pages and decision snapshots are retained; unseen candidates are not enumerated.
Tentative segments become committed only through verified final paths. Undo can
mark a decision reverted; ambiguous edits and interruptions remain explicit.

The event path only submits bounded in-memory envelopes.
An abrupt exit loses the asynchronous tail, and drops cannot be attributed to filters.

Recorder counters cover every run in the DB and ignore filters; they are coverage context, not a drop denominator.
