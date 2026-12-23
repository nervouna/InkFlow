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

### Keystrokes per committed character

For IME Battlegrounds, cite KSPC alongside top-1 and top-3 as a measure of effort. Scoring weights are unchanged.
Compare only the same `kspc_definition_version` and measurement fingerprint. Version 2 reports each fingerprint
in `summary.kspc_cohorts`. Pooled rates require a single known fingerprint. Trend uses its latest compatible
fingerprint and lists other compositions in `metric_scope`. A decision `--kind` filter suppresses all KSPC rates.

Each composition contributes once. `kspc_input` equals `kspc_compositions` plus the counts in `kspc_exclusions`.
The first applicable exclusion wins, in this order.

1. Unknown or conflicting measurement attribution across **all** decisions, including ambiguous exact config filters.
2. Any outcome except committed, then voice or AI adoption.
3. Zero or multiple commits, then any non-candidate kind (including raw Return, ASCII, forced flush and mode
   toggle), then insertion not issued.
4. No valid regular Space, digit or panel decision linked to the commit. Partial selections can share a final commit.
5. Output without Han, including English, symbols, numbers and emoji. Mixed output with Han qualifies. For redacted
   text require a valid linked Chinese decision. A mixed label alone is unclassified.
6. Missing, negative or noninteger keypresses, then missing, nonpositive or noninteger character count.

`kspc` divides total composition keypresses by total issued Unicode scalars (`character_count`), even for
subsequently reverted commits. Zero-key and text-free compositions have separate counts. Keys already include
selection and editing. Page requests, turns, moves, preedit edits and keyboard or panel selections are independent
diagnostics. A cross-page arrow counts as both a move and a turn. Panel actions add no key.

`kspc_key_kinds` partitions `kspc_timing_keypresses` only for complete version 1 timing with zero drops and
one sequential sample per key. Navigation covers paging and candidate moves. Editing covers Backspace, Delete and
caret movement. Space and digit samples alone do not prove selection. Check `kspc_timing_coverage` before comparing.

`kspc_base_covered` uses only commits with observed windows. On those same characters, `kspc_correction` counts
Backspace, Forward Delete and Cmd+Z once per action, and `kspc_adjusted` includes both costs. Zero denominators
give null. `kspc_window_coverage` and `kspc_character_coverage` give the observed shares of commits and characters.
A zero-action window counts. Missing and invalid windows remain unknown. Identical copies count once. Conflicts,
unknown end reasons, elapsed times outside 0–10000 ms and missing or invalid integer correction counts invalidate
the window. Coverage measures observation, even when the window ends early. Deletes can be unrelated, so adjusted
KSPC estimates observed editing burden and cannot establish a mistake or retained text.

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

`summary.recording_runs` retains the lifetime totals for the selected source. Both `summary` and `trend` report
`recording_window` for the inclusive start and exclusive end. Recorder statistics respect `--source` and ignore
app, configuration and kind filters. For multiple sources, read `by_source` to see each device's gaps.

`runs` lists overlapping runs with their cumulative counters. Only `contained_totals` belong entirely to the
window. `boundary_totals` include the whole of each run crossing a bound. `open_totals` are snapshots of runs
without an end. Neither can be prorated. Identity drops overlap other drop counters. Errors count operations
and can affect multiple records.

With both bounds, `days_with_run` lists local dates touched by any run, even with no typing. An open run
establishes coverage through its start or its latest retained composition end or effectiveness event, whichever
is later. Open rows last seen before the window count only in `unconfirmed_open_runs`. Later days with no
confirmed run are `days_unknown` when an open run could extend into them. `days_without_run` lists the
remaining dates with no retained run evidence. Retention and abrupt exits can hide activity. All three date
lists are null when either bound is absent.
