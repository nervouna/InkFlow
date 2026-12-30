"""Query fixtures use the schema of the database created by the Swift capture test."""
import gzip
import contextlib
import csv
from datetime import date, datetime, timedelta, timezone
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import sqlite3
import stat
import sys
import tempfile
import time
from unittest import mock
import unittest

ROOT = Path(__file__).resolve().parents[3]
SCRIPT = ROOT / '.agents/skills/inkflow-quality-analysis/scripts/quality.py'
ENGINE_DB = ROOT / 'build/quality-evidence/engine-controller.sqlite3'
with contextlib.closing(sqlite3.connect(ENGINE_DB.as_uri() + '?mode=ro', uri=True)) as schema_db:
    DDL = dict(schema_db.execute("SELECT name, sql FROM sqlite_master WHERE type='table'"))
STAMP = '2026-09-06T16:00:00.000Z'
OPS = dict(keypresses=5, pageRequests=1, pageTurns=1, candidateMoves=2, preeditEdits=0)


def window(commit, end, elapsed, **counts):
    """A post-commit window as the recorder writes it into the operations of the composition after its commit."""
    return dict(dict(commitID=commit, end=end, elapsedMilliseconds=elapsed, deletions=0, forwardDeletions=0, undo=0,
                     directText=0, paste=0, leadingDeletions=0, leadingForwardDeletions=0, leadingUndo=0), **counts)


DECISION_RATE_FIELDS = tuple(f'{name}{suffix}' for name in (
    'onekey', 'learned_miss', 'learned_leader_miss', 'dictionary_leader_miss')
    for suffix in ('_wilson_low', '_wilson_high'))
DECISION_FIELDS = ('onekey_selected', 'misses', 'learned_misses', 'misses_with_provenance', 'learned_leader',
                   'learned_leader_missed', 'dictionary_leader', 'dictionary_leader_missed', 'onekey_rate',
                   'learned_miss_share', 'learned_leader_miss_rate', 'dictionary_leader_miss_rate',
                   *DECISION_RATE_FIELDS)
COMPOSITION_COUNTER_FIELDS = ('code_compositions', 'cancelled_compositions', 'edited_compositions',
                              'regular_committed_compositions', 'regular_decisions', 'kspc_compositions',
                              'kspc_keypresses', 'kspc_characters', 'kspc_text_free_compositions',
                              'candidate_commits', 'raw_return_commits')
COMPOSITION_FIELDS = (*COMPOSITION_COUNTER_FIELDS, 'cancel_rate', 'cancel_wilson_low', 'cancel_wilson_high',
                      'preedit_edit_rate', 'preedit_edit_wilson_low', 'preedit_edit_wilson_high',
                      'decisions_per_composition', 'kspc', 'raw_commit_rate', 'raw_commit_wilson_low',
                      'raw_commit_wilson_high')
OVERALL_ONLY_FIELDS = tuple(name for name in COMPOSITION_FIELDS if name.startswith(('cancel_', 'preedit_edit_',
                                                                                    'raw_commit_')))
REVERT_COUNTER_FIELDS = ('commits_with_window', 'reverted_commits')
REVERT_FIELDS = (*REVERT_COUNTER_FIELDS, 'revert_rate', 'revert_wilson_low', 'revert_wilson_high')


WINDOWS = [window('commit-a', 'next_code', 1500, deletions=2, leadingDeletions=2),
           window('commit-b', 'timeout', 10000, deletions=1, directText=1, paste=1),
           window('commit-c', 'client_changed', 250),
           window('commit-d', 'deactivated', 400, forwardDeletions=2, leadingForwardDeletions=2, undo=1, leadingUndo=1)]


def insert(db, table, **values):
    db.execute(f'INSERT INTO {table} ({",".join(values)}) VALUES ({",".join("?" for _ in values)})', list(values.values()))


def empty_db(path):
    db = sqlite3.connect(path)
    db.execute('PRAGMA foreign_keys=ON')
    db.execute('PRAGMA application_id=1229345073')
    db.execute('PRAGMA user_version=4')
    for sql in DDL.values():
        db.execute(sql)
    return db


def fixture(path):
    db = empty_db(path)
    insert(db, 'recording_runs', id='run', started_at=STAMP, status='closed', engine_version='1.17.0',
           build_metadata_json='{}', metric_rule_version=1,
           stats_json=json.dumps(dict(written=21, submitted=30, droppedBusy=2, droppedQueue=3,
                                      droppedOversized=1, errors=1, truncatedEnvelopes=1)))
    for source, event, count, reason in [
            ('voice_session', 'finalized', 4, None), ('voice_correction', 'detected', 2, None),
            ('voice_correction', 'learned', 1, None), ('voice_correction', 'rejected', 1, 'immediate_undo'),
            ('voice_alias', 'hit', 2, None), ('voice_alias', 'later_reuse', 1, None),
            ('canonical_lexicon', 'hit', 3, None), ('canonical_lexicon', 'later_reuse', 2, None),
            ('candidate_learning', 'forgotten', 3, None), ('candidate_learning', 'deleted', 2, None),
            ('candidate_learning', 'restored', 1, None)]:
        insert(db, 'effectiveness_events', run_id='run', occurred_at=STAMP, source=source,
               event=event, reason=reason, count=count)
    identities = {
        'rev1': ('fingerprint-A', 'ranking-A', 'settings-A', 'measurement-A', 'build-A'),
        'rev2': ('fingerprint-A', 'ranking-A', 'settings-B', 'measurement-A', 'build-B'),
        'rev3': ('fingerprint-B', 'ranking-B', 'settings-C', 'measurement-A', 'build-C'),
    }
    for rid, values in identities.items():
        fp, ranking, settings, measurement, build = values
        insert(db, 'config_revisions', id=rid, fingerprint=fp, created_at=STAMP,
               applied_config_json=json.dumps({'revision': rid}),
               build_metadata_json=json.dumps({
                   'sourceRevision': build, 'appVersion': '1.1' if rid == 'rev3' else '1.0',
                   'appBuild': '2' if rid == 'rev3' else '1', 'raw': rid}),
               engine_version='1.17.0', metric_rule_version=1,
               ranking_fingerprint=ranking, settings_fingerprint=settings,
               measurement_fingerprint=measurement, build_identity=build)

    def add(cid, *, outcome='committed', regular=1, issued=1, presentation='candidates_requested',
            first=True, index=0, chosen='使', kind='chinese', caret=3, context='', custom=0,
            revision='rev1', rank=4, prefix_valid=True, truncated=0):
        insert(db, 'compositions', id=cid, run_id='run', started_at=STAMP, ended_at=STAMP,
               app_bundle_id="app'quoted", outcome='committed' if outcome == 'committed' else 'unknown',
               operations_json=json.dumps(OPS), page_history_truncated=truncated, dropped_page_count=2*truncated)
        commit_id = f'commit-{cid}' if outcome == 'committed' else None
        if commit_id:
            insert(db, 'commits', id=commit_id, composition_id=cid, issued_at=STAMP, text=chosen,
                   kind='candidate' if regular else 'punctuation', insertion_issued=issued,
                   character_count=len(chosen))
        page = dict(generation=7, rawInput='shi', caret=caret, selectedPrefix='', selectedPrefixValid=prefix_valid,
                    precedingContext=context, configurationRevisionID=revision, configuration={},
                    page=0 if rank == 1 else 1, pageSize=3, highlightedDisplayIndex=0,
                    presentation=presentation, capturedAt=STAMP,
                    candidates=[dict(text=chosen, displayIndex=0, displayRank=rank,
                                     nativeIndex=0 if rank == 1 else 1, nativeRank=1 if rank == 1 else 5,
                                     type='phrase', corrected=False, evidence='0,3,n,1,0,n,phrase,0')])
        first_page = dict(page, page=0, candidates=[dict(text='是', displayIndex=0, displayRank=1, nativeIndex=0, nativeRank=1)])
        insert(db, 'candidate_decisions', id=f'decision-{cid}', composition_id=cid, config_revision_id=revision,
               commit_id=commit_id, occurred_at=STAMP, sequence=0, trigger='space' if regular else 'punctuation',
               outcome=outcome, selected_display_index=index, selected_text=chosen, text_kind=kind,
               snapshot_json=json.dumps(page, ensure_ascii=False), first_page_json=json.dumps(first_page) if first else None,
               visited_pages_json='[]', page_history_truncated=truncated, dropped_page_count=2*truncated,
               operations_json=json.dumps(OPS), regular_ranked_selection=regular, matches_custom_phrase=custom,
               unknown_rank_reason='ambiguous_candidate_text' if index is None else None,
               selected_character_count=len(chosen))

    add('a'); add('b', revision='rev2'); add('c', truncated=1)
    add('d', chosen='是', rank=1)
    add('e', first=False)
    add('f', index=None)
    add('g', outcome='reverted'); add('h', outcome='edited'); add('i', outcome='cancelled')
    add('j', regular=0); add('k', issued=0); add('l', presentation='not_shown')
    add('m', prefix_valid=False); add('n', chosen='😀', kind='emoji')
    add('o', caret=2); add('p', context='前文'); add('q', custom=1); add('r', revision='rev3')
    add('s', outcome='unknown'); add('t', outcome='interrupted')
    insert(db, 'compositions', id='raw-only', run_id='run', started_at=STAMP, ended_at=STAMP,
           app_bundle_id='other.app', outcome='committed',
           operations_json=json.dumps(dict(OPS, postCommitWindows=WINDOWS)),
           page_history_truncated=0, dropped_page_count=0)
    insert(db, 'commits', id='raw-commit', composition_id='raw-only', issued_at=STAMP, text='raw',
           kind='raw_return', insertion_issued=1, character_count=3)
    db.commit()
    db.close()


EARLIER = '2026-08-01T16:00:00.000Z'


def fake_hash(kind, value):
    """Stands in for the store's keyed hash: deterministic, 32 hex characters, no key involved."""
    return hashlib.sha256(f'{kind}:{value}'.encode()).hexdigest()[:32]


def replay_fixture(path, starts=None, *, checkpoint=False):
    """Decisions for `replay-cases` and the trend buckets, apart from `fixture` so its counts stay put."""
    db = empty_db(path)
    insert(db, 'recording_runs', id='run', started_at=STAMP, status='closed', engine_version='1.17.0',
           build_metadata_json='{}', metric_rule_version=1, stats_json='{}')
    insert(db, 'config_revisions', id='rev1', fingerprint='fingerprint-A', created_at=STAMP,
           applied_config_json='{}', build_metadata_json='{}', engine_version='1.17.0', metric_rule_version=1,
           ranking_fingerprint='ranking-A', settings_fingerprint='settings-A',
           measurement_fingerprint='measurement-A', build_identity='build-A')

    def page(raw, texts, *, number=0, context='', generation=7, facts=None, natives=None, text=True, end=None):
        """`facts` is how many leading candidates carry type, corrected and evidence (all by default).
        `end` is where the span they consumed ends in the raw input (all of it by default)."""
        candidates = []
        for index, shown in enumerate(texts):
            native = index if natives is None else natives[index]
            item = dict(text=shown, displayIndex=index, displayRank=number * 9 + index + 1,
                        nativeIndex=native, nativeRank=number * 9 + native + 1)
            if index < (len(texts) if facts is None else facts):
                item.update(type='phrase', corrected=False,
                            evidence=f'0,{len(raw) if end is None else end},n,1,0,n,phrase,0')
            candidates.append(item)
        result = dict(generation=generation, rawInput=raw, caret=len(raw), selectedPrefix='',
                      selectedPrefixValid=True, precedingContext=context, configurationRevisionID='rev1',
                      configuration={}, page=number, pageSize=9, highlightedDisplayIndex=0,
                      presentation='candidates_requested', capturedAt=STAMP, candidates=candidates)
        if not text:
            result.update(rawInput='', precedingContext='', textCaptured=False)
            for item in candidates:
                item['text'] = ''
        return result

    def add(cid, raw, texts, chosen, *, committed=None, number=0, index=None, first=None, first_generation=7,
            kind='chinese', started=STAMP, trigger='space', outcome='committed', regular=1, text=True,
            counts='written', **options):
        """`counts` is what the writer stores: its own scalar counts, nothing (before v4) or an explicit number."""
        if starts:
            started = starts.get(cid, started)
        committed_count, selected_count = counts, counts
        if counts == 'written':
            committed_count, selected_count = len(committed or chosen), len(chosen)
        insert(db, 'compositions', id=cid, run_id='run', started_at=started, ended_at=started, app_bundle_id='app',
               outcome='committed', operations_json=json.dumps(OPS), page_history_truncated=0,
               dropped_page_count=0)
        insert(db, 'commits', id=f'commit-{cid}', composition_id=cid, issued_at=started, kind='candidate',
               text=(committed or chosen) if text else '', insertion_issued=1, character_count=committed_count)
        snapshot = page(raw, texts, number=number, text=text, **options)
        selected = texts.index(chosen) if index is None else index
        if chosen and 'evidence' in snapshot['candidates'][selected]:
            snapshot['codeHash'] = fake_hash('code', raw[:options.get('end') or len(raw)])
            snapshot['candidates'][selected]['textHash'] = fake_hash('text', chosen)
        first_page = None
        if first is not None:
            first_page = json.dumps(page(raw, first, generation=first_generation, text=text, **options),
                                    ensure_ascii=False)
        insert(db, 'candidate_decisions', id=f'decision-{cid}', composition_id=cid, config_revision_id='rev1',
               commit_id=f'commit-{cid}', occurred_at=started, sequence=0, trigger=trigger, outcome=outcome,
               selected_display_index=selected,
               selected_text=chosen if text else None, text_kind=kind,
               snapshot_json=json.dumps(snapshot, ensure_ascii=False), first_page_json=first_page,
               visited_pages_json='[]', page_history_truncated=0, dropped_page_count=0,
               operations_json=json.dumps(OPS), regular_ranked_selection=regular, matches_custom_phrase=0,
               selected_character_count=selected_count)

    if checkpoint:
        for cid, choice in [('p1', '开会'), ('p2', '凯会'), ('p3', '开会')]:
            add(cid, 'kaihui', ['凯会', '开会'], choice, context='他说')
        add('missing', 'hui', ['辉'], '辉', number=1)
        add('redacted', 'hui', ['辉'], '辉', text=False)
        add('boundary', 'hui', ['辉'], '辉', started='2026-09-07T16:00:00.000Z')
        db.commit()
        db.close()
        return

    add('r1', 'kaihui', ['凯会', '开会', '开汇'], '开会', natives=[1, 0, 2], first=['开会', '开汇', '凯会'],
        context='他说')
    add('r2', 'hui', ['辉', '晖'], '辉', number=1, first=['汇', '会', '灰'])
    add('r3', 'zhunbeiwu', ['准备午', '准备五'], '准备午', number=1)
    add('r4', 'womenqukaihui', ['我们去开会', '我们去开汇'], '我们去开会', number=1, first=['我们去开会'],
        first_generation=99)
    add('r5', 'tianqi', ['天气', '田七'], '天气', facts=0, counts=None)
    add('r6', 'de', ['的', '得'], '的', facts=1)
    add('r7', 'ke', ['课', '可'], '课', text=False)
    add('r8', 'xiao', ['😀'], '😀', kind='emoji')
    add('r11', 'ke', ['课'], '课', kind='symbol', text=False, counts=None)
    add('r12', 'kong', [''], '', kind='symbol', counts=0)
    add('r13', 'pu', ['——'], '——', kind='symbol', counts=None)
    add('r9', 'pu', ['，'], '，', trigger='punctuation', regular=0)
    add('r10', 'shi', ['是'], '是', outcome='reverted')
    add('w1', 'shi', ['使', '是'], '使', started=EARLIER)
    db.commit()
    db.close()


REVERT_WINDOW = dict(deletions=2, leadingDeletions=2)


def retype_fixture(path):
    """Reverted decisions for `replay-cases`: each composition's window rides the next one, its retype.
    `test_replay_cases_relabel_or_exclude_reverted_decisions` works out every composition."""
    db = empty_db(path)
    insert(db, 'recording_runs', id='run', started_at=STAMP, status='closed', engine_version='1.17.0',
           build_metadata_json='{}', metric_rule_version=1, stats_json='{}')
    insert(db, 'config_revisions', id='rev1', fingerprint='fingerprint-A', created_at=STAMP,
           applied_config_json='{}', build_metadata_json='{}', engine_version='1.17.0', metric_rule_version=1,
           ranking_fingerprint='ranking-A', settings_fingerprint='settings-A',
           measurement_fingerprint='measurement-A', build_identity='build-A')
    carried = []

    def add(cid, raw, texts, *chosen, end='next_code', **counts):
        """One commit of the `chosen` texts, one decision each; with `counts`, the window that closes after it."""
        windows = list(carried)
        carried.clear()
        started = datetime.fromisoformat(STAMP.replace('Z', '+00:00')) + timedelta(seconds=len(added))
        stamp = started.isoformat(timespec='milliseconds').replace('+00:00', 'Z')
        added.append(cid)
        insert(db, 'compositions', id=cid, run_id='run', started_at=stamp, ended_at=stamp, app_bundle_id='app',
               outcome='committed', page_history_truncated=0, dropped_page_count=0,
               operations_json=json.dumps(dict(OPS, postCommitWindows=windows) if windows else OPS))
        text = ''.join(chosen)
        insert(db, 'commits', id=f'commit-{cid}', composition_id=cid, issued_at=stamp, text=text, kind='candidate',
               insertion_issued=1, character_count=len(text))
        if counts:
            carried.append(window(f'commit-{cid}', end, 1000, **counts))
        for sequence, word in enumerate(chosen):
            page = dict(generation=7, rawInput=raw, caret=len(raw), selectedPrefix='', selectedPrefixValid=True,
                        precedingContext='', configurationRevisionID='rev1', configuration={}, page=0, pageSize=9,
                        highlightedDisplayIndex=0, presentation='candidates_requested', capturedAt=stamp,
                        candidates=[dict(text=shown, displayIndex=index, displayRank=index + 1, nativeIndex=index,
                                         nativeRank=index + 1, type='phrase', corrected=False,
                                         evidence=f'0,{len(raw)},n,1,0,n,phrase,0')
                                    for index, shown in enumerate(texts)])
            insert(db, 'candidate_decisions', id=f'decision-{cid}-{sequence}', composition_id=cid,
                   config_revision_id='rev1', commit_id=f'commit-{cid}', occurred_at=stamp, sequence=sequence,
                   trigger='space', outcome='committed', selected_display_index=texts.index(word),
                   selected_text=word, text_kind='chinese', snapshot_json=json.dumps(page, ensure_ascii=False),
                   first_page_json=json.dumps(page, ensure_ascii=False), visited_pages_json='[]',
                   page_history_truncated=0, dropped_page_count=0, operations_json=json.dumps(OPS),
                   regular_ranked_selection=1, matches_custom_phrase=0, selected_character_count=len(word))

    added = []
    test = ['试验', '实验']
    add('kept', 'nihao', ['你好', '拟好'], '你好', deletions=1, leadingDeletions=1)
    add('same', 'shiyan', test, '试验', **REVERT_WINDOW)
    add('same_retype', 'shiyan', test, '实验')
    add('early', 'wom', ['我呒', '我们', '我'], '我呒', **REVERT_WINDOW)
    add('early_retype', 'women', ['我们', '我门'], '我们')
    add('split', 'wom', ['我呒', '我们', '我'], '我呒', **REVERT_WINDOW)
    add('split_retype', 'wo', ['我', '窝'], '我')
    add('off_list', 'wom', ['我呒', '我们'], '我呒', **REVERT_WINDOW)
    add('off_list_retype', 'womeng', ['我梦'], '我梦')
    add('undo', 'shiyan', test, '试验', undo=1, leadingUndo=1)
    add('undo_retype', 'shiyan', test, '实验')
    add('typed_on', 'shiyan', test, '试验', deletions=2, leadingDeletions=2, directText=1)
    add('typed_on_retype', 'shiyan', test, '实验')
    add('late', 'shiyan', test, '试验', end='timeout', **REVERT_WINDOW)
    add('late_retype', 'shiyan', test, '实验')
    add('again', 'shiyan', test, '试验', **REVERT_WINDOW)
    add('again_retype', 'shiyan', test, '实验', **REVERT_WINDOW)
    add('again_retype2', 'shiyan', test, '实验')
    add('pair', 'womenqu', ['我们', '去', '我们去'], '我们', '去', deletions=3, leadingDeletions=3)
    add('pair_retype', 'womenqu', ['我们去'], '我们去')
    add('busy', 'shiyan', test, '试验', **REVERT_WINDOW)
    add('busy_retype', 'shiyanshi', ['实验', '室'], '实验', '室')
    db.commit()
    db.close()


DAY_BEFORE = '2026-09-05T16:00:00.000Z'
OLDER = '2026-08-20T16:00:00.000Z'


def scorecard_store(path):
    db = empty_db(path)
    for run in ('run', 'old', 'quiet'):
        insert(db, 'recording_runs', id=run, started_at=STAMP, status='closed', engine_version='1.17.0',
               build_metadata_json='{}', metric_rule_version=1, stats_json='{}')
    for revision, measurement in (('rev1', 'measurement-A'), ('rev2', 'measurement-B')):
        insert(db, 'config_revisions', id=revision, fingerprint=f'fingerprint-{revision}', created_at=STAMP,
               applied_config_json='{}', build_metadata_json='{}', engine_version='1.17.0', metric_rule_version=1,
               ranking_fingerprint='ranking-A', settings_fingerprint='settings-A',
               measurement_fingerprint=measurement, build_identity='build-A')

    return db


def add_kspc(db, cid, keys=6, text='你好', *, start=STAMP, revision='rev1', reason=None, outcome='committed',
             kind='candidate', issued=1, regular=1, triggers=('space',), free=False, content='chinese', **ops):
    operations = dict(keypresses=keys, pageRequests=0, pageTurns=0, candidateMoves=0, preeditEdits=0)
    operations.update(ops)
    if keys is None:
        del operations['keypresses']
    insert(db, 'compositions', id=cid, run_id='run', started_at=start, ended_at=start, app_bundle_id=cid,
           outcome=outcome, outcome_reason=reason, page_history_truncated=0, dropped_page_count=0,
           operations_json=json.dumps(operations))
    insert(db, 'commits', id=cid, composition_id=cid, issued_at=start, text='' if free else text,
           kind=kind, insertion_issued=issued, character_count=len(text))
    for index, trigger in enumerate(triggers):
        page = dict(presentation='candidates_requested', textCaptured=not free)
        insert(db, 'candidate_decisions', id=f'{cid}-{index}', composition_id=cid, config_revision_id=revision,
               commit_id=cid, occurred_at=start, sequence=index, trigger=trigger, outcome='committed',
               selected_text=None if free else text, text_kind=content, snapshot_json=json.dumps(page),
               visited_pages_json='[]', page_history_truncated=0, dropped_page_count=0,
               operations_json=json.dumps(OPS), regular_ranked_selection=regular, matches_custom_phrase=0)


def scorecard_fixture(path):
    """The scorecard counters: one run of compositions under one statistical rule, a day of cancels before it, and
    older ones under another rule or without any fingerprint. `test_scorecard_counters_by_hand` lists every
    composition and what it adds."""
    db = scorecard_store(path)

    def pick(word, rank, kind='phrase', *, leader=None, text_kind='chinese', trigger='space', free=False,
             regular=1, outcome='committed', linked=True, **counts):
        """A decision choosing `word` at global display `rank` (none: no selection) among candidates of which the
        chosen one is of `kind`. `leader` is the first-page top candidate (text, kind), the chosen one by default."""
        return dict(word=word, rank=rank, kind=kind, leader=leader or (word, kind), text_kind=text_kind,
                    trigger=trigger, free=free, regular=regular, outcome=outcome, linked=linked,
                    operations={**OPS, 'pageRequests': 0, 'pageTurns': 0, 'candidateMoves': 0, 'preeditEdits': 0,
                                **counts})

    def snapshot_of(chosen, started, revision):
        number, index = ((chosen['rank'] - 1) // 9, (chosen['rank'] - 1) % 9) if chosen['rank'] else (0, 0)
        shown = [dict(text=f'候{position}', displayIndex=position, displayRank=number * 9 + position + 1,
                      nativeIndex=position, nativeRank=number * 9 + position + 1)
                 for position in range(index + 1 if chosen['rank'] else 0)]
        if chosen['rank']:
            shown[index].update(text=chosen['word'], type=chosen['kind'])
            if number == 0 and index > 0:
                shown[0].update(text=chosen['leader'][0], type=chosen['leader'][1])
        page = dict(generation=7, rawInput='code', caret=4, selectedPrefix='', selectedPrefixValid=True,
                    precedingContext='', configurationRevisionID=revision, configuration={}, page=number,
                    pageSize=9, highlightedDisplayIndex=index, presentation='candidates_requested',
                    capturedAt=started, candidates=shown)
        first = dict(page, page=0, candidates=[dict(text=chosen['leader'][0], displayIndex=0, displayRank=1,
                                                    nativeIndex=0, nativeRank=1, type=chosen['leader'][1])])
        if chosen['free']:
            for item in (page, first):
                item.update(rawInput='', textCaptured=False)
                for shown_candidate in item['candidates']:
                    shown_candidate['text'] = ''
        return page, first

    def add(cid, *, outcome='committed', keys=5, edits=0, started=STAMP, run='run', revision='rev1', app='app',
            decisions=(), commits=(), reason=None):
        """`commits` are (kind, text[, characters]); a decision links to the commit at its own position."""
        insert(db, 'compositions', id=cid, run_id=run, started_at=started, ended_at=started, app_bundle_id=app,
               outcome=outcome, outcome_reason=reason, page_history_truncated=0, dropped_page_count=0,
               operations_json=json.dumps(dict(OPS, keypresses=keys, preeditEdits=edits)))
        for position, (kind, text, *count) in enumerate(commits):
            insert(db, 'commits', id=f'commit-{cid}-{position}', composition_id=cid, issued_at=started, text=text,
                   kind=kind, insertion_issued=1, character_count=count[0] if count else len(text))
        for position, chosen in enumerate(decisions):
            page, first = snapshot_of(chosen, started, revision)
            rank = chosen['rank']
            insert(db, 'candidate_decisions', id=f'decision-{cid}-{position}', composition_id=cid,
                   config_revision_id=revision, commit_id=f'commit-{cid}-{position}' if chosen['linked'] else None,
                   occurred_at=started, sequence=position, trigger=chosen['trigger'], outcome=chosen['outcome'],
                   selected_display_index=(rank - 1) % 9 if rank else None,
                   selected_text=None if chosen['free'] or not rank else chosen['word'],
                   text_kind=chosen['text_kind'], snapshot_json=json.dumps(page, ensure_ascii=False),
                   first_page_json=json.dumps(first, ensure_ascii=False), visited_pages_json='[]',
                   page_history_truncated=0, dropped_page_count=0, operations_json=json.dumps(chosen['operations']),
                   regular_ranked_selection=chosen['regular'], matches_custom_phrase=0,
                   selected_character_count=len(chosen['word']) if rank else None)

    add('one', keys=5, decisions=[pick('你好', 1)], commits=[('candidate', '你好')])
    add('digit', keys=4, decisions=[pick('使', 3, leader=('是', 'phrase'), trigger='digit')],
        commits=[('candidate', '使')])
    add('paged', keys=7, decisions=[pick('汇', 10, leader=('是', 'phrase'), pageRequests=1, pageTurns=1)],
        commits=[('candidate', '汇')])
    add('moved', keys=6, decisions=[pick('词', 3, 'sentence', leader=('是', 'sentence'), candidateMoves=2)],
        commits=[('candidate', '词')])
    add('learnedmiss', keys=5,
        decisions=[pick('用户词', 2, 'user_phrase', leader=('是', 'sentence'), candidateMoves=1)],
        commits=[('candidate', '用户词')])
    add('learnedlead', keys=5, decisions=[pick('别的', 2, leader=('我的', 'user_phrase'), candidateMoves=1)],
        commits=[('candidate', '别的')])
    add('dictkept', keys=4, decisions=[pick('表', 1, 'user_table', pageRequests=2, pageTurns=2)],
        commits=[('candidate', '表')])
    add('english', keys=6, decisions=[pick('hello', 1, 'english_personal_2', text_kind='english')],
        commits=[('candidate', 'hello')])
    add('blend', keys=8, decisions=[pick('我', 1), pick('ok', 1, 'english_exact', text_kind='english')],
        commits=[('candidate', '我'), ('candidate', 'ok')])
    add('two', keys=9, decisions=[pick('我们', 1), pick('去', 1, trigger='digit')],
        commits=[('candidate', '我们'), ('candidate', '去')])
    add('edited', keys=8, edits=2, decisions=[pick('朋友', 1, preeditEdits=2)], commits=[('candidate', '朋友')])
    add('free', keys=5, app='app.free', decisions=[pick('我的', 1, free=True)], commits=[('candidate', '', 2)])
    add('raw1', keys=6, decisions=[pick('', None, text_kind='unknown', trigger='return_raw', regular=0,
                                        outcome='unknown', linked=False)], commits=[('raw_return', 'nihao')])
    add('raw2', keys=6, commits=[('raw_return', 'ni')])
    add('ascii', keys=5, commits=[('ascii', 'abc')])
    add('sym', keys=1, commits=[('direct_symbol', '，')])
    add('nocommit', keys=4, reason='ai_adopted')
    add('intr', outcome='interrupted', keys=2)
    add('partial', outcome='cancelled', keys=6, decisions=[pick('再', 1)], commits=[('candidate', '再')])
    add('canc1', outcome='cancelled', keys=3, edits=2, started=DAY_BEFORE)
    add('canc2', outcome='cancelled', keys=2, started=DAY_BEFORE)
    add('old1', started=OLDER, run='old', revision='rev2', keys=5, decisions=[pick('旧', 1)],
        commits=[('candidate', '旧')])
    add('old2', outcome='cancelled', started=OLDER, run='old', keys=2)
    add('orphan', outcome='cancelled', started=OLDER, run='quiet', keys=2, app='app.orphan')
    db.commit()
    db.close()


REVERT_OLD = '2026-08-15T16:00:00.000Z'
AFTER_UNTIL = '2026-09-09T16:00:00.000Z'
REVERT_COMMITS = {
    'old1': (1, 1), 'd2a': (1, 0), 'd2b': (1, 0), 'd2c': (1, 1), 'd1a': (1, 1), 'd1b': (1, 0),
    'full': (1, 1), 'short': (1, 0), 'over': (1, 1), 'split': (1, 0), 'undo': (1, 1), 'undo_late': (1, 0),
    'forward': (1, 0), 'idle_timeout': (1, 0), 'idle_client': (1, 0), 'nowindow': (0, 0), 'zero_kept': (1, 0),
    'null_kept': (1, 0), 'zero_undo': (1, 1), 'null_undo': (1, 1), 'twice': (1, 1), 'punct': (0, 0),
    'rawret': (0, 0), 'eng_kept': (1, 0), 'eng_rev': (1, 1), 'late': (1, 1), 'afterwards': (0, 0),
}


def revert_fixture(path):
    """C-rev: commits of two statistical rules over four days, each with the post-commit window the recorder stores
    on the composition that follows its own. `test_revert_counters_by_hand` works out every composition."""
    db = empty_db(path)
    for run in ('run', 'old'):
        insert(db, 'recording_runs', id=run, started_at=STAMP, status='closed', engine_version='1.17.0',
               build_metadata_json='{}', metric_rule_version=1, stats_json='{}')
    for revision, measurement in (('rev1', 'measurement-A'), ('rev2', 'measurement-B')):
        insert(db, 'config_revisions', id=revision, fingerprint=f'fingerprint-{revision}', created_at=STAMP,
               applied_config_json='{}', build_metadata_json='{}', engine_version='1.17.0', metric_rule_version=1,
               ranking_fingerprint='ranking-A', settings_fingerprint='settings-A',
               measurement_fingerprint=measurement, build_identity='build-A')
    carried = []

    def commit(text, count, end=None, elapsed=1000, kind='candidate', **counts):
        """A commit of `count` characters and, given an `end`, the window that closes after it."""
        return dict(text=text, count=count, kind=kind, window=None if end is None else (end, elapsed, counts))

    def add(cid, started, *commits, run='run', revision='rev1', app='app', text_kind='chinese', links=None,
            rank=1):
        """Windows of the previous composition's commits ride this one. A decision links to each `candidate` commit,
        or to the commits at the positions in `links`."""
        windows = list(carried)
        carried.clear()
        insert(db, 'compositions', id=cid, run_id=run, started_at=started, ended_at=started, app_bundle_id=app,
               outcome='committed', page_history_truncated=0, dropped_page_count=0,
               operations_json=json.dumps(dict(OPS, postCommitWindows=windows) if windows else OPS))
        for position, spec in enumerate(commits):
            insert(db, 'commits', id=f'commit-{cid}-{position}', composition_id=cid, issued_at=started,
                   text=spec['text'], kind=spec['kind'], insertion_issued=1, character_count=spec['count'])
            if spec['window']:
                end, elapsed, counts = spec['window']
                carried.append(window(f'commit-{cid}-{position}', end, elapsed, **counts))
        if links is None:
            links = [position for position, spec in enumerate(commits) if spec['kind'] == 'candidate']
        for sequence, position in enumerate(links):
            word = commits[position]['text']
            candidates = [dict(text=str(i), displayIndex=i, displayRank=i + 1, nativeIndex=i, nativeRank=i + 1)
                          for i in range(rank)]
            candidates[-1]['text'] = word
            page = dict(generation=7, rawInput='code', caret=4, selectedPrefix='', selectedPrefixValid=True,
                        precedingContext='', configurationRevisionID=revision, configuration={}, page=0, pageSize=9,
                        highlightedDisplayIndex=0, presentation='candidates_requested', capturedAt=started,
                        candidates=candidates)
            insert(db, 'candidate_decisions', id=f'decision-{cid}-{sequence}', composition_id=cid,
                   config_revision_id=revision, commit_id=f'commit-{cid}-{position}', occurred_at=started,
                   sequence=sequence, trigger='space', outcome='committed', selected_display_index=rank - 1,
                   selected_text=word, text_kind=text_kind, snapshot_json=json.dumps(page, ensure_ascii=False),
                   visited_pages_json='[]', page_history_truncated=0, dropped_page_count=0,
                   operations_json=json.dumps(OPS), regular_ranked_selection=1, matches_custom_phrase=0,
                   selected_character_count=len(word))

    add('old1', REVERT_OLD, commit('旧', 1, 'next_code', deletions=1, leadingDeletions=1),
        run='old', revision='rev2')
    add('d2a', OLDER, commit('朋友', 2, 'timeout', 10000), rank=2)
    add('d2b', OLDER, commit('朋友', 2, 'next_code', deletions=1, leadingDeletions=1), rank=3)
    add('d2c', OLDER, commit('朋友', 2, 'next_code', deletions=2, leadingDeletions=2))
    add('d1a', DAY_BEFORE, commit('你', 1, 'next_code', deletions=1, leadingDeletions=1))
    add('d1b', DAY_BEFORE, commit('你好', 2, 'client_changed', 250), rank=4)
    add('full', STAMP, commit('你好', 2, 'next_code', 1500, deletions=2, leadingDeletions=2))
    add('over', STAMP, commit('你好', 2, 'next_code', deletions=5, leadingDeletions=5))
    add('short', STAMP, commit('你好', 2, 'next_code', deletions=1, leadingDeletions=1), rank=5)
    add('split', STAMP, commit('你好', 2, 'timeout', 10000, deletions=2, leadingDeletions=1, directText=1), rank=6)
    add('undo', STAMP, commit('你好', 2, 'deactivated', undo=1, leadingUndo=1))
    add('undo_late', STAMP, commit('你好', 2, 'next_code', directText=1, undo=1), rank=7)
    add('forward', STAMP, commit('你好', 2, 'next_code', forwardDeletions=3, leadingForwardDeletions=3), rank=8)
    add('idle_timeout', STAMP, commit('你好', 2, 'timeout', 10000), rank=9)
    add('idle_client', STAMP, commit('你好', 2, 'client_changed', 250))
    add('nowindow', STAMP, commit('你好', 2), app='app.nowindow')
    add('zero_kept', STAMP, commit('', 0, 'next_code', deletions=3, leadingDeletions=3))
    add('null_kept', STAMP, commit('你好', None, 'next_code', deletions=3, leadingDeletions=3))
    add('zero_undo', STAMP, commit('', 0, 'next_code', undo=1, leadingUndo=1))
    add('null_undo', STAMP, commit('你好', None, 'next_code', undo=1, leadingUndo=1))
    add('twice', STAMP, commit('我们', 2, 'next_code', deletions=2, leadingDeletions=2), links=[0, 0])
    add('punct', STAMP, commit('，', 1, 'next_code', kind='punctuation', deletions=1, leadingDeletions=1))
    add('rawret', STAMP, commit('nihao', 5, 'next_code', kind='raw_return', deletions=5, leadingDeletions=5,
                                undo=1, leadingUndo=1))
    add('eng_kept', STAMP, commit('hello', 5, 'next_code', deletions=4, leadingDeletions=4), text_kind='english')
    add('eng_rev', STAMP, commit('ok', 2, 'next_code', deletions=2, leadingDeletions=2), text_kind='english')
    add('late', STAMP, commit('你好', 2, 'next_code', deletions=2, leadingDeletions=2))
    add('afterwards', AFTER_UNTIL)
    db.commit()
    db.close()


@contextlib.contextmanager
def local_timezone(name):
    """The local calendar days of a window are those of `name`, whatever the host's timezone."""
    previous = os.environ.get('TZ')
    os.environ['TZ'] = name
    time.tzset()
    try:
        yield
    finally:
        if previous is None:
            os.environ.pop('TZ', None)
        else:
            os.environ['TZ'] = previous
        time.tzset()


def utc():
    """The local calendar days of a window are the UTC days."""
    return local_timezone('UTC')


def utc8():
    """STAMP (2026-09-06T16:00Z) falls on 2026-09-07, the last day of a trend until 2026-09-08."""
    return local_timezone('Asia/Taipei')


LEARNING_START = datetime(2026, 9, 3, 12, tzinfo=timezone.utc)
LEARNING_ARGS = ('--until', '2026-10-01')


def learning_fixture(path, rows):
    """Regular committed decisions for `learning`, one composition each. `day` counts from the first day of the
    28-day window that ends before 2026-10-01 (2026-09-03, with TZ=UTC), `order` is minutes within the day.
    A row is (day, order, code, word, rank) and options: `end` (where the consumed span ends in the code),
    `type`, `revision`, `hashed`, `evidence`, `text` (text mode) and `prefix`."""
    db = empty_db(path)
    insert(db, 'recording_runs', id='run', started_at=STAMP, status='closed', engine_version='1.17.0',
           build_metadata_json='{}', metric_rule_version=1, stats_json='{}')
    for revision, measurement in [('rev0', 'measurement-0'), ('rev1', 'measurement-A'), ('revU', None)]:
        insert(db, 'config_revisions', id=revision, fingerprint='fingerprint-A', created_at=STAMP,
               applied_config_json='{}', build_metadata_json='{}', engine_version='1.17.0', metric_rule_version=1,
               ranking_fingerprint='ranking-A', settings_fingerprint='settings-A',
               measurement_fingerprint=measurement, build_identity='build-A')
    for number, (day, order, code, word, rank, *rest) in enumerate(rows):
        options = rest[0] if rest else {}
        cid = f'c{number}'
        started = (LEARNING_START + timedelta(days=day, minutes=order)).isoformat(
            timespec='milliseconds').replace('+00:00', 'Z')
        text = options.get('text', True)
        index, paged = (rank - 1) % 9, (rank - 1) // 9
        candidates = [dict(text=f'other{shown}', displayIndex=shown, displayRank=paged * 9 + shown + 1,
                           nativeIndex=shown, nativeRank=paged * 9 + shown + 1) for shown in range(index + 1)]
        selected = candidates[index]
        selected['text'] = word
        if options.get('evidence', True):
            end = options.get('end', len(code))
            selected.update(type=options.get('type', 'phrase'), corrected=False,
                            evidence=f'0,{end},n,1,0,n,{options.get("type", "phrase")},0')
        snapshot = dict(generation=7, rawInput=code, caret=len(code), selectedPrefix=options.get('prefix', ''),
                        selectedPrefixValid=True, precedingContext='', configurationRevisionID='rev1',
                        configuration={}, page=paged, pageSize=9, highlightedDisplayIndex=index,
                        presentation='candidates_requested', capturedAt=started, candidates=candidates)
        if options.get('hashed', True) and 'evidence' in selected and not options.get('prefix'):
            snapshot['codeHash'] = fake_hash('code', code[:end])
            selected['textHash'] = fake_hash('text', word)
        if not text:
            snapshot.update(rawInput='', textCaptured=False)
            for shown in candidates:
                shown['text'] = ''
        insert(db, 'compositions', id=cid, run_id='run', started_at=started, ended_at=started, app_bundle_id='app',
               outcome='committed', operations_json=json.dumps(OPS), page_history_truncated=0, dropped_page_count=0)
        insert(db, 'commits', id=f'commit-{cid}', composition_id=cid, issued_at=started, kind='candidate',
               text=word if text else '', insertion_issued=1, character_count=len(word))
        insert(db, 'candidate_decisions', id=f'decision-{cid}', composition_id=cid,
               config_revision_id=options.get('revision', 'rev1'), commit_id=f'commit-{cid}', occurred_at=started,
               sequence=0, trigger=options.get('trigger', 'space'), outcome=options.get('outcome', 'committed'),
               selected_display_index=index, selected_text=word if text else None, text_kind='chinese',
               snapshot_json=json.dumps(snapshot, ensure_ascii=False), visited_pages_json='[]',
               page_history_truncated=0, dropped_page_count=0, operations_json=json.dumps(OPS),
               regular_ranked_selection=options.get('regular', 1), matches_custom_phrase=0,
               selected_character_count=len(word))
    db.commit()
    db.close()


LEARNING_PAIRS = {
    ('nihao', '你好'): [(0, 3, 'phrase'), (1, 1, 'phrase'), (2, 1, 'phrase')],
    ('pengyou', '朋友'): [(1, 2, 'user_phrase'), (3, 4, 'phrase'), (5, 1, 'phrase'), (9, 1, 'phrase'),
                          (10, 5, 'phrase')],
    ('zhongguo', '中国'): [(2, 2, 'phrase'), (4, 2, 'phrase')],
    ('shijie', '世界'): [(8, 6, 'phrase'), (9, 2, 'phrase'), (12, 3, 'phrase')],
    ('xihuan', '喜欢'): [(6, 1, 'phrase'), (7, 1, 'phrase'), (8, 3, 'english_personal_2')],
    ('women', '我们'): [(10, 4, 'phrase'), (11, 4, 'phrase'), (12, 4, 'phrase'), (13, 1, 'phrase')],
    ('tianqi', '天气'): [(15, 2, 'mixed_personal_0')],
    ('de', '的'): [(16, 1, 'phrase')],
    ('xh', '喜欢'): [(20, 1, 'phrase')],
}


def learning_rows():
    rows = [(day, order, code, word, rank, dict(type=kind))
            for order, ((code, word), sequence) in enumerate(LEARNING_PAIRS.items())
            for day, rank, kind in sequence]
    rows.append((16, 30, 'nihaoshijie', '你好', 1, dict(end=5)))
    rows += [(5, 40, 'wu', '无', 2, dict(evidence=False, text=False)),
             (5, 41, 'jiu', '旧', 2, dict(hashed=False)),
             (5, 42, 'mian', '免', 2, dict(hashed=False, text=False)),
             (5, 43, 'houmian', '后', 3, dict(prefix='前', text=False))]
    rows += [(1, 50, 'qita', '其', 2, dict(revision='rev0')),
             (1, 51, 'weizhi', '未', 2, dict(revision='revU')),
             (-1, 0, 'pengyou', '朋友', 1),
             (5, 52, 'zhongguo', '中国', 1, dict(trigger='punctuation', regular=0))]
    return rows


class QueryTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        spec = importlib.util.spec_from_file_location('quality', SCRIPT)
        cls.quality = importlib.util.module_from_spec(spec)
        sys.dont_write_bytecode = True
        spec.loader.exec_module(cls.quality)

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='inkflow-query-')
        self.addCleanup(self.temp.cleanup)
        self.db = Path(self.temp.name) / 'fixture ?#.sqlite3'
        fixture(self.db)

    def run_cli(self, *args, db=None, success=True):
        stdout, stderr = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = self.quality.main([*args, '--db', str(db or self.db)])
        self.assertEqual(code, 0 if success else 2, stderr.getvalue())
        if not success:
            self.assertEqual(stdout.getvalue(), '', 'Failed input must not emit a partial summary')
        return stdout.getvalue() if success else stderr.getvalue()

    def result(self, command='summary', *args, db=None):
        return json.loads(self.run_cli(command, *args, '--format', 'json', db=db))

    def export_file(self, name='A.json'):
        path = Path(self.temp.name) / name
        self.run_cli('export', '--output', str(path), '--format', 'json')
        return path

    def test_export_roundtrip_overlap_and_two_devices(self):
        with sqlite3.connect(self.db) as db:
            db.execute("UPDATE config_revisions SET applied_config_json=?", (json.dumps(dict(customPhrases=[dict(code='private', text='unused-private-phrase')])),))
            for rid, raw in db.execute('SELECT id,snapshot_json FROM candidate_decisions').fetchall():
                page = json.loads(raw); page['configuration'] = dict(customPhrases=['unused-private-phrase'])
                db.execute('UPDATE candidate_decisions SET snapshot_json=? WHERE id=?', (json.dumps(page), rid))
        before = self.db.read_bytes()
        a = self.export_file()
        self.assertEqual(before, self.db.read_bytes())
        self.assertNotIn('unused-private-phrase', a.read_text())
        document = json.loads(a.read_text())
        self.assertEqual(document['format_version'], 1)
        self.assertEqual(document['range'], dict(first=STAMP, last=STAMP))
        self.assertEqual(document['tables']['config_revisions'][0]['applied_config_json'], '{}')
        self.assertNotIn('configuration', json.loads(document['tables']['candidate_decisions'][0]['snapshot_json']))
        self.assertEqual(document['schema_version'], 4)
        self.assertEqual({r['character_count'] for r in document['tables']['commits']}, {1, 3})
        self.assertEqual({r['selected_character_count'] for r in document['tables']['candidate_decisions']}, {1})
        with sqlite3.connect(self.db) as db:
            db.execute("UPDATE recording_runs SET stats_json=?", (json.dumps(dict(written=22)),))
            db.execute("INSERT INTO effectiveness_events(run_id,occurred_at,source,event,count) VALUES('run',?,'voice_session','finalized',1)", (STAMP,))
        overlap = self.export_file('overlap.json')
        local = self.result()
        merged = self.result('summary', '--input', str(a), '--input', str(a), '--input', str(overlap))
        self.assertEqual(merged['coverage'], local['coverage'])
        self.assertEqual(merged['recording_runs'], local['recording_runs'])
        self.assertEqual(merged['recording_window'], local['recording_window'])
        self.assertEqual(merged['learning_effectiveness'], local['learning_effectiveness'])
        self.assertEqual(len(merged['sources']), 1)
        external = json.loads(self.run_cli('summary', '--exports-only', '--input', str(a), '--format', 'json'))
        self.assertEqual(external['coverage']['compositions'], 21)
        for field in ('groups', 'rank_counts', 'identity_coverage'):
            self.assertEqual(external[field], local[field])
        document['source_id'] = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
        b = Path(self.temp.name) / 'B.json'; b.write_text(json.dumps(document))
        union = self.result('summary', '--input', str(a), '--input', str(b))
        self.assertEqual(union['coverage']['compositions'], 42)
        self.assertEqual(len(union['sources']), 2)
        self.assertEqual(union['by_source'][document['source_id']]['coverage'], external['coverage'])
        isolated = self.result('summary', '--input', str(b), '--source', document['source_id'])
        self.assertEqual(isolated['coverage'], external['coverage'])
        self.assertEqual(isolated['recording_window'], external['recording_window'])
        self.assertEqual(union['by_source'][document['source_id']]['recording_window'], external['recording_window'])
        inspected = self.result('inspect', document['source_id'] + ':a', '--input', str(b))
        self.assertEqual(inspected['composition']['source_id'], document['source_id'])
        current = self.db.read_bytes()
        self.result('trend', '--input', str(b), '--until', '2026-09-08', '--days', '7')
        self.assertEqual(current, self.db.read_bytes())
        self.assertNotEqual(before, current)
        with sqlite3.connect(self.db) as db:
            db.execute('DELETE FROM effectiveness_events')
            db.execute("INSERT INTO effectiveness_events(id,run_id,occurred_at,source,event,count) VALUES(1,'run','2026-09-07T16:00:00.000Z','voice_session','finalized',1)")
        after_cleanup = self.export_file('after-cleanup.json')
        retained = self.result('summary', '--exports-only', '--input', str(overlap), '--input', str(after_cleanup))
        self.assertEqual(retained['sources'][0]['counts']['effectiveness_events'], 13)

    def test_export_empty_invalid_and_conflicting_inputs_fail_without_summary(self):
        empty = Path(self.temp.name) / 'empty.sqlite3'; db = empty_db(empty); db.close()
        out = Path(self.temp.name) / 'empty.json'
        self.run_cli('export', '--output', str(out), db=empty)
        result = self.result('summary', '--exports-only', '--input', str(out))
        self.assertEqual(result['coverage']['compositions'], 0)
        self.assertIsNone(json.loads(out.read_text())['range']['first'])
        with sqlite3.connect(empty) as db:
            insert(db, 'recording_runs', id='events-run', started_at=STAMP, status='closed', engine_version='1.17.0',
                   build_metadata_json=json.dumps(dict(appVersion='0.5.0', appBuild='80')), metric_rule_version=1, stats_json='{}')
            insert(db, 'effectiveness_events', run_id='events-run', occurred_at=STAMP, source='voice_session', event='finalized', count=1)
        events_file = Path(self.temp.name) / 'events-only.json'
        self.run_cli('export', '--output', str(events_file), db=empty)
        events = self.result('summary', '--exports-only', '--input', str(events_file))
        self.assertEqual(events['sources'][0]['versions'][0]['app_version'], '0.5.0')
        self.assertEqual(events['sources'][0]['counts']['compositions'], 0)
        a = self.export_file()
        for mutation in ('version', 'schema-v3', 'negative-count', 'missing-parent', 'bad-json', 'duplicate', 'shape',
                         'type', 'range', 'huge-integer', 'offset-time'):
            doc = json.loads(a.read_text())
            if mutation == 'version': doc['format_version'] = 99
            elif mutation == 'schema-v3': doc['schema_version'] = 3
            elif mutation == 'negative-count': doc['tables']['commits'][0]['character_count'] = -1
            elif mutation == 'missing-parent': doc['tables']['compositions'][0]['run_id'] = 'missing'
            elif mutation == 'bad-json': doc['tables']['candidate_decisions'][0]['snapshot_json'] = '{'
            elif mutation == 'duplicate': doc['tables']['commits'].append(doc['tables']['commits'][0])
            elif mutation == 'type': doc['tables']['compositions'][0]['page_history_truncated'] = '1'
            elif mutation == 'range': doc['range']['first'] = None
            elif mutation == 'huge-integer': doc['tables']['compositions'][0]['dropped_page_count'] = 1 << 70
            elif mutation == 'offset-time':
                doc['tables']['compositions'][0]['started_at'] = '2026-09-07T00:00:00.000+08:00'
                doc['range']['last'] = '2026-09-07T00:00:00.000+08:00'
            else: doc['tables']['commits'] = None
            bad = Path(self.temp.name) / 'bad.json'; bad.write_text(json.dumps(doc))
            message = self.run_cli('summary', '--exports-only', '--input', str(bad), success=False)
            if mutation == 'schema-v3':
                self.assertIn('schema v4', message)
        bad.write_text('{')
        self.run_cli('summary', '--input', str(bad), success=False)
        doc = json.loads(a.read_text()); doc['tables']['commits'][0]['text'] = 'conflict'
        bad.write_text(json.dumps(doc))
        self.assertIn('conflicting', self.run_cli('summary', '--input', str(a), '--input', str(bad), success=False))
        self.run_cli('export', '--output', str(self.db), success=False)
        self.run_cli('export', '--output', str(a), success=False)
        key = Path(self.temp.name) / 'quality-pair-key'
        secret = os.urandom(32)
        key.write_bytes(secret)
        self.assertIn('pair key', self.run_cli('export', '--output', str(key), success=False))
        self.assertEqual(key.read_bytes(), secret)
        keyed = Path(self.temp.name) / 'keyed.json'
        self.run_cli('export', '--output', str(keyed))
        self.assertNotIn(secret, keyed.read_bytes())
        self.assertNotIn(secret.hex().encode(), keyed.read_bytes())

    def test_cli_export_roundtrip_with_case_insensitive_gzip_suffix(self):
        plain = self.export_file('cli.json')
        payload = plain.read_bytes()
        document = json.loads(payload)
        coverage = self.result()['coverage']
        for index, suffix in enumerate(('.json', '.json.gz', '.JSON.GZ', '.json.gZ')):
            with self.subTest(suffix=suffix):
                output = self.export_file(f'roundtrip-{index}{suffix}')
                data = output.read_bytes()
                if suffix != '.json':
                    self.assertEqual(data[:2], b'\x1f\x8b')
                    data = gzip.decompress(data)
                self.assertEqual(json.loads(data)['tables'], document['tables'])
                result = self.result('summary', '--exports-only', '--input', str(output))
                self.assertEqual(result['coverage'], coverage)

        legacy = Path(self.temp.name) / 'legacy.JSON.GZ'
        legacy.write_bytes(payload)
        self.assertEqual(self.result('summary', '--exports-only', '--input', str(legacy))['coverage'], coverage)

    def test_mixed_case_gzip_respects_uncompressed_size_limit(self):
        exchange = self.quality.quality_exchange
        self.assertEqual(exchange.MAX_BYTES, 1024 ** 3)
        payload = self.export_file().read_bytes()
        packed = Path(self.temp.name) / 'limited.JSON.GZ'
        packed.write_bytes(gzip.compress(payload))
        with mock.patch.object(exchange, 'MAX_BYTES', len(payload)):
            self.result('summary', '--exports-only', '--input', str(packed))
            packed.write_bytes(gzip.compress(payload + b' '))
            self.assertLess(packed.stat().st_size, len(payload))
            error = self.run_cli('summary', '--exports-only', '--input', str(packed), success=False)
            self.assertIn('Export exceeds 1 GiB', error)

    def test_cli_export_is_owner_only_and_never_replaces_a_file(self):
        previous = os.umask(0o022)
        self.addCleanup(os.umask, previous)
        for suffix in ('.json', '.json.gz'):
            with self.subTest(suffix=suffix):
                output = Path(self.temp.name) / f'private{suffix}'
                self.run_cli('export', '--output', str(output), '--format', 'json')
                self.assertEqual(stat.S_IMODE(output.stat().st_mode), 0o600)
                output.write_bytes(b'kept')
                self.run_cli('export', '--output', str(output), '--format', 'json', success=False)
                self.assertEqual(output.read_bytes(), b'kept')

    def test_native_settings_export_is_readable_and_preserves_database(self):
        executable = os.environ.get('INKFLOW_QUALITY_EXPORT_FIXTURE')
        if not executable:
            self.skipTest('Native export fixture not built; use test-quality-query.sh')
        import subprocess
        with sqlite3.connect(self.db) as db:
            db.execute("UPDATE commits SET text=? WHERE id='raw-commit'", ('raw\0tail',))
        before = self.db.read_bytes()
        out = Path(self.temp.name) / 'native.json'
        key = Path(self.temp.name) / 'quality-pair-key'
        secret = os.urandom(32)
        key.write_bytes(secret)
        subprocess.run([executable, str(self.db), str(out)], check=True, capture_output=True)
        self.assertNotIn(secret, out.read_bytes())
        self.assertNotIn(secret.hex().encode(), out.read_bytes())
        refused_key = subprocess.run([executable, str(self.db), str(key)], capture_output=True)
        self.assertEqual(refused_key.returncode, 2)
        self.assertIn('配对密钥', refused_key.stderr.decode())
        self.assertEqual(key.read_bytes(), secret)
        result = self.result('summary', '--exports-only', '--input', str(out))
        self.assertEqual(result['coverage'], self.result()['coverage'])
        self.assertEqual(self.db.read_bytes(), before)
        document = json.loads(out.read_text())
        self.assertEqual(len(document['tables']), 6)
        self.assertEqual(next(r['text'] for r in document['tables']['commits'] if r['id'] == 'raw-commit'), 'raw\0tail')
        self.assertEqual((document['schema_version'], {r['character_count'] for r in document['tables']['commits']}),
                         (4, {1, 3}))
        self.assertTrue(all(r['applied_config_json'] == '{}' for r in document['tables']['config_revisions']))
        self.assertTrue(all('configuration' not in json.loads(r['snapshot_json']) for r in document['tables']['candidate_decisions']))
        for index, suffix in enumerate(('.json.gz', '.JSON.GZ', '.json.gZ')):
            with self.subTest(suffix=suffix):
                packed = Path(self.temp.name) / f'native-{index}{suffix}'
                subprocess.run([executable, str(self.db), str(packed)], check=True, capture_output=True)
                with gzip.open(packed, 'rt', encoding='utf-8') as stream:
                    self.assertEqual(json.load(stream)['tables'], document['tables'])
                self.assertEqual(self.result('summary', '--exports-only', '--input', str(packed))['coverage'],
                                 result['coverage'])
        bad = Path(self.temp.name) / 'bad-native.sqlite3'; bad.write_bytes(self.db.read_bytes())
        with sqlite3.connect(bad) as db:
            db.execute('PRAGMA user_version=99')
        rejected = Path(self.temp.name) / 'rejected-native.json'
        failure = subprocess.run([executable, str(bad), str(rejected)], capture_output=True)
        self.assertEqual(failure.returncode, 2)
        self.assertFalse(rejected.exists())

    def test_weekly_export_is_text_free_and_written_once_a_week(self):
        executable = os.environ.get('INKFLOW_QUALITY_EXPORT_FIXTURE')
        if not executable:
            self.skipTest('Native export fixture not built; use test-quality-query.sh')
        import subprocess
        with sqlite3.connect(self.db) as db:
            db.execute("UPDATE compositions SET operations_json=json_set(operations_json,'$.inputBeforeDeletion','nihap') "
                       "WHERE id='a'")
        folder = Path(self.temp.name) / 'weekly'
        folder.mkdir()
        day = 24 * 60 * 60
        recorded = int(datetime.fromisoformat(STAMP.replace('Z', '+00:00')).timestamp())

        def check(last, now, target=folder):
            return subprocess.run([executable, 'auto', str(self.db), str(target), str(last), str(now)],
                                  capture_output=True)

        def read(path):
            return json.loads(gzip.decompress(path.read_bytes()))

        def exports():
            return sorted(folder.glob('InkFlow-quality-*.json.gz'))
        first = check('none', recorded + day)
        self.assertEqual(first.returncode, 0, first.stderr.decode())
        files = exports()
        self.assertEqual([f.name[-16:] for f in files], ['20260907.json.gz'])
        self.assertEqual(check(recorded + day, recorded + 7 * day).stdout.decode().strip(), 'skipped')
        self.assertEqual(exports(), files)
        self.assertEqual(check(recorded + day, recorded + 8 * day).returncode, 0)
        self.assertEqual([f.name[-16:] for f in exports()], ['20260907.json.gz', '20260914.json.gz'])
        overlap = read(exports()[1])['tables']
        self.assertEqual(len(overlap['compositions']), len(read(files[0])['tables']['compositions']))
        self.assertEqual(check(recorded + 8 * day, recorded + 15 * day).returncode, 0)
        later = read(exports()[2])['tables']
        self.assertEqual((later['compositions'], later['commits'], later['candidate_decisions'],
                          later['effectiveness_events']), ([], [], [], []))
        self.assertTrue(later['recording_runs'] and later['config_revisions'])
        strangers = [folder / 'InkFlow-quality-00000000-0000-0000-0000-000000000000-20200101.json.gz',
                     folder / 'notes.txt']
        for stranger in strangers:
            stranger.write_text('{}')
        self.assertEqual(check(recorded + 15 * day, recorded + 44 * day).returncode, 0)
        self.assertEqual([f.name[-16:] for f in exports() if f not in strangers],
                         ['20260921.json.gz', '20261020.json.gz'])
        self.assertTrue(all(stranger.exists() for stranger in strangers))
        for stranger in strangers:
            stranger.unlink()
        self.assertEqual(check('none', recorded + day).returncode, 0)
        files = [f for f in exports() if f.name.endswith('20260907.json.gz')]
        document = read(files[0])
        tables = document['tables']
        self.assertTrue(tables['commits'] and all(r['text'] == '' for r in tables['commits']))
        self.assertEqual({r['character_count'] for r in tables['commits']}, {1, 3})
        self.assertTrue(all(r['selected_text'] is None for r in tables['candidate_decisions']))
        self.assertTrue(any(r['selected_display_index'] is not None for r in tables['candidate_decisions']))
        for table in ('compositions', 'candidate_decisions'):
            self.assertTrue(all('inputBeforeDeletion' not in json.loads(r['operations_json']) for r in tables[table]))
        pages = []
        for r in tables['candidate_decisions']:
            pages.append(json.loads(r['snapshot_json']))
            pages += [json.loads(r['first_page_json'])] if r['first_page_json'] else []
            self.assertEqual(r['visited_pages_json'], '[]')
        self.assertTrue(pages)
        for page in pages:
            self.assertEqual((page['rawInput'], page['precedingContext'], page['textCaptured']), ('', '', False))
            self.assertIn(page.get('selectedPrefix', ''), ('',))
            self.assertNotIn('configuration', page)
            self.assertTrue(all(c['text'] == '' and 'comment' not in c for c in page['candidates']))
        self.assertTrue(any('displayRank' in c for page in pages for c in page['candidates']))
        self.assertNotIn(b'nihap', gzip.decompress(files[0].read_bytes()))
        result = self.result('summary', '--exports-only', '--input', str(folder))
        self.assertEqual([s['source_id'] for s in result['sources']], [document['source_id']])
        self.assertIn('No InkFlow-quality-', self.run_cli('summary', '--exports-only', '--input', self.temp.name,
                                                          success=False))
        manual = Path(self.temp.name) / 'manual.json'
        subprocess.run([executable, str(self.db), str(manual)], check=True, capture_output=True)
        self.assertIn('nihap', manual.read_text())
        self.assertTrue(any(r['text'] for r in json.loads(manual.read_text())['tables']['commits']))
        missing = Path(self.temp.name) / 'absent'
        self.assertEqual(check('none', recorded + day, missing).returncode, 2)
        self.assertFalse(missing.exists())

    def test_inspect_compact_and_legacy_page_revisions(self):
        with sqlite3.connect(self.db) as db:
            raw = db.execute("SELECT snapshot_json FROM candidate_decisions WHERE composition_id='a'").fetchone()[0]
            compact = json.loads(raw)
            compact.pop('configuration')
            first = dict(compact, configurationRevisionID='rev2', page=0)
            visited = dict(compact, configurationRevisionID='rev3', page=2)
            db.execute("UPDATE candidate_decisions SET snapshot_json=?, first_page_json=?, visited_pages_json=? WHERE composition_id='a'",
                       (json.dumps(compact), json.dumps(first), json.dumps([visited])))
        result = self.result('inspect', 'a', '--config', 'fingerprint-A')
        self.assertEqual([r['id'] for r in result['configurations']], ['rev1', 'rev2', 'rev3'])
        self.assertNotIn('configuration', result['decisions'][0]['snapshot'])
        self.assertIn('configuration', self.result('inspect', 'b')['decisions'][0]['snapshot'])
        with sqlite3.connect(self.db) as db:
            visited['configurationRevisionID'] = 'missing'
            db.execute("UPDATE candidate_decisions SET visited_pages_json=? WHERE composition_id='a'", (json.dumps([visited]),))
        self.assertIn('missing configuration', self.run_cli('inspect', 'a', success=False))

    def test_queries_leave_the_database_file_writable_and_join_windows_by_index(self):
        args = self.quality.parser().parse_args(['summary', '--db', str(self.db)])
        with contextlib.closing(self.quality.connect(self.db)) as db:
            db.execute('BEGIN')
            before = db.execute('SELECT COUNT(*) FROM effectiveness_events').fetchone()[0]
            with contextlib.closing(sqlite3.connect(self.db, timeout=0)) as writer:
                writer.execute('DELETE FROM effectiveness_events')
                writer.commit()
            self.assertEqual(db.execute('SELECT COUNT(*) FROM effectiveness_events').fetchone()[0], before)
            sql, parameters = self.quality.ctes(args)
            explain = 'EXPLAIN QUERY PLAN ' + sql + 'SELECT * FROM observations'
            plan = [row[3] for row in db.execute(explain, parameters)]
        self.assertTrue(any(step.startswith('SEARCH w USING AUTOMATIC') for step in plan), plan)
        self.assertFalse(any(step.startswith('SCAN w LEFT-JOIN') for step in plan), plan)

    def test_a_store_locked_by_a_writer_fails_after_the_busy_timeout(self):
        self.addCleanup(setattr, self.quality, 'BUSY_SECONDS', self.quality.BUSY_SECONDS)
        self.quality.BUSY_SECONDS = 0.1
        with contextlib.closing(sqlite3.connect(self.db, isolation_level=None)) as writer:
            writer.execute('BEGIN EXCLUSIVE')
            self.assertIn('locked', self.run_cli('summary', success=False))
            writer.execute('ROLLBACK')
        self.result()

    def test_post_commit_windows_are_found_through_their_commit(self):
        args = self.quality.parser().parse_args(['summary', '--db', str(self.db)])
        with contextlib.closing(self.quality.connect(self.db)) as db:
            sql, parameters = self.quality.ctes(args)
            observed = {row['composition_id']: row
                        for row in self.quality.rows(db, sql + 'SELECT * FROM observations', parameters)}
        columns = lambda row: {key: value for key, value in row.items() if key.startswith('window_')}
        self.assertEqual(columns(observed['a']), dict(
            window_end='next_code', window_elapsed_ms=1500, window_deletions=2, window_forward_deletions=0,
            window_undo=0, window_direct_text=0, window_paste=0, window_leading_deletions=2,
            window_leading_forward_deletions=0, window_leading_undo=0))
        timeout = observed['b']
        self.assertEqual((timeout['window_end'], timeout['window_elapsed_ms'], timeout['window_paste'],
                          timeout['window_direct_text'], timeout['window_leading_deletions']),
                         ('timeout', 10000, 1, 1, 0))
        self.assertEqual((observed['d']['window_forward_deletions'], observed['d']['window_undo'],
                          observed['d']['window_leading_forward_deletions'], observed['d']['window_leading_undo']),
                         (2, 1, 2, 1))
        self.assertEqual(set(columns(observed['e']).values()), {None})
        self.assertEqual(len(observed), 20)

    def test_inspect_lists_the_windows_of_its_own_commits(self):
        windows = self.result('inspect', 'a')['windows']
        self.assertEqual(windows, [dict(commit_id='commit-a', end='next_code', elapsed_ms=1500, deletions=2,
                                        forward_deletions=0, undo=0, direct_text=0, paste=0, leading_deletions=2,
                                        leading_forward_deletions=0, leading_undo=0)])
        self.assertIn('$.windows[0].end | "next_code"', self.run_cli('inspect', 'a'))
        self.assertEqual(self.result('inspect', 'raw-only')['windows'], [])
        self.assertEqual(self.result('inspect', 'e')['windows'], [])

    def test_coverage_counts_windows_of_the_selected_commits(self):
        every = dict(next_code=1, client_changed=1, deactivated=1, timeout=1)
        coverage = self.result()['coverage']
        self.assertEqual((coverage['commit_windows'], coverage['windows_by_end']), (4, every))
        quoted = self.result('summary', '--app', "app'quoted")['coverage']
        self.assertEqual((quoted['commit_windows'], quoted['windows_by_end']), (4, every))
        none = dict(next_code=0, client_changed=0, deactivated=0, timeout=0)
        other = self.result('summary', '--app', 'other.app')['coverage']
        self.assertEqual((other['commit_windows'], other['windows_by_end']), (0, none))
        exported = self.export_file()
        imported = self.result('summary', '--exports-only', '--input', str(exported))['coverage']
        self.assertEqual((imported['commit_windows'], imported['windows_by_end']), (4, every))

    def test_inspect_shows_candidate_ranking_facts(self):
        candidate = self.result('inspect', 'a')['decisions'][0]['snapshot']['candidates'][0]
        self.assertEqual((candidate['type'], candidate['corrected'], candidate['evidence']),
                         ('phrase', False, '0,3,n,1,0,n,phrase,0'))
        table = self.run_cli('inspect', 'a')
        for field, value in [('type', '"phrase"'), ('corrected', 'false'), ('evidence', '"0,3,n,1,0,n,phrase,0"')]:
            self.assertIn(f'$.decisions[0].snapshot.candidates[0].{field} | {value}', table)
        older = self.result('inspect', 'a')['decisions'][0]['first_page']['candidates'][0]
        self.assertNotIn('type', older)

    def replay_cases(self, *args, db=None, name='cases.jsonl'):
        """Run replay-cases into the temporary directory; returns the header and the cases."""
        out = Path(self.temp.name) / name
        self.run_cli('replay-cases', '--output', str(out), *args, '--format', 'json', db=db)
        lines = out.read_text(encoding='utf-8').splitlines()
        return json.loads(lines[0]), [json.loads(line) for line in lines[1:]]

    def test_formal_replay_uses_84_complete_local_days_across_dst(self):
        db = Path(self.temp.name) / 'replay.sqlite3'
        replay_fixture(db, dict(r1='2025-01-06T07:59:59.999Z', r2='2025-01-06T08:00:00.000Z',
                                r5='2025-03-31T06:59:59.999Z', r6='2025-03-31T07:00:00.000Z'))
        with local_timezone('America/Los_Angeles'):
            header, cases = self.replay_cases('--formal', '--until', '2025-03-31', db=db)
        self.assertEqual([case['composition_id'] for case in cases], ['r2', 'r5'])
        self.assertEqual(header['window'], dict(days=84, since='2025-01-06T08:00:00.000Z',
                                                until='2025-03-31T07:00:00.000Z', until_exclusive=True,
                                                days_with_cases=2, first_case_day='2025-01-06',
                                                last_case_day='2025-03-30'))

    def test_formal_replay_requires_a_fixed_complete_window(self):
        out = Path(self.temp.name) / 'cases.jsonl'
        tomorrow = (datetime.now(timezone.utc) + timedelta(days=1)).date().isoformat()
        invalid = [(), ('--until', tomorrow), ('--until', '2025-03-31T12:00:00Z'),
                   ('--until', '2025-03-31', '--since', '2025-01-06'), ('--until', '2025-03-31', '--days', '7')]
        with utc():
            for args in invalid:
                with self.subTest(args=args):
                    self.run_cli('replay-cases', '--formal', '--output', str(out), *args, success=False)
                    self.assertFalse(out.exists())

    def checkpoint(self, **options):
        declaration = dict(issue=375, candidate='swap', parameters=(1,), pass_rule='fixed > broken',
                           measurement='measurement-A', days=2, until=date(2026, 9, 8))
        return self.quality.ReplayCheckpoint(**{**declaration, **options})

    def test_checkpoint_requires_the_frozen_declaration(self):
        for key, value in [('issue', 0), ('candidate', ''), ('parameters', None), ('pass_rule', ''),
                           ('measurement', 'unknown'), ('days', 0), ('until', '2026-09-08')]:
            with self.subTest(key=key), self.assertRaises(self.quality.QueryError):
                self.checkpoint(**{key: value})

    def test_checkpoint_waits_for_the_exclusive_local_date_and_rebuilds_controls(self):
        path = Path(self.temp.name) / 'checkpoint.sqlite3'
        replay_fixture(path, checkpoint=True)
        plan = self.checkpoint()

        def swap(occurred_at, raw, context, candidates, slot):
            self.assertEqual(occurred_at, STAMP)
            print(raw, context, candidates)
            return candidates[0]['text'], candidates[slot]['text']

        output = io.StringIO()
        with utc8(), mock.patch.object(self.quality, 'date', wraps=date) as today:
            today.today.return_value = date(2026, 9, 7)
            with mock.patch.object(self.quality, 'replay_cases') as rebuild:
                coverage = plan.coverage(path)
                self.assertFalse(coverage['ready'])
                self.assertEqual(coverage['regular'], 5)
                self.assertEqual(coverage['text_free'], 1)
                self.assertEqual(coverage['days_without_run'], 1)
                with self.assertRaisesRegex(self.quality.QueryError, 'checkpoint'):
                    plan.score(path, swap)
                rebuild.assert_not_called()
            today.today.return_value = plan.until
            with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
                result = plan.score(path, swap)
                self.assertEqual(plan.score(path, swap), result)
        self.assertFalse(output.getvalue())
        self.assertTrue(result['coverage']['ready'])
        self.assertEqual(result['assessment'], 'exploratory')
        self.assertEqual(result['replay']['without_first_page'], 1)
        self.assertEqual(result['replay']['text_free_excluded'], 1)
        self.assertEqual(result['replay']['window']['days_with_cases'], 1)
        self.assertEqual(result['all'], dict(cases=3, fixed=2, broken=1))
        self.assertEqual(result['distinct'], dict(cases=2, fixed=1, broken=1))
        self.assertEqual(result['repeat'], dict(cases=1, fixed=1, broken=0))
        for marker in ('kaihui', '他说', '开会', '凯会', 'decision-p1', 'checkpoint.sqlite3', 'jsonl'):
            self.assertFalse(marker in json.dumps(result, ensure_ascii=False))

    def test_checkpoint_reveals_each_choice_only_after_the_prediction(self):
        path = Path(self.temp.name) / 'checkpoint.sqlite3'
        replay_fixture(path, checkpoint=True)
        plan = self.checkpoint()
        events = []

        def predict(occurred_at, raw, context, candidates, slot):
            events.append('predict')
            return candidates[0]['text'], candidates[slot]['text']

        def observe(occurred_at, raw, context, candidates, selected):
            events.append('leader' if selected == candidates[0]['text'] else 'runner-up')

        with utc8(), mock.patch.object(self.quality, 'date', wraps=date) as today:
            today.today.return_value = plan.until
            plan.score(path, predict, observe=observe)
        self.assertEqual(events, ['predict', 'runner-up', 'predict', 'leader', 'predict', 'runner-up'])

    def test_checkpoint_cleans_up_the_private_replay_on_success_and_failure(self):
        path = Path(self.temp.name) / 'checkpoint.sqlite3'
        replay_fixture(path)
        plan = self.checkpoint()
        directories = []
        rebuild = self.quality.replay_cases

        def inspect_output(db, args):
            result = rebuild(db, args)
            directories.append(args.output.parent)
            self.assertNotIn(ROOT, args.output.parents)
            self.assertEqual(stat.S_IMODE(args.output.parent.stat().st_mode), 0o700)
            self.assertEqual(stat.S_IMODE(args.output.stat().st_mode), 0o600)
            return result

        def fail(occurred_at, raw, context, candidates, slot):
            print(candidates, file=sys.stderr)
            raise ValueError(raw)

        def unchanged(occurred_at, raw, context, candidates, slot):
            return candidates[0]['text'], candidates[0]['text']

        errors = io.StringIO()
        with utc8(), mock.patch.object(self.quality, 'replay_cases', inspect_output):
            with mock.patch.object(self.quality, 'date', wraps=date) as today:
                today.today.return_value = plan.until
                result = plan.score(path, unchanged)
                self.assertEqual(result['all'], dict(cases=4, fixed=0, broken=0))
                self.assertEqual(result['replay']['without_evidence'], 2)
                with contextlib.redirect_stderr(errors), self.assertRaises(self.quality.QueryError) as raised:
                    plan.score(path, fail)
        self.assertFalse(errors.getvalue())
        self.assertFalse('kaihui' in str(raised.exception))
        self.assertEqual(len(directories), 2)
        self.assertTrue(all(not directory.exists() for directory in directories))

    def test_checkpoint_separates_measurements_and_accounts_for_corrections(self):
        path = Path(self.temp.name) / 'checkpoint.sqlite3'
        retype_fixture(path)
        with contextlib.closing(sqlite3.connect(path)) as db, db:
            insert(db, 'config_revisions', id='rev2', fingerprint='other', created_at=STAMP,
                   applied_config_json='{}', build_metadata_json='{}', engine_version='1.17.0',
                   metric_rule_version=1, measurement_fingerprint='measurement-B')
            db.execute("UPDATE candidate_decisions SET config_revision_id='rev2' WHERE composition_id='kept'")

        def unchanged(occurred_at, raw, context, candidates, slot):
            return candidates[0]['text'], candidates[0]['text']

        first = self.checkpoint(days=84)
        second = self.checkpoint(measurement='measurement-B')
        with utc8(), mock.patch.object(self.quality, 'date', wraps=date) as today:
            today.today.return_value = first.until
            result = first.score(path, unchanged)
            other = second.score(path, unchanged)
        self.assertEqual(result['assessment'], 'exploratory')
        self.assertEqual(result['all']['cases'], 11)
        self.assertEqual(result['replay']['window']['days'], 84)
        self.assertEqual(result['replay']['reverted_excluded'], 9)
        self.assertEqual(result['replay']['reverted_relabelled'], 3)
        self.assertEqual(result['replay']['correction_attempts_collapsed'], 3)
        self.assertEqual(other['all']['cases'], 1)
        self.assertEqual(other['replay']['reverted_excluded'], 0)

    def test_routine_trend_still_defaults_to_28_days(self):
        with utc():
            trend = self.result('trend', '--until', '2026-09-08')
        self.assertEqual(trend['window']['days'], 28)
        self.assertEqual(trend['window']['first_day'], '2026-08-11')

    def test_replay_cases_take_candidates_from_the_snapshot_or_the_first_page(self):
        db = Path(self.temp.name) / 'replay.sqlite3'
        replay_fixture(db)
        header, cases = self.replay_cases('--since', '2026-09-01', '--until', '2026-09-08', db=db)
        self.assertEqual({key: header[key] for key in ('cases', 'text_free_excluded', 'without_evidence',
                                                       'without_first_page')},
                         dict(cases=4, text_free_excluded=1, without_evidence=2, without_first_page=2))
        self.assertEqual(header['window'], dict(since=self.quality.timestamp('2026-09-01'),
                                                until=self.quality.timestamp('2026-09-08')))
        self.assertLess(abs(datetime.now(timezone.utc) - datetime.fromisoformat(
            header['generated_at'].replace('Z', '+00:00'))), timedelta(minutes=5))
        self.assertEqual([case['composition_id'] for case in cases], ['r1', 'r2', 'r5', 'r6'])
        listed, first_page = cases[0], cases[1]
        self.assertEqual(listed['candidates_from'], 'snapshot')
        self.assertEqual([c['text'] for c in listed['candidates']], ['凯会', '开会', '开汇'])
        self.assertEqual(listed['candidates'][1], dict(
            text='开会', display_index=1, native_index=0, native_rank=1, type='phrase', corrected=False,
            evidence='0,6,n,1,0,n,phrase,0', source=None))
        self.assertEqual([c['native_rank'] for c in listed['candidates']], [2, 1, 3])
        self.assertEqual((listed['decision_id'], listed['raw_input'], listed['preceding_context'], listed['page']),
                         ('decision-r1', 'kaihui', '他说', 0))
        self.assertEqual((listed['selected_display_index'], listed['selected_text'], listed['committed_text']),
                         (1, '开会', '开会'))
        self.assertEqual(listed['occurred_at'], STAMP)
        self.assertEqual(first_page['candidates_from'], 'first_page')
        self.assertEqual(first_page['page'], 1)
        self.assertEqual([c['text'] for c in first_page['candidates']], ['汇', '会', '灰'])
        self.assertEqual((first_page['selected_display_index'], first_page['selected_text']), (0, '辉'))
        before_facts, partial = cases[2], cases[3]
        self.assertTrue(all(c['type'] is None and c['corrected'] is None and c['evidence'] is None
                            for c in before_facts['candidates']))
        self.assertEqual([c['evidence'] is None for c in partial['candidates']], [False, True])
        header, cases = self.replay_cases(db=db, name='all.jsonl')
        self.assertEqual((header['cases'], header['window']), (5, dict(since=None, until=None)))
        self.assertEqual(cases[0]['composition_id'], 'w1')

    def test_replay_cases_default_to_chinese_and_skip_text_free_records(self):
        db = Path(self.temp.name) / 'replay.sqlite3'
        replay_fixture(db)
        header, cases = self.replay_cases(db=db)
        self.assertNotIn('r7', [case['composition_id'] for case in cases])
        self.assertNotIn('r8', [case['composition_id'] for case in cases])
        self.assertEqual(header['text_free_excluded'], 1)
        header, cases = self.replay_cases('--kind', 'emoji', db=db, name='emoji.jsonl')
        self.assertEqual([case['composition_id'] for case in cases], ['r8'])
        self.assertEqual(header['text_free_excluded'], 0)

    def test_replay_cases_relabel_or_exclude_reverted_decisions(self):
        db = Path(self.temp.name) / 'retype.sqlite3'
        retype_fixture(db)
        header, cases = self.replay_cases(db=db)
        counts = ('cases', 'without_evidence', 'reverted_excluded', 'reverted_relabelled')
        self.assertEqual({key: header[key] for key in counts},
                         dict(cases=12, without_evidence=0, reverted_excluded=9, reverted_relabelled=3))
        exported = ['kept-0', 'same-0', 'early-0', 'split_retype-0',
                    'off_list_retype-0', 'undo_retype-0', 'typed_on_retype-0', 'late_retype-0', 'again_retype-0',
                    'pair_retype-0', 'busy_retype-0', 'busy_retype-1']
        self.assertEqual([case['decision_id'] for case in cases], [f'decision-{name}' for name in exported])
        relabelled = {case['composition_id']: (case['raw_input'], case['selected_display_index'],
                                               case['selected_text'], case['committed_text'])
                      for case in cases if case['relabelled']}
        self.assertEqual(relabelled, {'same': ('shiyan', 1, '实验', '实验'), 'early': ('wom', 1, '我们', '我们'),
                                      'again_retype': ('shiyan', 1, '实验', '实验')})
        kept = cases[0]
        self.assertEqual((kept['selected_display_index'], kept['selected_text'], kept['committed_text'],
                          kept['relabelled']), (0, '你好', '你好', False))
        export = Path(self.temp.name) / 'retype-export.json'
        self.run_cli('export', '--output', str(export), db=db)
        imported, imported_cases = self.replay_cases('--exports-only', '--input', str(export), db=db,
                                                     name='retype-exchange.jsonl')
        self.assertEqual({key: imported[key] for key in counts}, {key: header[key] for key in counts})
        self.assertEqual([(case['selected_text'], case['relabelled']) for case in imported_cases],
                         [(case['selected_text'], case['relabelled']) for case in cases])

    def test_replay_delayed_correction_uses_composition_timeline(self):
        db = Path(self.temp.name) / 'delayed.sqlite3'
        retype_fixture(db)
        with sqlite3.connect(db) as connection:
            connection.execute("UPDATE compositions SET operations_json='{}' WHERE id='same_retype'")
            for cid in ('same', 'same_retype'):
                snapshot = json.loads(connection.execute(
                    'SELECT snapshot_json FROM candidate_decisions WHERE composition_id=?', (cid,)).fetchone()[0])
                snapshot['precedingContext'] = '开展'
                connection.execute('UPDATE candidate_decisions SET snapshot_json=?,first_page_json=? '
                                   'WHERE composition_id=?', (json.dumps(snapshot), json.dumps(snapshot), cid))
            stamp = '2026-09-06T16:00:01.500Z'
            insert(connection, 'compositions', id='cancelled-next', run_id='run', started_at=stamp, ended_at=stamp,
                   app_bundle_id='app', outcome='cancelled', page_history_truncated=0, dropped_page_count=0,
                   operations_json='{"inputBeforeDeletion":"j"}')
        header, cases = self.replay_cases(db=db)
        original = next(case for case in cases if case['composition_id'] == 'same')
        self.assertEqual(original['selected_text'], '实验')
        self.assertEqual(original['correction_evidence'], 'inferred_context_return')
        self.assertNotIn('same_retype', [case['composition_id'] for case in cases])
        self.assertEqual(header['correction_chains_inferred'], 1)
        self.assertEqual(header['correction_chains_direct'], 2)

    def test_delayed_corrections_are_bounded_inferences_and_count_once(self):
        def fixture():
            cases = []
            timeline = {}
            for index, selected in ((0, '试验'), (2, '实验'), (4, '实言')):
                stamp = f'2026-09-06T16:00:0{index}.000Z'
                cid = str(index)
                cases.append(dict(decision_id=cid, composition_id=cid, occurred_at=stamp,
                    raw_input='shiyan', preceding_context='开展', selected_text=selected,
                    selected_display_index=index // 2, committed_text=selected, relabelled=False,
                    candidates=[dict(text=text, display_index=i, evidence='0,6,n,1,0,n,phrase,0')
                                for i, text in enumerate(('试验', '实验', '实言'))]))
                timeline[cid] = dict(started=stamp, identity=('run', 'app', 'config'), eligible=True,
                                     cancelled=False, committed=True)
            for index in (1, 3):
                timeline[str(index)] = dict(started=f'2026-09-06T16:00:0{index}.000Z',
                    identity=('run', 'app', None), eligible=False, cancelled=True, committed=False)
            return cases, timeline

        cases, timeline = fixture()
        result, counts = self.quality.collapse_replay_corrections(cases, timeline)
        self.assertEqual(len(result), 1)
        self.assertEqual(result[0]['selected_text'], '实言')
        self.assertEqual(result[0]['correction_evidence'], 'inferred_context_return')
        self.assertEqual(counts['correction_chains_inferred'], 1)
        self.assertEqual(counts['correction_attempts_collapsed'], 2)
        for failure in ('time', 'context', 'app', 'run', 'config', 'partial', 'missing', 'ambiguous'):
            with self.subTest(failure=failure):
                cases, timeline = fixture()
                cases = cases[:2]
                if failure == 'time':
                    cases[1]['occurred_at'] = '2026-09-06T16:00:12.000Z'
                if failure == 'context':
                    cases[1]['preceding_context'] = '另一个位置'
                if failure in ('app', 'run', 'config'):
                    identity = list(timeline['2']['identity'])
                    identity[{'run': 0, 'app': 1, 'config': 2}[failure]] = 'different'
                    timeline['2']['identity'] = tuple(identity)
                if failure == 'partial':
                    timeline['2']['eligible'] = False
                if failure == 'missing':
                    cases[0]['preceding_context'] = ''
                if failure == 'ambiguous':
                    cases[0]['candidates'].append(dict(text='实', display_index=3,
                                                       evidence='0,6,n,1,0,n,phrase,0'))
                result, counts = self.quality.collapse_replay_corrections(cases, timeline)
                self.assertEqual(len(result), 2)
                self.assertEqual(counts['correction_chains_inferred'], 0)
        cases, timeline = fixture()
        cases = cases[:2]
        cases[1]['raw_input'] = 'shiyanjieguo'
        cases[1]['selected_text'] = '实验结果'
        result, _ = self.quality.collapse_replay_corrections(cases, timeline)
        self.assertEqual(len(result), 1)
        self.assertEqual(result[0]['selected_text'], '实验')
        self.assertEqual(result[0]['committed_text'], '实验')

    def test_replay_cases_read_exports_too(self):
        db = Path(self.temp.name) / 'replay.sqlite3'
        replay_fixture(db)
        exported = Path(self.temp.name) / 'replay-export.json'
        self.run_cli('export', '--output', str(exported), db=db)
        header, cases = self.replay_cases('--exports-only', '--input', str(exported), db=db, name='exchange.jsonl')
        expected, _ = self.replay_cases(db=db, name='local.jsonl')
        self.assertEqual(header['cases'], expected['cases'])
        self.assertEqual(len({case['composition_id'].split(':')[0] for case in cases}), 1)

    def test_replay_cases_refuse_an_output_inside_the_repository_or_an_existing_file(self):
        db = Path(self.temp.name) / 'replay.sqlite3'
        replay_fixture(db)
        for inside in (ROOT / 'replay-cases-refused.jsonl', ROOT / 'macOS/Tests/no-such-directory/cases.jsonl'):
            self.assertIn('outside the repository', self.run_cli('replay-cases', '--output', str(inside),
                                                                  db=db, success=False))
            self.assertFalse(inside.exists())
        out = Path(self.temp.name) / 'once.jsonl'
        self.run_cli('replay-cases', '--output', str(out), db=db)
        before = out.read_bytes()
        self.run_cli('replay-cases', '--output', str(out), db=db, success=False)
        self.assertEqual(out.read_bytes(), before)
        self.assertEqual(out.stat().st_mode & 0o077, 0, 'replay files hold typed text')
        self.run_cli('replay-cases', db=db, success=False)

    def test_wilson_interval_matches_published_values(self):
        low, high = self.quality.wilson(8, 10)
        self.assertAlmostEqual(low, 0.4902, places=4)
        self.assertAlmostEqual(high, 0.9433, places=4)
        self.assertEqual(self.quality.wilson(0, 0), (None, None))
        self.assertEqual(self.quality.wilson(0, 20)[0], 0.0)
        self.assertEqual(self.quality.wilson(20, 20)[1], 1.0)

    def test_trend_reports_wilson_paging_and_selection_length(self):
        db = Path(self.temp.name) / 'replay.sqlite3'
        replay_fixture(db)
        trend = self.result('trend', '--days', '28', '--until', '2026-09-08', db=db)
        for name, series in trend['series'].items():
            for point in series:
                for window in ('daily', 'rolling_7d', 'rolling_28d'):
                    metric = point[window]
                    for key in ('top1_wilson_low', 'top1_wilson_high', 'paged_selected', 'paged_rate',
                                'by_selection_length', 'text_free', 'length_unavailable'):
                        self.assertIn(key, metric, f'{name} {point["date"]} {window}')
                    self.assertEqual(list(metric['by_selection_length']), ['1', '2', '3+'])
                    if metric['top1_rate'] is None:
                        self.assertEqual((metric['top1_wilson_low'], metric['top1_wilson_high']), (None, None))
                        self.assertIsNone(metric['paged_rate'])
                    else:
                        self.assertLessEqual(metric['top1_wilson_low'], metric['top1_rate'])
                        self.assertLessEqual(metric['top1_rate'], metric['top1_wilson_high'])
        month = trend['series']['chinese'][-1]['rolling_28d']
        self.assertEqual((month['known_rank'], month['top1_selected'], month['top3_selected']), (7, 3, 4))
        self.assertEqual((month['paged_selected'], month['text_free'], month['length_unavailable']), (3, 1, 0))
        self.assertAlmostEqual(month['paged_rate'], 3 / 7)
        self.assertAlmostEqual(month['top1_wilson_low'], 0.1582, places=4)
        self.assertAlmostEqual(month['top1_wilson_high'], 0.7495, places=4)
        buckets = month['by_selection_length']
        counts = {key: (b['known_rank'], b['top1_selected'], b['top3_selected'], b['paged_selected'])
                  for key, b in buckets.items()}
        self.assertEqual(counts, {'1': (3, 2, 2, 1), '2': (2, 1, 2, 0), '3+': (2, 0, 0, 2)})
        self.assertEqual(sum(b['known_rank'] for b in buckets.values()) + month['length_unavailable'],
                         month['known_rank'])
        self.assertAlmostEqual(buckets['2']['top3_rate'], 1.0)
        self.assertAlmostEqual(buckets['1']['top1_wilson_low'], self.quality.wilson(2, 3)[0])
        self.assertEqual((buckets['3+']['top1_rate'], buckets['3+']['top1_wilson_low']), (0.0, 0.0))
        self.assertNotIn('by_selection_length', buckets['1'])
        self.assertNotIn('text_free', buckets['1'])
        self.assertNotIn('length_unavailable', buckets['1'])
        overall = trend['series']['overall'][-1]['rolling_28d']
        self.assertEqual(overall['known_rank'], 11)
        symbols = trend['series']['symbol'][-1]['rolling_28d']
        self.assertEqual((symbols['known_rank'], symbols['text_free'], symbols['length_unavailable']), (3, 1, 2))
        self.assertEqual({key: b['known_rank'] for key, b in symbols['by_selection_length'].items()},
                         {'1': 0, '2': 1, '3+': 0})
        self.assertEqual(sum(b['known_rank'] for b in overall['by_selection_length'].values())
                         + overall['length_unavailable'], overall['known_rank'])
        for point in trend['series']['overall']:
            for window in ('daily', 'rolling_7d', 'rolling_28d'):
                metric = point[window]
                self.assertEqual(sum(b['known_rank'] for b in metric['by_selection_length'].values())
                                 + metric['length_unavailable'], metric['known_rank'], point['date'])
        for output in (self.run_cli('trend', '--days', '28', '--until', '2026-09-08', db=db),
                       self.run_cli('trend', '--days', '28', '--until', '2026-09-08', '--format', 'csv', db=db)):
            for field in ('rolling_28d.top1_wilson_low', 'rolling_28d.paged_rate',
                          'rolling_28d.by_selection_length.1.top1_rate',
                          'rolling_28d.by_selection_length.2.top1_rate',
                          'rolling_28d.by_selection_length.3+.top1_rate'):
                self.assertIn(field, output)

    def test_trend_fields_exist_on_the_base_fixture(self):
        trend = self.result('trend', '--days', '7', '--until', '2026-09-08')
        month = trend['series']['overall'][-1]['rolling_28d']
        self.assertEqual((month['known_rank'], month['top1_selected'], month['paged_selected']), (11, 1, 10))
        self.assertAlmostEqual(month['paged_rate'], 10 / 11)
        self.assertEqual(month['length_unavailable'], 0)
        buckets = month['by_selection_length']
        self.assertEqual((buckets['1']['known_rank'], buckets['1']['top1_selected']), (11, 1))
        self.assertEqual((buckets['2']['known_rank'], buckets['2']['top1_rate'], buckets['3+']['top1_wilson_low']),
                         (0, None, None))
        self.assertEqual(self.result('trend', '--days', '7')['series']['overall'][0]['daily']['top1_wilson_low'],
                         None)

    def scorecard_db(self):
        db = Path(self.temp.name) / 'scorecard.sqlite3'
        if not db.exists():
            scorecard_fixture(db)
        return db

    def scorecard_trend(self, *args, db=None):
        with utc():
            return self.result('trend', '--days', '28', '--until', '2026-09-08', *args, db=db or self.scorecard_db())

    def assert_scorecard_fields(self, trend):
        """Every decision field is on every point and in every bucket; the composition and commit fields are on
        every point only, and their overall-only rates are null outside `overall`."""
        for name, series in trend['series'].items():
            for point in series:
                for window in ('daily', 'rolling_7d', 'rolling_28d'):
                    metric = point[window]
                    label = f'{name} {point["date"]} {window}'
                    for key in DECISION_FIELDS + COMPOSITION_FIELDS:
                        self.assertIn(key, metric, label)
                    for key in COMPOSITION_COUNTER_FIELDS:
                        self.assertIsInstance(metric[key], int, f'{label} {key}')
                    for length, bucket in metric['by_selection_length'].items():
                        for key in DECISION_FIELDS:
                            self.assertIn(key, bucket, f'{label} {length}')
                        for key in COMPOSITION_FIELDS:
                            self.assertNotIn(key, bucket, f'{label} {length}')
                    if name != 'overall':
                        for key in OVERALL_ONLY_FIELDS:
                            self.assertIsNone(metric[key], f'{label} {key}')

    def test_kspc_issued_characters_and_observed_corrections(self):
        db = Path(self.temp.name) / 'keys.sqlite3'
        with contextlib.closing(scorecard_store(db)) as store:
            add_kspc(store, 'A', start=DAY_BEFORE)
            add_kspc(store, 'B', 7, '是', candidateMoves=3, pageTurns=1)
            add_kspc(store, 'C', 8, preeditEdits=1)
            add_kspc(store, 'D', 9, '我们去', triggers=('digit', 'space'))
            add_kspc(store, 'E', 5, triggers=('panel',))
            add_kspc(store, 'F')
            add_kspc(store, 'G')
            add_kspc(store, 'H')
            add_kspc(store, 'I', free=True)
            windows = [window(cid, 'next_code', 0) for cid in 'ABCDEI']
            windows.append(window('F', 'timeout', 10000, deletions=2, leadingDeletions=2))
            windows.append(window('G', 'deactivated', 200, forwardDeletions=1, undo=1, leadingUndo=1))
            add_kspc(store, 'carrier', start=AFTER_UNTIL, revision='rev2', postCommitWindows=windows)
            store.commit()
        with utc():
            result = self.result('summary', '--until', '2026-09-08', db=db)
        expected = dict(definition_version=2, input=9, compositions=9, keypresses=59, characters=18,
                        covered_compositions=8, covered_keypresses=53, covered_characters=16,
                        correction_keys=4, window_missing=1, window_invalid=0, base_covered=53 / 16,
                        correction=4 / 16, adjusted=57 / 16, window_coverage=8 / 9, character_coverage=16 / 18,
                        page_requests=0, page_turns=1, candidate_moves=3, preedit_edits=1,
                        keyboard_selections=9, panel_selections=1, text_free_compositions=1)
        points = self.scorecard_trend(db=db)['series']['overall']
        self.assertEqual(points[-2]['daily']['kspc'], 53 / 16)
        for row in (result['coverage'], result['kspc_cohorts'][0], points[-1]['rolling_7d'], points[-1]['rolling_28d']):
            self.assertEqual(row['kspc'], 59 / 18)
            for key, value in expected.items():
                self.assertEqual(row['kspc_' + key], value, key)
            self.assertEqual(row['kspc_windows_by_end'], dict(next_code=6, timeout=1, client_changed=0, deactivated=1))
        for cid, base, adjusted in [('A', 3, 3), ('B', 7, 7), ('C', 4, 4), ('D', 3, 3), ('E', 2.5, 2.5),
                                    ('F', 3, 4), ('G', 3, 4), ('H', 3, None), ('I', 3, 3)]:
            metric = self.result('summary', '--app', cid, db=db)['coverage']
            self.assertEqual((metric['kspc'], metric['kspc_adjusted']), (base, adjusted), cid)
        for cmd in [('summary', '--app', 'B'), ('trend', '--days', '1', '--until', '2026-09-07')]:
            table = self.run_cli(*cmd, db=db)
            csv_output = self.run_cli(*cmd, '--format', 'csv', db=db)
            for key in ('kspc_adjusted', 'kspc_exclusions', 'kspc_window_coverage', 'kspc_panel_selections'):
                self.assertIn('.' + key, table)
                self.assertIn('.' + key, csv_output)

    def test_kspc_exclusions_and_fingerprint_isolation(self):
        db = Path(self.temp.name) / 'excluded.sqlite3'
        with contextlib.closing(scorecard_store(db)) as store:
            for text in ('hello', 'a😀', '123', '，', '😀', '䷀'):
                add_kspc(store, text, text=text)
            for outcome in ('cancelled', 'interrupted', 'unknown'):
                add_kspc(store, outcome, outcome=outcome)
            for kind in ('raw_return', 'forced_flush', 'mode_toggle', 'ascii', 'voice'):
                add_kspc(store, kind, kind=kind)
            add_kspc(store, 'ai', reason='ai_adopted')
            add_kspc(store, 'not-issued', issued=0)
            add_kspc(store, 'irregular', regular=0)
            add_kspc(store, 'redacted', free=True, content='mixed')
            add_kspc(store, 'two')
            insert(store, 'commits', id='extra', composition_id='two', issued_at=STAMP, kind='candidate',
                   insertion_issued=1, text='是', character_count=1)
            for index, keys in enumerate([None, -1, 2.5, True, '5']):
                add_kspc(store, f'keys-{index}', keys)
            for index, count in enumerate([None, 0, 1.5]):
                cid = f'count-{index}'
                add_kspc(store, cid)
                store.execute('UPDATE commits SET character_count=? WHERE id=?', (count, cid))
            add_kspc(store, 'mixed', 0, '豈a', content='mixed')
            add_kspc(store, 'old', 100, '旧', start=OLDER, revision='rev2')
            add_kspc(store, 'ambiguous', start=OLDER, triggers=('space', 'digit'))
            store.execute("UPDATE candidate_decisions SET config_revision_id='rev2' WHERE id='ambiguous-1'")
            store.commit()
        result = self.result('summary', db=db)
        pooled = result['coverage']
        self.assertIsNone(pooled['kspc'])
        self.assertEqual(pooled['kspc_input'], pooled['kspc_compositions'] + sum(pooled['kspc_exclusions'].values()))
        cohorts = {row['measurement_fingerprint']: row for row in result['kspc_cohorts']}
        self.assertEqual(cohorts['measurement-B']['kspc'], 100)
        self.assertIsNone(cohorts['unknown']['kspc'])
        self.assertEqual(cohorts['unknown']['kspc_exclusions']['fingerprint'], 1)
        a = cohorts['measurement-A']
        self.assertEqual((a['kspc_zero_key_compositions'], a['kspc']), (1, 0))
        self.assertEqual(a['kspc_exclusions'], dict(fingerprint=0, outcome=3, modality=2, commit_count=1,
                         commit_kind=4, not_issued=1, decision=1, no_han=6, unclassified=1, keypresses=5, characters=3))
        self.assertEqual(self.scorecard_trend(db=db)['series']['overall'][-1]['rolling_28d']['kspc'], 0)
        exact = self.result('summary', '--config', 'fingerprint-rev1', db=db)
        self.assertIsNone(exact['coverage']['kspc'])
        self.assertEqual(exact['coverage']['kspc_exclusions']['fingerprint'], 1)
        filtered = self.result('summary', '--kind', 'mixed', db=db)
        self.assertIsNone(filtered['coverage']['kspc'])
        self.assertIsNone(filtered['kspc_cohorts'][0]['kspc'])

    def test_kspc_invalid_windows_and_incomplete_timing(self):
        db = Path(self.temp.name) / 'windows.sqlite3'
        with contextlib.closing(scorecard_store(db)) as store:
            samples = [dict(sequence=i, kind=kind) for i, kind in
                       enumerate(('typing', 'space', 'digit', 'page', 'backspace', 'shortcut'))]
            timing = dict(version=1, droppedKeyCount=0, keySamples=samples)
            add_kspc(store, 'good', timing=timing)
            good = window('good', 'next_code', 300, undo=1, leadingUndo=1)
            windows = [good, good]
            for index, override in enumerate([dict(end='bad'), dict(elapsedMilliseconds=10001), dict(deletions=-1),
                                              dict(undo=True), dict(forwardDeletions=0.5), dict(undo=None)]):
                cid = str(index)
                add_kspc(store, cid, timing=dict(timing, droppedKeyCount=1))
                windows.append(dict(window(cid, 'timeout', 10), **override))
            add_kspc(store, 'conflict', timing=dict(timing, keySamples=samples[:-1] + samples[:1]))
            windows.extend([window('conflict', 'timeout', 10, undo=n) for n in (0, 1)])
            add_kspc(store, 'carrier', timing=dict(timing, version=2), postCommitWindows=windows)
            store.commit()
        row = self.result('summary', db=db)['coverage']
        self.assertEqual((row['valid'], row['candidate_commits'], row['commit_windows']), (9, 9, 1))
        self.assertEqual((row['kspc_window_missing'], row['kspc_window_invalid'], row['kspc_correction_keys']),
                         (1, 7, 1))
        self.assertEqual((row['kspc_adjusted'], row['kspc_timing_coverage'], row['kspc_timing_keypresses']),
                         (7 / 2, 1 / 9, 6))
        self.assertEqual(row['kspc_key_kinds'], dict(typing=1, space=1, digit=1, navigation=1, editing=1, other=1))
        for cid in ('carrier', 'conflict', 'absent'):
            row = self.result('summary', '--app', cid, db=db)['coverage']
            self.assertIsNone(row['kspc_base_covered'])
            self.assertIsNone(row['kspc_correction'])
            self.assertIsNone(row['kspc_adjusted'])
            self.assertIsNone(row['kspc_key_kinds'])

    def test_scorecard_counters_by_hand(self):
        trend = self.scorecard_trend()
        self.assertEqual(trend['metric_scope'], dict(
            rule_fingerprint='measurement-A', policy='latest_compatible_metric_rules', included_decisions=16,
            excluded_decisions=1, excluded_unknown_decisions=0, included_compositions=21,
            excluded_compositions=3, excluded_unknown_compositions=1))
        wilson = self.quality.wilson
        overall = trend['series']['overall'][-1]['rolling_28d']
        self.assertEqual({key: overall[key] for key in DECISION_FIELDS if not key.endswith(('_rate', '_share'))
                          and 'wilson' not in key},
                         dict(onekey_selected=8, misses=5, learned_misses=1, misses_with_provenance=5,
                              learned_leader=2, learned_leader_missed=1, dictionary_leader=10,
                              dictionary_leader_missed=2))
        self.assertEqual(overall['valid'], 15)
        self.assertEqual((overall['onekey_rate'], overall['learned_miss_share'], overall['learned_leader_miss_rate'],
                          overall['dictionary_leader_miss_rate']), (8 / 15, 1 / 5, 1 / 2, 2 / 10))
        for name, counts in [('onekey', (8, 15)), ('learned_miss', (1, 5)), ('learned_leader_miss', (1, 2)),
                             ('dictionary_leader_miss', (2, 10))]:
            self.assertEqual((overall[f'{name}_wilson_low'], overall[f'{name}_wilson_high']), wilson(*counts), name)
        self.assertEqual({key: overall[key] for key in COMPOSITION_COUNTER_FIELDS}, dict(
            code_compositions=19, cancelled_compositions=3, edited_compositions=2,
            regular_committed_compositions=12, regular_decisions=14, kspc_compositions=9, kspc_keypresses=49,
            kspc_characters=15, kspc_text_free_compositions=1, candidate_commits=15, raw_return_commits=2))
        self.assertEqual((overall['cancel_rate'], overall['preedit_edit_rate'], overall['decisions_per_composition'],
                          overall['kspc'], overall['raw_commit_rate']), (3 / 19, 2 / 19, 14 / 12, 49 / 15, 2 / 17))
        for name, counts in [('cancel', (3, 19)), ('preedit_edit', (2, 19)), ('raw_commit', (2, 17))]:
            self.assertEqual((overall[f'{name}_wilson_low'], overall[f'{name}_wilson_high']), wilson(*counts), name)
        self.assertNotIn('kspc_wilson_low', overall)
        self.assertNotIn('decisions_per_composition_wilson_low', overall)
        chinese = trend['series']['chinese'][-1]['rolling_28d']
        self.assertEqual({key: chinese[key] for key in DECISION_FIELDS[:8]} | dict(valid=chinese['valid']),
                         dict(onekey_selected=6, misses=5, learned_misses=1, misses_with_provenance=5,
                              learned_leader=1, learned_leader_missed=1, dictionary_leader=10,
                              dictionary_leader_missed=2, valid=13))
        self.assertEqual((chinese['onekey_rate'], chinese['learned_miss_share'], chinese['learned_leader_miss_rate'],
                          chinese['dictionary_leader_miss_rate']), (6 / 13, 1 / 5, 1.0, 1 / 5))
        self.assertEqual({key: chinese[key] for key in COMPOSITION_COUNTER_FIELDS}, dict(
            code_compositions=11, cancelled_compositions=1, edited_compositions=1,
            regular_committed_compositions=10, regular_decisions=11, kspc_compositions=9, kspc_keypresses=49,
            kspc_characters=15, kspc_text_free_compositions=1, candidate_commits=12, raw_return_commits=0))
        self.assertEqual((chinese['decisions_per_composition'], chinese['kspc']), (11 / 10, 49 / 15))
        for key in OVERALL_ONLY_FIELDS:
            self.assertIsNone(chinese[key], key)
        unknown = trend['series']['unknown'][-1]['rolling_28d']
        self.assertEqual((unknown['code_compositions'], unknown['cancelled_compositions'],
                          unknown['edited_compositions'], unknown['raw_return_commits']), (6, 2, 1, 2))
        self.assertEqual((unknown['raw_commit_rate'], unknown['cancel_rate'], unknown['kspc'],
                          unknown['decisions_per_composition']), (None, None, None, None))
        english = trend['series']['english'][-1]['rolling_28d']
        self.assertEqual((english['regular_decisions'], english['kspc'], english['decisions_per_composition']),
                         (1, None, 1.0))
        self.assertEqual((english['valid'], english['onekey_rate'], english['learned_leader'],
                          english['learned_leader_miss_rate'], english['learned_miss_share']),
                         (2, 1.0, 1, 0.0, None))
        mixed = trend['series']['mixed'][-1]['rolling_28d']
        self.assertEqual((mixed['regular_decisions'], mixed['kspc'], mixed['decisions_per_composition']),
                         (2, None, 2.0))
        buckets = overall['by_selection_length']
        fields = ('valid', 'onekey_selected', 'misses', 'learned_misses', 'misses_with_provenance', 'learned_leader',
                  'learned_leader_missed', 'dictionary_leader', 'dictionary_leader_missed')
        self.assertEqual({length: tuple(bucket[key] for key in fields) for length, bucket in buckets.items()},
                         {'1': (7, 2, 3, 0, 3, 0, 0, 6, 2), '2': (6, 5, 1, 0, 1, 1, 1, 4, 0),
                          '3+': (2, 1, 1, 1, 1, 1, 0, 0, 0)})
        self.assertEqual(buckets['2']['onekey_rate'], 5 / 6)
        self.assertEqual((buckets['2']['onekey_wilson_low'], buckets['2']['onekey_wilson_high']), wilson(5, 6))
        self.assertIsNone(buckets['1']['learned_leader_miss_rate'])
        self.assertEqual((buckets['3+']['learned_miss_share'], buckets['3+']['dictionary_leader_miss_rate']),
                         (1.0, None))
        week = trend['series']['overall'][-1]['rolling_7d']
        self.assertEqual({key: week[key] for key in COMPOSITION_COUNTER_FIELDS},
                         {key: overall[key] for key in COMPOSITION_COUNTER_FIELDS})
        days = {point['date']: point['daily'] for point in trend['series']['overall']}
        cancels = days['2026-09-05']
        self.assertEqual((cancels['decisions'], cancels['code_compositions'], cancels['cancelled_compositions'],
                          cancels['edited_compositions']), (0, 2, 2, 1))
        self.assertEqual((cancels['cancel_rate'], cancels['preedit_edit_rate']), (1.0, 0.5))
        self.assertEqual(cancels['quality_rate_status'], 'available_within_measurement_fingerprint')
        self.assertEqual((cancels['top1_rate'], cancels['onekey_rate'], cancels['decisions_per_composition'],
                          cancels['kspc'], cancels['raw_commit_rate']), (None, None, None, None, None))
        self.assertEqual((days['2026-09-06']['code_compositions'], days['2026-09-06']['cancel_rate']), (17, 1 / 17))
        for empty in (days['2026-09-07'], days['2026-08-20']):
            self.assertEqual(empty['quality_rate_status'], 'unavailable_without_measurement_evidence')
            self.assertEqual({key: empty[key] for key in COMPOSITION_COUNTER_FIELDS},
                             dict.fromkeys(COMPOSITION_COUNTER_FIELDS, 0))
            for key in ('cancel_rate', 'preedit_edit_rate', 'raw_commit_rate', 'kspc', 'decisions_per_composition',
                        'onekey_rate'):
                self.assertIsNone(empty[key], key)

    def test_scorecard_fields_are_on_every_point_and_bucket(self):
        self.assert_scorecard_fields(self.scorecard_trend())
        self.assert_scorecard_fields(self.result('trend', '--days', '7', '--until', '2026-09-08'))
        replay = Path(self.temp.name) / 'replay.sqlite3'
        replay_fixture(replay)
        self.assert_scorecard_fields(self.result('trend', '--days', '28', '--until', '2026-09-08', db=replay))
        fields = ('onekey_rate', 'onekey_wilson_low', 'learned_miss_share', 'learned_leader_miss_rate',
                  'dictionary_leader_miss_wilson_high', 'code_compositions', 'cancel_rate', 'cancel_wilson_low',
                  'preedit_edit_rate', 'decisions_per_composition', 'kspc', 'kspc_text_free_compositions',
                  'raw_commit_rate', 'raw_return_commits')
        with utc():
            table = self.run_cli('trend', '--days', '28', '--until', '2026-09-08', db=self.scorecard_db())
            csv_output = self.run_cli('trend', '--days', '28', '--until', '2026-09-08', '--format', 'csv',
                                      db=self.scorecard_db())
        listed = {row['path'] for row in csv.DictReader(io.StringIO(csv_output))}
        for field in fields:
            self.assertIn(f'overall[27].rolling_28d.{field}', ' '.join(listed))
            self.assertIn(f'.series.overall[27].rolling_28d.{field} |', table)
        self.assertIn('.series.overall[27].rolling_28d.by_selection_length.2.onekey_rate |', table)
        self.assertNotIn('by_selection_length.2.kspc', table)
        self.assertIn('.metric_scope.excluded_unknown_compositions | 1', table)

    def test_scorecard_composition_rates_are_null_under_a_kind_filter_and_zero_denominators(self):
        trend = self.scorecard_trend('--kind', 'chinese')
        for name in ('overall', 'chinese'):
            metric = trend['series'][name][-1]['rolling_28d']
            self.assertEqual((metric['code_compositions'], metric['cancelled_compositions']), (12, 1), name)
            for key in COMPOSITION_FIELDS[len(COMPOSITION_COUNTER_FIELDS):]:
                self.assertIsNone(metric[key], f'{name} {key}')
            self.assertEqual(metric['quality_rate_status'], 'available_within_measurement_fingerprint')
        self.assert_scorecard_fields(trend)
        free = self.scorecard_trend('--app', 'app.free')['series']['overall'][-1]['rolling_28d']
        self.assertEqual({key: free[key] for key in COMPOSITION_COUNTER_FIELDS}, dict(
            code_compositions=1, cancelled_compositions=0, edited_compositions=0, regular_committed_compositions=1,
            regular_decisions=1, kspc_compositions=1, kspc_keypresses=5, kspc_characters=2,
            kspc_text_free_compositions=1, candidate_commits=1, raw_return_commits=0))
        self.assertEqual(free['kspc'], 5 / 2)
        self.assertEqual((free['cancel_rate'], free['preedit_edit_rate'], free['raw_commit_rate'],
                          free['decisions_per_composition']), (0.0, 0.0, 0.0, 1.0))
        self.assertEqual((free['cancel_wilson_low'], free['cancel_wilson_high']), self.quality.wilson(0, 1))
        nothing = self.scorecard_trend('--app', 'no.such.app')['series']['overall'][-1]['rolling_28d']
        self.assertEqual(nothing['quality_rate_status'], 'unavailable_without_measurement_evidence')
        self.assertEqual({key: nothing[key] for key in COMPOSITION_COUNTER_FIELDS},
                         dict.fromkeys(COMPOSITION_COUNTER_FIELDS, 0))
        for key in COMPOSITION_FIELDS[len(COMPOSITION_COUNTER_FIELDS):]:
            self.assertIsNone(nothing[key], key)

    def test_summary_reports_the_scorecard_counters_and_their_status(self):
        db = self.scorecard_db()
        summary = self.result('summary', '--since', '2026-09-01', db=db)
        coverage = summary['coverage']
        self.assertEqual((coverage['compositions'], coverage['decisions'], coverage['valid']), (21, 16, 15))
        self.assertEqual({key: coverage[key] for key in COMPOSITION_COUNTER_FIELDS}, dict(
            code_compositions=19, cancelled_compositions=3, edited_compositions=2,
            regular_committed_compositions=12, regular_decisions=14, kspc_compositions=9, kspc_keypresses=49,
            kspc_characters=15, kspc_text_free_compositions=1, candidate_commits=15, raw_return_commits=2))
        self.assertEqual(coverage['unknown_fingerprint_compositions'], 0)
        self.assertEqual(coverage['composition_rate_status'], 'available_within_measurement_fingerprint')
        self.assertEqual((coverage['cancel_rate'], coverage['preedit_edit_rate'], coverage['decisions_per_composition'],
                          coverage['kspc'], coverage['raw_commit_rate']), (3 / 19, 2 / 19, 14 / 12, 49 / 15, 2 / 17))
        self.assertEqual({key: coverage[key] for key in DECISION_FIELDS[:8]}, dict(
            onekey_selected=8, misses=5, learned_misses=1, misses_with_provenance=5, learned_leader=2,
            learned_leader_missed=1, dictionary_leader=10, dictionary_leader_missed=2))
        self.assertEqual((coverage['onekey_rate'], coverage['learned_miss_share'],
                          coverage['learned_leader_miss_rate'], coverage['dictionary_leader_miss_rate']),
                         (8 / 15, 1 / 5, 1 / 2, 2 / 10))
        self.assertEqual((coverage['top1_rate'], coverage['quality_rate_status']),
                         (10 / 15, 'available_within_measurement_fingerprint'))
        groups = {(group['text_kind'], group['presentation']): group for group in summary['groups']}
        chinese = groups[('chinese', 'candidates_requested')]
        self.assertEqual({key: chinese[key] for key in DECISION_FIELDS[:8]} | dict(valid=chinese['valid']), dict(
            onekey_selected=6, misses=5, learned_misses=1, misses_with_provenance=5, learned_leader=1,
            learned_leader_missed=1, dictionary_leader=10, dictionary_leader_missed=2, valid=13))
        self.assertEqual((chinese['onekey_rate'], chinese['learned_miss_share'], chinese['learned_leader_miss_rate'],
                          chinese['dictionary_leader_miss_rate']), (6 / 13, 1 / 5, 1.0, 1 / 5))
        self.assertNotIn('code_compositions', chinese)
        self.assertEqual((groups[('english', 'candidates_requested')]['onekey_rate'],
                          groups[('english', 'candidates_requested')]['learned_leader_miss_rate']), (1.0, 0.0))
        raw = groups[('unknown', 'candidates_requested')]
        self.assertEqual((raw['decisions'], raw['valid'], raw['onekey_rate'], raw['learned_miss_share']),
                         (1, 0, None, None))
        table = self.run_cli('summary', '--since', '2026-09-01', db=db)
        listed = {row['path'] for row in csv.DictReader(io.StringIO(
            self.run_cli('summary', '--since', '2026-09-01', '--format', 'csv', db=db)))}
        for field in (*COMPOSITION_COUNTER_FIELDS, 'cancel_rate', 'preedit_edit_rate', 'decisions_per_composition',
                      'kspc', 'raw_commit_rate', 'composition_rate_status', 'unknown_fingerprint_compositions',
                      'onekey_selected', 'misses', 'learned_misses', 'misses_with_provenance', 'learned_leader',
                      'dictionary_leader_missed', 'onekey_rate', 'learned_miss_share', 'learned_leader_miss_rate',
                      'dictionary_leader_miss_rate'):
            self.assertIn(f'$.coverage.{field}', listed)
            self.assertIn(f'$.coverage.{field} |', table)
        self.assertIn('$.groups[0].onekey_rate |', table)

    def test_summary_composition_rates_need_one_known_fingerprint_among_decisions_and_compositions(self):
        db = self.scorecard_db()
        rate_fields = ('cancel_rate', 'preedit_edit_rate', 'decisions_per_composition', 'kspc', 'raw_commit_rate')
        every = self.result('summary', db=db)['coverage']
        self.assertEqual((every['compositions'], every['code_compositions'], every['unknown_fingerprint_compositions']),
                         (24, 22, 1))
        self.assertEqual((every['composition_rate_status'], every['quality_rate_status']),
                         ('unavailable_across_measurement_fingerprints',) * 2)
        for key in (*rate_fields, 'top1_rate', 'onekey_rate'):
            self.assertIsNone(every[key], key)
        older = self.result('summary', '--since', '2026-08-15', '--until', '2026-08-25', db=db)['coverage']
        self.assertEqual((older['quality_rate_status'], older['top1_rate'], older['onekey_rate']),
                         ('available_within_measurement_fingerprint', 1.0, 1.0))
        self.assertEqual((older['composition_rate_status'], older['code_compositions'],
                          older['unknown_fingerprint_compositions']),
                         ('unavailable_across_measurement_fingerprints', 3, 1))
        for key in rate_fields:
            self.assertIsNone(older[key], key)
        orphan = self.result('summary', '--app', 'app.orphan', db=db)['coverage']
        self.assertEqual((orphan['composition_rate_status'], orphan['quality_rate_status'], orphan['cancel_rate']),
                         ('unavailable_unknown_measurement_fingerprint', 'unavailable_without_measurement_evidence',
                          None))
        self.assertEqual((orphan['code_compositions'], orphan['cancelled_compositions']), (1, 1))
        empty = self.result('summary', '--since', '2026-07-01', '--until', '2026-07-02', db=db)['coverage']
        self.assertEqual(empty['composition_rate_status'], 'unavailable_without_measurement_evidence')
        self.assertEqual(empty['code_compositions'], 0)
        self.assertIsNone(empty['cancel_rate'])

    def test_scorecard_counters_are_the_same_for_a_database_and_its_export(self):
        db = self.scorecard_db()
        exported = Path(self.temp.name) / 'scorecard.json'
        self.run_cli('export', '--output', str(exported), db=db)
        local = self.scorecard_trend()
        with utc():
            imported = self.result('trend', '--days', '28', '--until', '2026-09-08', '--exports-only',
                                   '--input', str(exported), db=db)
        for key in ('series', 'metric_scope'):
            self.assertEqual(imported[key], local[key], key)
        local_summary = self.result('summary', '--since', '2026-09-01', db=db)
        imported_summary = self.result('summary', '--since', '2026-09-01', '--exports-only', '--input', str(exported),
                                       db=db)
        self.assertEqual(imported_summary['coverage'], local_summary['coverage'])
        self.assertEqual(imported_summary['groups'], local_summary['groups'])

    def test_actual_engine_trend_carries_the_scorecard_counters(self):
        trend = self.result('trend', '--days', '7', db=ENGINE_DB)
        self.assert_scorecard_fields(trend)
        week = trend['series']['overall'][-1]['rolling_7d']
        with contextlib.closing(sqlite3.connect(ENGINE_DB.as_uri() + '?mode=ro', uri=True)) as db:
            commits = dict(db.execute('SELECT kind, COUNT(*) FROM commits GROUP BY kind'))
            compositions = db.execute('SELECT COUNT(*) FROM compositions').fetchone()[0]
        self.assertEqual((week['candidate_commits'], week['raw_return_commits']),
                         (commits['candidate'], commits['raw_return']))
        self.assertEqual(trend['metric_scope']['included_compositions'], compositions)
        self.assertEqual(trend['metric_scope']['excluded_compositions'], 0)
        self.assertLessEqual(week['learned_misses'], week['misses_with_provenance'])
        self.assertLessEqual(week['misses_with_provenance'], week['misses'])
        self.assertLessEqual(week['misses'], week['valid'])
        self.assertLessEqual(week['learned_leader'] + week['dictionary_leader'], week['comparable'])
        self.assertLessEqual(week['onekey_selected'], week['valid'])
        self.assertLessEqual(week['regular_committed_compositions'], week['code_compositions'])
        self.assertEqual(week['length_unavailable'], 0)
        for key in ('onekey_selected', 'misses', 'learned_misses', 'dictionary_leader_missed'):
            self.assertEqual(sum(bucket[key] for bucket in week['by_selection_length'].values()), week[key], key)
        summary = self.result('summary', db=ENGINE_DB)['coverage']
        self.assertEqual((summary['candidate_commits'], summary['raw_return_commits']),
                         (commits['candidate'], commits['raw_return']))
        self.assertEqual(summary['composition_rate_status'], 'available_within_measurement_fingerprint')

    def test_actual_engine_revert_counters_match_the_stored_windows(self):
        trend = self.result('trend', '--days', '7', db=ENGINE_DB)
        self.assert_revert_fields(trend)
        week = trend['series']['overall'][-1]['rolling_7d']
        coverage = self.result('summary', db=ENGINE_DB)['coverage']
        windows = '''FROM compositions c, json_each(c.operations_json,'$.postCommitWindows') j
            JOIN commits m ON m.id = json_extract(j.value,'$.commitID') WHERE m.kind = 'candidate' '''
        reverted = '''(json_extract(j.value,'$.leadingUndo') >= 1 OR (m.character_count > 0
            AND json_extract(j.value,'$.leadingDeletions') >= m.character_count))'''
        cases = {
            'backspaces': ("json_extract(j.value,'$.deletions') = 2 AND json_extract(j.value,'$.leadingDeletions') = 2",
                           1),
            'undo': ("json_extract(j.value,'$.undo') = 1 AND json_extract(j.value,'$.leadingUndo') = 1", 1),
            'undo_after_paste': ("json_extract(j.value,'$.undo') = 1 AND json_extract(j.value,'$.leadingUndo') = 0 "
                                 "AND json_extract(j.value,'$.paste') = 1", 0),
            'backspace_after_digit': ("json_extract(j.value,'$.deletions') = 1 AND "
                                      "json_extract(j.value,'$.leadingDeletions') = 0 "
                                      "AND json_extract(j.value,'$.directText') = 1", 0),
        }
        with contextlib.closing(sqlite3.connect(ENGINE_DB.as_uri() + '?mode=ro', uri=True)) as db:
            observed, distinct, taken_back = db.execute(
                f'SELECT COUNT(*), COUNT(DISTINCT m.id), COALESCE(SUM({reverted}), 0) {windows}').fetchone()
            owners = {name: [row[0] for row in db.execute(f'SELECT m.composition_id {windows} AND {condition}')]
                      for name, (condition, _) in cases.items()}
        self.assertEqual(observed, distinct)
        self.assertGreater(taken_back, 0)
        self.assertLess(taken_back, observed)
        for metric in (week, coverage):
            self.assertEqual((metric['commits_with_window'], metric['reverted_commits']), (observed, taken_back))
            self.assertEqual(metric['revert_rate'], taken_back / observed)
        low, high = self.quality.wilson(taken_back, observed)
        self.assertEqual((week['revert_wilson_low'], week['revert_wilson_high']), (low, high))
        counts = self.revert_counts(ENGINE_DB)
        for name, (_, expected) in cases.items():
            self.assertGreater(len(owners[name]), 0, name)
            for owner in owners[name]:
                self.assertEqual(counts[owner], (1, expected), f'{name} {owner}')

    def revert_db(self):
        db = Path(self.temp.name) / 'revert.sqlite3'
        if not db.exists():
            revert_fixture(db)
        return db

    def revert_trend(self, *args, db=None):
        with utc():
            return self.result('trend', '--days', '28', '--until', '2026-09-08', *args, db=db or self.revert_db())

    def assert_revert(self, metric, window_commits, reverted, interval=None):
        """The counters, the rate over them and its Wilson interval (worked out by hand), null without a
        denominator."""
        self.assertEqual((metric['commits_with_window'], metric['reverted_commits']), (window_commits, reverted))
        if interval is None:
            self.assertEqual((metric['revert_rate'], metric['revert_wilson_low'], metric['revert_wilson_high']),
                             (None, None, None))
            return
        self.assertEqual(metric['revert_rate'], reverted / window_commits)
        self.assertAlmostEqual(metric['revert_wilson_low'], interval[0], places=4)
        self.assertAlmostEqual(metric['revert_wilson_high'], interval[1], places=4)

    def assert_revert_fields(self, trend):
        """The counters, the rate and its interval are on every point of every series and in no bucket. The rate is
        null exactly when the status is not available or no commit was observed."""
        for name, series in trend['series'].items():
            for point in series:
                for window_name in ('daily', 'rolling_7d', 'rolling_28d'):
                    metric = point[window_name]
                    label = f'{name} {point["date"]} {window_name}'
                    for key in REVERT_FIELDS:
                        self.assertIn(key, metric, label)
                        for bucket in metric['by_selection_length'].values():
                            self.assertNotIn(key, bucket, f'{label} {key}')
                    for key in REVERT_COUNTER_FIELDS:
                        self.assertIsInstance(metric[key], int, f'{label} {key}')
                    self.assertLessEqual(metric['reverted_commits'], metric['commits_with_window'], label)
                    if (metric['quality_rate_status'] != 'available_within_measurement_fingerprint'
                            or not metric['commits_with_window']):
                        self.assertEqual((metric['revert_rate'], metric['revert_wilson_low'],
                                          metric['revert_wilson_high']), (None, None, None), label)
                    else:
                        self.assertEqual(metric['revert_rate'],
                                         metric['reverted_commits'] / metric['commits_with_window'], label)
                        self.assertLessEqual(metric['revert_wilson_low'], metric['revert_rate'], label)
                        self.assertLessEqual(metric['revert_rate'], metric['revert_wilson_high'], label)

    def assert_radj(self, metric, kept, observed, reverted):
        self.assertEqual(metric['top1_reverted'], reverted)
        self.assertEqual((metric['top1_kept'], metric['known_rank_with_window']), (kept, observed))
        self.assertEqual(metric['radj_rate'], kept / observed if observed else None)
        self.assertEqual((metric['radj_wilson_low'], metric['radj_wilson_high']), self.quality.wilson(kept, observed))

    def test_kept_first_choices_count_decisions_with_observed_commits(self):
        series = self.revert_trend()['series']
        month = series['overall'][-1]['rolling_28d']
        self.assertEqual((month['top1_selected'], month['known_rank']), (16, 24))
        self.assert_radj(month, 4, 23, 11)
        self.assert_radj(series['chinese'][-1]['rolling_28d'], 3, 21, 10)
        self.assert_radj(series['english'][-1]['rolling_7d'], 1, 2, 1)
        self.assert_radj(series['overall'][-2]['daily'], 4, 18, 9)
        self.assert_radj(series['overall'][-1]['daily'], 0, 0, 0)
        self.assert_radj(self.revert_trend('--app', 'app.nowindow')['series']['overall'][-1]['rolling_28d'], 0, 0, 0)
        summary = self.result('summary', '--since', '2026-08-18', '--until', '2026-09-08', db=self.revert_db())
        self.assert_radj(summary['coverage'], 4, 23, 11)
        self.assert_radj(next(g for g in summary['groups'] if g['text_kind'] == 'chinese'), 3, 21, 10)
        for metric in (month, summary['coverage']):
            buckets = metric['by_selection_length']
            self.assert_radj(buckets['1'], 0, 1, 1)
            self.assert_radj(buckets['2'], 2, 19, 9)
            self.assert_radj(buckets['3+'], 1, 1, 0)
            two = buckets['2']
            self.assertEqual(two['top1_rate'], 12 / 20)
            self.assertEqual((two['top1_wilson_low'], two['top1_wilson_high']), self.quality.wilson(12, 20))
        pooled = self.result('summary', db=self.revert_db())['coverage']
        for metric in (pooled, pooled['by_selection_length']['1']):
            self.assertIsNone(metric['radj_rate'])
            self.assertIsNone(metric['radj_wilson_low'])
            self.assertIsNone(metric['radj_wilson_high'])

    def test_revert_counters_by_hand(self):
        trend = self.revert_trend()
        scope = trend['metric_scope']
        self.assertEqual((scope['included_compositions'], scope['excluded_compositions'],
                          scope['excluded_unknown_compositions']), (25, 1, 0))
        series = {name: points[-1] for name, points in trend['series'].items()}
        month = series['overall']['rolling_28d']
        self.assert_revert(month, 22, 10, (0.2692, 0.6534))
        self.assert_revert(series['overall']['rolling_7d'], 19, 9, (0.2733, 0.6829))
        self.assertEqual((month['candidate_commits'], month['raw_return_commits']), (23, 1))
        self.assertEqual(series['overall']['rolling_7d']['candidate_commits'], 20)
        days = {point['date']: point['daily'] for point in trend['series']['overall']}
        self.assert_revert(days['2026-09-06'], 17, 8, (0.2617, 0.6904))
        self.assert_revert(days['2026-09-05'], 2, 1, (0.0945, 0.9055))
        self.assert_revert(days['2026-08-20'], 3, 1, (0.0615, 0.7923))
        for empty in ('2026-09-07', '2026-09-04', '2026-08-15'):
            self.assert_revert(days[empty], 0, 0)
        self.assert_revert(series['chinese']['rolling_28d'], 20, 9, (0.2582, 0.6579))
        self.assert_revert(series['chinese']['rolling_7d'], 17, 8, (0.2617, 0.6904))
        self.assert_revert(series['english']['rolling_28d'], 2, 1, (0.0945, 0.9055))
        self.assert_revert(series['unknown']['rolling_28d'], 0, 0)
        self.assertEqual(series['unknown']['rolling_28d']['raw_return_commits'], 1)
        self.assert_revert(series['emoji']['rolling_28d'], 0, 0)
        self.assert_revert_fields(trend)

    def revert_counts(self, db):
        """(commits_with_window, reverted_commits) of every composition, from the cohort the counters sum."""
        args = self.quality.parser().parse_args(['summary', '--db', str(db)])
        with contextlib.closing(self.quality.connect(db)) as connection:
            sql, parameters = self.quality.ctes(args)
            return {row['id']: (row['commits_with_window'], row['reverted_commits']) for row in self.quality.rows(
                connection, sql + 'SELECT id, commits_with_window, reverted_commits FROM scored_compositions',
                parameters)}

    def test_revert_counts_per_composition(self):
        self.assertEqual(self.revert_counts(self.revert_db()), REVERT_COMMITS)

    def test_revert_fields_are_listed_in_every_format(self):
        db = self.revert_db()
        with utc():
            table = self.run_cli('trend', '--days', '28', '--until', '2026-09-08', db=db)
            csv_output = self.run_cli('trend', '--days', '28', '--until', '2026-09-08', '--format', 'csv', db=db)
        listed = ' '.join(row['path'] for row in csv.DictReader(io.StringIO(csv_output)))
        for field in REVERT_FIELDS:
            self.assertIn(f'overall[27].rolling_28d.{field}', listed)
            self.assertIn(f'.series.overall[27].rolling_28d.{field} |', table)
            self.assertIn(f'.series.chinese[27].daily.{field} |', table)
            self.assertNotIn(f'by_selection_length.1.{field}', table)
        self.assertIn('.series.overall[0].daily.revert_rate | N/A', table)

    def test_revert_rate_under_a_kind_filter_a_zero_denominator_and_another_rule(self):
        chinese = self.revert_trend('--kind', 'chinese')
        self.assert_revert_fields(chinese)
        for name in ('overall', 'chinese'):
            self.assert_revert(chinese['series'][name][-1]['rolling_28d'], 20, 9, (0.2582, 0.6579))
        self.assert_revert(chinese['series']['english'][-1]['rolling_28d'], 0, 0)
        self.assertIsNone(chinese['series']['overall'][-1]['rolling_28d']['raw_commit_rate'])
        english = self.revert_trend('--kind', 'english')
        self.assert_revert_fields(english)
        self.assert_revert(english['series']['overall'][-1]['rolling_28d'], 2, 1, (0.0945, 0.9055))
        quiet = self.revert_trend('--app', 'app.nowindow')
        self.assert_revert_fields(quiet)
        point = quiet['series']['overall'][-1]['rolling_28d']
        self.assert_revert(point, 0, 0)
        self.assertEqual((point['candidate_commits'], point['quality_rate_status']),
                         (1, 'available_within_measurement_fingerprint'))
        with utc():
            old = self.result('trend', '--days', '28', '--until', '2026-08-20', db=self.revert_db())
        self.assert_revert(old['series']['overall'][-1]['rolling_28d'], 1, 1, (0.2065, 1.0))

    def test_summary_reports_the_revert_counters_of_the_trend_window(self):
        db = self.revert_db()
        month = self.revert_trend()['series']['overall'][-1]['rolling_28d']
        for options in (('--since', '2026-08-18', '--until', '2026-09-08'), ('--since', '2026-08-18')):
            coverage = self.result('summary', *options, db=db)['coverage']
            self.assertEqual(coverage['composition_rate_status'], 'available_within_measurement_fingerprint')
            self.assertEqual((coverage['commits_with_window'], coverage['reverted_commits'], coverage['revert_rate']),
                             (22, 10, 10 / 22))
            for key in (*REVERT_COUNTER_FIELDS, 'revert_rate', 'candidate_commits', 'raw_return_commits'):
                self.assertEqual(coverage[key], month[key], key)
            self.assertEqual(coverage['commit_windows'], 24)
        every = self.result('summary', db=db)['coverage']
        self.assertEqual(every['composition_rate_status'], 'unavailable_across_measurement_fingerprints')
        self.assertEqual((every['commits_with_window'], every['reverted_commits'], every['revert_rate']),
                         (23, 11, None))
        older = self.result('summary', '--until', '2026-08-18', db=db)['coverage']
        self.assertEqual((older['composition_rate_status'], older['commits_with_window'], older['reverted_commits'],
                          older['revert_rate']), ('available_within_measurement_fingerprint', 1, 1, 1.0))
        quiet = self.result('summary', '--app', 'app.nowindow', db=db)['coverage']
        self.assertEqual((quiet['candidate_commits'], quiet['commits_with_window'], quiet['reverted_commits'],
                          quiet['revert_rate']), (1, 0, 0, None))
        base = self.result()['coverage']
        self.assertEqual((base['commits_with_window'], base['reverted_commits'], base['revert_rate']), (4, 2, 0.5))
        table = self.run_cli('summary', '--since', '2026-08-18', db=db)
        listed = {row['path'] for row in csv.DictReader(io.StringIO(
            self.run_cli('summary', '--since', '2026-08-18', '--format', 'csv', db=db)))}
        for field in (*REVERT_COUNTER_FIELDS, 'revert_rate'):
            self.assertIn(f'$.coverage.{field}', listed)
            self.assertIn(f'$.coverage.{field} |', table)

    def test_revert_counters_are_the_same_for_a_database_its_exports_and_two_devices(self):
        db = self.revert_db()
        exported = Path(self.temp.name) / 'revert-a.json'
        self.run_cli('export', '--output', str(exported), db=db)
        local = self.revert_trend()
        options = ('trend', '--days', '28', '--until', '2026-09-08')
        with utc():
            exports_only = self.result(*options, '--exports-only', '--input', str(exported), db=db)
            with_database = self.result(*options, '--input', str(exported), db=db)
        for imported in (exports_only, with_database):
            for key in ('series', 'metric_scope'):
                self.assertEqual(imported[key], local[key], key)
        month = exports_only['series']['overall'][-1]['rolling_28d']
        self.assert_revert(month, 22, 10, (0.2692, 0.6534))
        self.assert_radj(month, 4, 23, 11)
        document = json.loads(exported.read_text())
        document['source_id'] = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
        other = Path(self.temp.name) / 'revert-b.json'
        other.write_text(json.dumps(document))
        both = ('--exports-only', '--input', str(exported), '--input', str(other))
        with utc():
            union = self.result(*options, *both, db=db)
            isolated = self.result(*options, *both, '--source', document['source_id'], db=db)
        self.assert_revert(union['series']['overall'][-1]['rolling_28d'], 44, 20, (0.3171, 0.5993))
        self.assertEqual(union['by_source'][document['source_id']]['series'], local['series'])
        self.assertEqual(isolated['series'], local['series'])
        window = ('--since', '2026-08-18', '--until', '2026-09-08')
        local_summary = self.result('summary', *window, db=db)['coverage']
        imported_summary = self.result('summary', *window, '--exports-only', '--input', str(exported), db=db)
        self.assert_radj(imported_summary['coverage'], 4, 23, 11)
        self.assertEqual(imported_summary['coverage']['by_selection_length'], local_summary['by_selection_length'])
        for key in (*REVERT_COUNTER_FIELDS, 'revert_rate'):
            self.assertEqual(imported_summary['coverage'][key], local_summary[key], key)
        both_summary = self.result('summary', *window, *both, db=db)['coverage']
        self.assertEqual((both_summary['commits_with_window'], both_summary['reverted_commits'],
                          both_summary['revert_rate']), (44, 20, 20 / 44))

    def test_recording_window_orders_instants_across_offsets(self):
        start = '2026-09-07T00:00:00+08:00'
        end = '2026-09-06T16:00:00.000001Z'
        summary = self.result('summary', '--since', start, '--until', end)
        self.assertEqual(summary['coverage']['compositions'], 21)

    def test_recording_window_rejects_equal_and_reversed_instants(self):
        for start in ('2026-09-07T00:00:00+08:00', '2026-09-07T00:00:00.000001+08:00'):
            with self.subTest(start=start):
                error = self.run_cli('summary', '--since', start, '--until', STAMP, success=False)
                self.assertIn('--since must be earlier than the exclusive --until boundary.', error)

    def test_recording_window_run_gap_and_cumulative_counters(self):
        path = Path(self.temp.name) / 'runs.sqlite3'
        with contextlib.closing(empty_db(path)) as db:
            for start, end, drops in [(5, 6, 10), (6, 7, 1), (8, 9, 2), (9, 10, 20)]:
                insert(db, 'recording_runs', id=str(start), started_at=f'2026-09-{start:02}T16:00:00.000Z',
                       ended_at=f'2026-09-{end:02}T16:00:00.000Z', status='closed', error_code=5,
                       engine_version='1', build_metadata_json='{}', metric_rule_version=1,
                       stats_json=json.dumps(dict(droppedBusy=drops, errors=1)))
            db.commit()
        with utc8():
            args = ('--since', '2026-09-07', '--until', '2026-09-10')
            summary = self.result('summary', *args, '--app', 'absent', db=path)
            trend = self.result('trend', '--days', '3', '--until', '2026-09-10', db=path)
            gap = self.result('summary', '--since', '2026-09-08', '--until', '2026-09-09', db=path)
            partial = self.result('summary', '--since', '2026-09-07T00:00:00.000001+08:00',
                                  '--until', '2026-09-09T23:59:59.999999+08:00', db=path)
            since = self.result('summary', '--since', '2026-09-07', db=path)
            until = self.result('summary', '--until', '2026-09-10', db=path)
        window = summary['recording_window']
        self.assertEqual(trend['recording_window'], window)
        self.assertEqual(window['days_with_run'], ['2026-09-07', '2026-09-09'])
        self.assertEqual(window['days_without_run'], ['2026-09-08'])
        self.assertEqual(window['days_unknown'], [])
        self.assertEqual([run['counters']['droppedBusy'] for run in window['runs']], [1, 2])
        self.assertEqual([run['error_code'] for run in window['runs']], [5, 5])
        self.assertEqual(window['contained_totals']['droppedBusy'], 3)
        self.assertEqual(window['contained_totals']['errors'], 2)
        self.assertEqual(summary['recording_runs']['totals']['droppedBusy'], 33)
        self.assertEqual(gap['recording_window']['runs'], [])
        self.assertEqual(gap['recording_window']['days_without_run'], ['2026-09-08'])
        self.assertEqual(partial['recording_window']['contained_totals']['errors'], 0)
        self.assertEqual(partial['recording_window']['boundary_totals']['errors'], 2)
        self.assertEqual(partial['recording_window']['days_with_run'], window['days_with_run'])
        for result, drops in [(since, 23), (until, 13)]:
            self.assertEqual(result['recording_window']['contained_totals']['droppedBusy'], drops)
            self.assertIsNone(result['recording_window']['days_without_run'])

    def test_open_run_coverage_stops_at_last_evidence(self):
        with contextlib.closing(sqlite3.connect(self.db)) as db:
            db.execute("UPDATE recording_runs SET status='running'")
            db.execute("UPDATE compositions SET ended_at='2026-09-07T16:00:00.000Z' WHERE id='a'")
            db.execute("UPDATE effectiveness_events SET occurred_at='2026-09-08T16:00:00.000Z'")
            db.commit()
        with utc8():
            args = ('--until', '2026-09-11', '--kind', 'number')
            window = self.result('summary', '--since', '2026-09-06', *args)['recording_window']
            stale = self.result('summary', '--since', '2026-09-10', *args)['recording_window']
            self.assertEqual(self.result('trend', '--days', '5', *args)['recording_window'], window)
        self.assertEqual(window['days_without_run'], ['2026-09-06'])
        self.assertEqual(window['days_with_run'], ['2026-09-07', '2026-09-08', '2026-09-09'])
        self.assertEqual(window['days_unknown'], ['2026-09-10'])
        self.assertEqual(window['contained_totals']['droppedQueue'], 0)
        self.assertEqual(window['open_totals']['droppedQueue'], 3)
        self.assertEqual(stale['runs'], [])
        self.assertEqual(stale['unconfirmed_open_runs'], 1)
        self.assertEqual(stale['days_unknown'], ['2026-09-10'])
        self.assertEqual(stale['days_without_run'], [])

    def test_summary_exact_denominators_and_ranks(self):
        result = self.result()
        self.assertEqual(result['coverage']['compositions'], 21)
        self.assertEqual(result['coverage']['commits'], 16)
        self.assertEqual(result['coverage']['decisions'], 20)
        group = next(g for g in result['groups'] if g['ranking_fingerprint']=='ranking-A'
                     and g['measurement_fingerprint']=='measurement-A'
                     and g['text_kind']=='chinese' and g['presentation']=='candidates_requested')
        expected = dict(decisions=17, committed=12, unknown=1, reverted=1, edited=1, cancelled=1,
                        interrupted=1, regular_not_issued=1, valid=10, known_rank=9, unknown_rank=1,
                        comparable=7, first_page_unavailable=2, top1_selected=1, top3_selected=1,
                        top1_matches=1,
                        truncated=1, dropped_page_count=2)
        for key, value in expected.items():
            self.assertEqual(group[key], value, key)
        self.assertAlmostEqual(group['top1_rate'], 1/9)
        self.assertAlmostEqual(group['top3_rate'], 1/9)
        self.assertAlmostEqual(group['top1_match_rate'], 1/7)
        self.assertEqual(group['mean_display_rank'], 33/9)
        ranks = [r for r in result['rank_counts'] if r['ranking_fingerprint']=='ranking-A'
                 and r['measurement_fingerprint']=='measurement-A'
                 and r['text_kind']=='chinese' and r['presentation']=='candidates_requested']
        self.assertEqual([(r['display_rank'],r['count']) for r in ranks], [(1,1),(4,8)])
        hidden = next(g for g in result['groups'] if g['presentation']=='not_shown')
        self.assertEqual(hidden['regular_issued'], 1)
        self.assertEqual(hidden['valid'], 0)
        self.assertIsNone(hidden['top1_rate'])
        self.assertIsNone(hidden['top3_rate'])
        self.assertEqual(result['recording_runs']['scope'], 'whole_db_lifetime_unfiltered')
        self.assertEqual(result['recording_runs']['totals']['droppedQueue'], 3)
        effectiveness = result['learning_effectiveness']
        self.assertEqual(effectiveness['scope'], 'content_free_events_separate_from_candidate_accuracy')
        self.assertEqual(effectiveness['voice']['finalized'], 4)
        self.assertEqual(effectiveness['voice']['corrections_detected'], 2)
        self.assertEqual(effectiveness['voice']['corrections_learned'], 1)
        self.assertEqual(effectiveness['voice']['corrections_rejected'], 1)
        self.assertEqual(effectiveness['voice']['rejection_reasons'],
                         [{'reason': 'immediate_undo', 'count': 1}])
        self.assertEqual(effectiveness['voice']['correction_detection_rate'], 0.5)
        self.assertEqual(effectiveness['voice']['correction_learning_rate'], 0.5)
        self.assertEqual(effectiveness['voice']['alias_reuse_rate'], 0.5)
        self.assertEqual(effectiveness['canonical_lexicon']['reuse_rate'], 2 / 3)
        self.assertEqual(effectiveness['candidate_learning'], dict(forgotten=3, deleted=2, restored=1))
        filtered = self.result('summary', '--kind', 'english')['learning_effectiveness']
        self.assertEqual(filtered['status'], 'unavailable_for_candidate_filters')
        self.assertIsNone(filtered['voice']['correction_detection_rate'])
        self.assertEqual(filtered['candidate_learning'], dict(forgotten=3, deleted=2, restored=1))

    def test_top3_uses_the_known_rank_denominator_and_includes_ranks_two_and_three(self):
        with sqlite3.connect(self.db) as db:
            for cid, rank in [('a', 2), ('b', 3)]:
                snapshot = json.loads(db.execute(
                    "SELECT snapshot_json FROM candidate_decisions WHERE composition_id=?", (cid,)
                ).fetchone()[0])
                snapshot['page'] = 0
                snapshot['highlightedDisplayIndex'] = rank - 1
                snapshot['candidates'] = [
                    dict(text='使' if display_rank == rank else f'候{display_rank}',
                         displayIndex=display_rank - 1, displayRank=display_rank,
                         nativeIndex=display_rank - 1, nativeRank=display_rank)
                    for display_rank in range(1, rank + 1)
                ]
                db.execute("""UPDATE candidate_decisions SET selected_display_index=?,
                    snapshot_json=?,first_page_json=? WHERE composition_id=?""",
                    (rank - 1, json.dumps(snapshot, ensure_ascii=False),
                     json.dumps(snapshot, ensure_ascii=False), cid))
        result = self.result()
        group = next(g for g in result['groups'] if g['ranking_fingerprint']=='ranking-A'
                     and g['measurement_fingerprint']=='measurement-A'
                     and g['text_kind']=='chinese' and g['presentation']=='candidates_requested')
        self.assertEqual(group['known_rank'], 9)
        self.assertEqual(group['top1_selected'], 1)
        self.assertEqual(group['top3_selected'], 3)
        self.assertAlmostEqual(group['top1_rate'], 1/9)
        self.assertAlmostEqual(group['top3_rate'], 3/9)
        with utc8():
            trend = self.result('trend', '--days', '7', '--until', '2026-09-08')
        daily = trend['series']['overall'][-1]['daily']
        self.assertEqual(daily['top3_selected'], result['coverage']['top3_selected'])
        self.assertAlmostEqual(daily['top3_rate'], result['coverage']['top3_rate'])

    def test_trend_is_calendar_continuous_rolls_counts_and_marks_versions(self):
        previous = os.environ.get('TZ')
        chart = Path(self.temp.name) / 'trend.svg'
        try:
            os.environ['TZ']='Asia/Taipei'; time.tzset()
            result = self.result('trend', '--days', '7', '--until', '2026-09-08', '--chart', str(chart))
        finally:
            if previous is None: os.environ.pop('TZ',None)
            else: os.environ['TZ']=previous
            time.tzset()
        self.assertEqual(result['window']['days'], 7)
        self.assertEqual(result['window']['first_day'], '2026-09-01')
        self.assertEqual(result['window']['last_day'], '2026-09-07')
        overall = result['series']['overall']
        self.assertEqual([point['date'] for point in overall], [
            '2026-09-01','2026-09-02','2026-09-03','2026-09-04',
            '2026-09-05','2026-09-06','2026-09-07'])
        self.assertTrue(all(point['daily']['decisions'] == 0 for point in overall[:-1]))
        self.assertEqual(overall[-1]['daily']['decisions'], 20)
        self.assertEqual(overall[-1]['rolling_7d']['decisions'], 20)
        self.assertEqual(overall[-1]['rolling_28d']['decisions'], 20)
        self.assertEqual({marker['app_version'] for marker in result['version_markers']}, {'1.0','1.1'})
        self.assertEqual(result['attribution'], 'version_markers_only_not_statistical_partitions')
        self.assertTrue(chart.is_file())
        chart_text = chart.read_text()
        self.assertIn('<svg', chart_text)
        self.assertIn('Top1', chart_text)
        self.assertIn('Top3', chart_text)

    def test_trend_uses_latest_measurement_and_reports_exclusions(self):
        with sqlite3.connect(self.db) as db:
            db.execute("UPDATE config_revisions SET measurement_fingerprint='measurement-B' WHERE id='rev2'")
        with utc8():
            result = self.result('trend', '--days', '7', '--until', '2026-09-08')
        daily = result['series']['overall'][-1]['daily']
        self.assertIsNotNone(daily['top1_rate'])
        self.assertEqual(daily['quality_rate_status'], 'available_within_measurement_fingerprint')
        self.assertEqual(result['metric_scope']['rule_fingerprint'], 'measurement-A')
        self.assertEqual(result['metric_scope']['excluded_decisions'], 1)

    def test_issues_grouping_and_inspect_ids(self):
        result = self.result('ranking-issues')
        self.assertEqual(len(result['issues']), 1)
        issue = result['issues'][0]
        self.assertEqual(issue['occurrences'], 3)
        self.assertEqual(issue['mean_display_rank'], 4)
        self.assertEqual(issue['mean_native_rank'], 5)
        self.assertEqual(issue['page_turns'], 3)
        self.assertEqual(issue['candidate_moves'], 6)
        self.assertEqual(issue['composition_ids'], ['a','b','c'])
        self.assertEqual(issue['first_page_top1'], '是')
        self.assertEqual(len(self.result('ranking-issues','--min-count','1')['issues']), 6)
        self.assertEqual(len(self.result('ranking-issues','--min-count','1','--limit','2')['issues']), 2)
        for cid in issue['composition_ids']:
            data = self.result('inspect', cid)
            self.assertEqual(data['composition']['id'],cid)
            self.assertEqual(data['decisions'][0]['snapshot']['candidates'][0]['text'], '使')
            self.assertIsNone(data['decisions'][0]['snapshot']['candidates'][0].get('source'))

    def test_filters_and_parameter_binding(self):
        filtered = self.result('summary', '--app', "app'quoted", '--config','fingerprint-A','--kind','emoji')
        self.assertEqual(filtered['coverage']['compositions'], 1)
        self.assertEqual(filtered['coverage']['decisions'], 1)
        self.assertEqual(filtered['groups'][0]['text_kind'], 'emoji')
        self.assertEqual(filtered['recording_runs']['totals']['droppedQueue'], 3)
        self.assertEqual(self.result('summary','--app', "x' OR 1=1 --")['coverage']['compositions'], 0)
        self.assertEqual(self.result('summary','--config','fingerprint')['coverage']['compositions'], 0)
        self.assertEqual(self.result('summary','--ranking-config','ranking-A')['coverage']['compositions'], 19)
        self.assertEqual(self.result('summary','--ranking-config','ranking')['coverage']['compositions'], 0)
        self.assertEqual(self.result('summary','--config','fingerprint-B')['coverage']['compositions'], 1)
        self.assertEqual(self.result('summary','--ranking-config','ranking-B')['coverage']['compositions'], 1)
        self.assertEqual(self.result('summary','--since',STAMP)['coverage']['compositions'],21)
        self.assertEqual(self.result('summary','--until',STAMP)['coverage']['compositions'],0)
        self.assertEqual(self.result('summary','--since','2026-09-06T16:00:00.000001Z')['coverage']['compositions'],0)
        self.assertEqual(self.result('summary','--until','2026-09-06T16:00:00.000001Z')['coverage']['compositions'],21)
        self.assertEqual(self.result('summary','--since','2026-09-06T15:59:59.999999Z')['coverage']['compositions'],21)
        self.assertEqual(self.result('summary','--until','2026-09-06T15:59:59.999999Z')['coverage']['compositions'],0)
        self.assertEqual(self.result('summary','--since','2026-09-07T00:00:00+08:00')['coverage']['compositions'],21)
        self.assertIn('does not match',self.run_cli('inspect','a','--kind','emoji',success=False))

    def test_layered_identity_grouping_coverage_and_inspect(self):
        result = self.result()
        groups = [g for g in result['groups'] if g['ranking_fingerprint']=='ranking-A'
                  and g['measurement_fingerprint']=='measurement-A'
                  and g['text_kind']=='chinese' and g['presentation']=='candidates_requested']
        self.assertEqual(len(groups), 1)
        self.assertEqual(groups[0]['decisions'], 17)
        coverage = result['identity_coverage']
        self.assertEqual(coverage['cohort'], 'filtered_decisions')
        self.assertEqual(coverage['ranking']['known'], 20)
        self.assertEqual(coverage['ranking']['unknown'], 0)
        self.assertEqual(coverage['ranking']['distinct'], 2)
        self.assertEqual(coverage['build']['distinct'], 3)
        self.assertEqual(coverage['build']['identities'], [
            {'identity': 'build-A', 'count': 18},
            {'identity': 'build-B', 'count': 1},
            {'identity': 'build-C', 'count': 1},
        ])
        inspected = self.result('inspect', 'a')
        revision = inspected['configurations'][0]
        self.assertEqual(revision['ranking_fingerprint'], 'ranking-A')
        self.assertEqual(revision['settings_fingerprint'], 'settings-A')
        self.assertEqual(revision['measurement_fingerprint'], 'measurement-A')
        self.assertEqual(revision['build_identity'], 'build-A')
        self.assertEqual(revision['fingerprint'], 'fingerprint-A')
        self.assertEqual(revision['applied_config'], {'revision': 'rev1'})
        self.assertEqual(revision['build_metadata'], {
            'sourceRevision': 'build-A', 'appVersion': '1.0', 'appBuild': '1', 'raw': 'rev1'})
        self.assertEqual(revision['engine_version'], '1.17.0')
        self.assertEqual(revision['metric_rule_version'], 1)
        self.assertEqual(inspected['identity_coverage']['cohort'], 'returned_configuration_revisions')

    def test_unknown_identity_is_separate_and_inspect_preserves_null(self):
        with sqlite3.connect(self.db) as db:
            db.execute("UPDATE config_revisions SET ranking_fingerprint=NULL, settings_fingerprint=NULL, "
                       "measurement_fingerprint=NULL, build_identity=NULL WHERE id='rev3'")
        result = self.result()
        unknown = next(g for g in result['groups'] if g['ranking_fingerprint']=='unknown')
        self.assertEqual(unknown['measurement_fingerprint'], 'unknown')
        self.assertEqual(unknown['decisions'], 1)
        self.assertIsNone(unknown['top1_rate'])
        self.assertIsNone(unknown['top3_rate'])
        self.assertEqual(unknown['quality_rate_status'], 'unavailable_unknown_measurement_fingerprint')
        self.assertEqual(result['coverage']['quality_rate_status'],
                         'unavailable_across_measurement_fingerprints')
        self.assertEqual(result['identity_coverage']['ranking']['unknown'], 1)
        inspected = self.result('inspect', 'r')
        self.assertIsNone(inspected['configurations'][0]['ranking_fingerprint'])
        self.assertIsNone(inspected['configurations'][0]['build_identity'])

    def test_measurement_cohorts_never_publish_a_pooled_quality_rate(self):
        with sqlite3.connect(self.db) as db:
            db.execute("UPDATE config_revisions SET measurement_fingerprint='measurement-B', "
                       "metric_rule_version=2 WHERE id='rev2'")
        result = self.result()
        self.assertIsNone(result['coverage']['top1_rate'])
        self.assertIsNone(result['coverage']['top3_rate'])
        self.assertIsNone(result['coverage']['top1_match_rate'])
        self.assertEqual(result['coverage']['quality_rate_status'], 'unavailable_across_measurement_fingerprints')
        groups = [g for g in result['groups'] if g['ranking_fingerprint']=='ranking-A'
                  and g['text_kind']=='chinese' and g['presentation']=='candidates_requested']
        self.assertEqual({g['measurement_fingerprint'] for g in groups}, {'measurement-A','measurement-B'})
        self.assertTrue(all(g['quality_rate_status']=='available_within_measurement_fingerprint' for g in groups))
        issues = self.result('ranking-issues', '--min-count', '1')['issues']
        relevant = [i for i in issues if i['ranking_fingerprint']=='ranking-A' and i['caret']==3
                    and i['preceding_context']=='' and i['matches_custom_phrase']==0
                    and i['text_kind']=='chinese' and i['selected_prefix_valid']==1]
        self.assertEqual(sorted((i['measurement_fingerprint'], i['occurrences']) for i in relevant),
                         [('measurement-A', 2), ('measurement-B', 1)])

    def test_every_command_reports_identity_coverage_for_its_cohort(self):
        for command, args in [('summary', ()), ('ranking-issues', ('--min-count','1')),
                              ('inspect', ('a',)), ('timing', ())]:
            result = self.result(command, *args)
            coverage = result['identity_coverage']
            self.assertIn('cohort', coverage)
            for layer in ('ranking','settings','measurement','build'):
                self.assertEqual(set(coverage[layer]), {'known','unknown','distinct','identities'})
                self.assertEqual(coverage[layer]['known'] + coverage[layer]['unknown'],
                                 sum(item['count'] for item in coverage[layer]['identities']))

    def test_local_calendar_date_and_invalid_arguments(self):
        previous = os.environ.get('TZ')
        try:
            os.environ['TZ']='Asia/Taipei'; time.tzset()
            self.assertEqual(self.quality.timestamp('2026-09-07'),'2026-09-06T16:00:00.000Z')
        finally:
            if previous is None: os.environ.pop('TZ',None)
            else: os.environ['TZ']=previous
            time.tzset()
        for args in [('summary','--since','nonsense'),('summary','--since','2026-09-07T12:00:00'),
                     ('summary','--since',STAMP,'--until',STAMP),('ranking-issues','--min-count','0')]:
            self.run_cli(*args,success=False)

    def test_formats_are_lossless_and_readable(self):
        for args in [('summary',),('ranking-issues','--min-count','1'),('inspect','n')]:
            table = self.run_cli(*args)
            self.assertTrue(table.strip())
            exported = list(csv.DictReader(io.StringIO(self.run_cli(*args,'--format','csv'))))
            self.assertTrue(exported)
            self.assertEqual(set(exported[0]), {'path','value'})
        self.assertIn('😀',self.run_cli('inspect','n'))
        self.assertIn('N/A',self.run_cli('summary','--kind','unknown'))
        self.assertIn('ranking-A',self.run_cli('summary'))

    def test_empty_missing_schema_and_readonly(self):
        empty = Path(self.temp.name)/'empty.sqlite3'; empty_db(empty).close()
        result = self.result(db=empty)
        self.assertEqual(result['coverage']['valid'],0)
        self.assertIsNone(result['coverage']['top1_rate'])
        self.assertIsNone(result['coverage']['top3_rate'])
        self.assertEqual(result['groups'],[])
        missing=Path(self.temp.name)/'missing.sqlite3'
        self.assertIn('does not exist',self.run_cli('summary',db=missing,success=False))
        self.assertFalse(missing.exists())
        before=hashlib.sha256(self.db.read_bytes()).hexdigest()
        with contextlib.closing(self.quality.connect(self.db)) as connection:
            with self.assertRaises(sqlite3.OperationalError):
                connection.execute("DELETE FROM compositions")
        self.result(); self.result('inspect','a')
        self.assertEqual(before,hashlib.sha256(self.db.read_bytes()).hexdigest())
        for statement in ['PRAGMA user_version=1','DROP TABLE candidate_decisions',
                          'ALTER TABLE config_revisions ADD COLUMN foreign_value TEXT']:
            bad=Path(self.temp.name)/('bad'+str(len(statement))+'.sqlite3')
            db=empty_db(bad); db.execute(statement); db.close()
            self.assertIn('incompatible',self.run_cli('summary',db=bad,success=False))
        self.assertIn('not found',self.run_cli('inspect','missing',success=False))

    def test_pair_counters_cover_every_known_rank_decision(self):
        base = self.result()['coverage']
        self.assertEqual((base['pair_identity'], base['pair_unavailable']), (0, base['known_rank']))
        db = Path(self.temp.name) / 'replay.sqlite3'
        replay_fixture(db)
        summary = self.result(db=db)
        coverage = summary['coverage']
        self.assertEqual((coverage['known_rank'], coverage['pair_identity'], coverage['pair_unavailable']), (12, 10, 2))
        for group in summary['groups']:
            self.assertEqual(group['pair_identity'] + group['pair_unavailable'], group['known_rank'])
        windowed = self.result('summary', '--since', '2026-09-01', '--until', '2026-09-08', db=db)['coverage']
        self.assertEqual(windowed['pair_identity'] + windowed['pair_unavailable'], windowed['known_rank'])
        for cid, raw, word in [('r1', 'kaihui', '开会'), ('r7', 'ke', '课')]:
            decision = self.result('inspect', cid, db=db)['decisions'][0]
            self.assertEqual(decision['snapshot']['codeHash'], fake_hash('code', raw))
            selected = decision['snapshot']['candidates'][decision['selected_display_index']]
            self.assertEqual(selected['textHash'], fake_hash('text', word))
        self.assertIn('$.decisions[0].snapshot.codeHash | "' + fake_hash('code', 'kaihui') + '"',
                      self.run_cli('inspect', 'r1', db=db))

    def run_learning(self, *args, rows=None, name='learning.sqlite3', **options):
        db = Path(self.temp.name) / name
        if not db.exists():
            learning_fixture(db, learning_rows() if rows is None else rows)
        with utc():
            return self.result('learning', *(args or LEARNING_ARGS), db=db, **options)

    def test_learning_reports_every_metric_with_wilson_bounds_and_statuses(self):
        result = self.run_learning()
        rate = lambda numerator, denominator: dict(
            numerator=numerator, denominator=denominator,
            rate=numerator / denominator if denominator else None,
            wilson_low=self.quality.wilson(numerator, denominator)[0],
            wilson_high=self.quality.wilson(numerator, denominator)[1],
            status='no_verdict_below_200_units')
        self.assertEqual(result['window'], dict(days=28, first_day='2026-09-03', last_day='2026-09-30',
                                                since='2026-09-03T00:00:00.000Z', until='2026-10-01T00:00:00.000Z',
                                                until_exclusive=True))
        self.assertEqual(result['metric_scope'], dict(
            rule_fingerprint='measurement-A', policy='latest_compatible_metric_rules', unit='known_rank_decision',
            known_rank_decisions=30, included_decisions=28, excluded_decisions=2, excluded_unknown_decisions=1))
        self.assertEqual(result['pair_coverage'], dict(pair_identity=24, pair_unavailable=4, text_without_hash=1))
        self.assertEqual(result['units'], dict(decisions=24, pairs=9, words=8))
        first_seen = rate(4, 9)
        self.assertEqual(result['l_ttl'], dict(
            pairs_first_miss=6, histogram={'1': 1, '2': 1, '3+': 1, 'never': 3}, median_selections_to_learn=2,
            learned_after_one_rate=rate(1, 6), first_seen_within_7_days_share=first_seen))
        self.assertEqual(result['l_futile'], dict(pairs_with_3_or_more_selections=5, futile_rate=rate(1, 5)))
        self.assertEqual(result['l_util'], dict(
            pairs_with_hit=6, pairs_regressed=2, pairs_censored_at_window_end=4, median_hits_until_regression=2,
            regression_rate=rate(2, 6)))
        self.assertEqual(result['l_avoid'], dict(
            misses=14, avoidable_miss_rate=rate(8, 14), learned_provenance_miss_rate=rate(3, 14),
            first_seen_within_7_days_share=first_seen))
        self.assertEqual(result['l_reuse'], dict(words_first_chosen_in_days_1_to_14=6, reuse_rate=rate(2, 6)))
        self.assertEqual(result['instrument_constants']['minimum_units'], 200)
        self.assertEqual(set(result['identity_coverage']),
                         {'cohort', 'unit', 'ranking', 'settings', 'measurement', 'build'})

    def test_learning_pair_identity_follows_the_consumed_span(self):
        rows = [(0, 0, 'nihao', '你好', 3, dict()), (1, 0, 'nihaoshijie', '你好', 1, dict(end=5))]
        result = self.run_learning(rows=rows, name='segment.sqlite3')
        self.assertEqual(result['units'], dict(decisions=2, pairs=1, words=1))
        self.assertEqual(result['l_ttl']['histogram'], {'1': 1, '2': 0, '3+': 0, 'never': 0})
        rows = [(0, 0, 'nihao', '你好', 3, dict()), (1, 0, 'nihaoshijie', '你好', 1, dict(evidence=False))]
        result = self.run_learning(rows=rows, name='unknown-span.sqlite3')
        self.assertEqual((result['units'], result['pair_coverage']['pair_unavailable']),
                         (dict(decisions=1, pairs=1, words=1), 1))

    def test_learning_needs_a_28_day_window_for_reuse_and_200_units_for_a_verdict(self):
        week = self.run_learning('--days', '7', *LEARNING_ARGS)
        self.assertEqual(week['window']['first_day'], '2026-09-24')
        self.assertEqual(week['l_reuse']['reuse_rate'], dict(
            numerator=None, denominator=None, rate=None, wilson_low=None, wilson_high=None,
            status='needs_28_day_window'))
        self.assertEqual(week['units'], dict(decisions=0, pairs=0, words=0))
        self.assertIsNone(week['l_ttl']['learned_after_one_rate']['rate'])
        self.assertIsNone(week['l_ttl']['median_selections_to_learn'])
        emoji = self.run_learning('--kind', 'emoji', *LEARNING_ARGS)
        self.assertEqual(emoji['units']['decisions'], 0)
        self.assertIsNone(emoji['l_avoid']['avoidable_miss_rate']['rate'])
        rows = [(20, number % 60, f'code{number}', f'词{number}', 2, dict()) for number in range(210)]
        large = self.run_learning(rows=rows, name='large.sqlite3')
        self.assertEqual(large['l_ttl']['learned_after_one_rate']['status'], 'available')
        self.assertEqual(large['l_ttl']['learned_after_one_rate']['rate'], 0.0)
        self.assertEqual(large['l_avoid']['avoidable_miss_rate'], dict(
            numerator=0, denominator=210, rate=0.0, wilson_low=0.0, wilson_high=self.quality.wilson(0, 210)[1],
            status='available'))
        self.assertEqual(large['l_reuse']['reuse_rate']['status'], 'no_verdict_below_200_units')

    def test_learning_counts_pair_coverage_on_every_window(self):
        db = Path(self.temp.name) / 'learning.sqlite3'
        learning_fixture(db, learning_rows())
        coverage = self.result(db=db)['coverage']
        self.assertEqual((coverage['known_rank'], coverage['pair_identity'], coverage['pair_unavailable']), (31, 27, 4))

    def test_learning_never_pools_devices_and_reads_exports(self):
        exported = self.export_file()
        document = json.loads(exported.read_text())
        document['source_id'] = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
        other = Path(self.temp.name) / 'B.json'
        other.write_text(json.dumps(document))
        window = ('--until', '2026-09-08')
        message = self.run_cli('learning', '--input', str(exported), '--input', str(other), *window, success=False)
        self.assertIn('never link across devices', message)
        self.run_cli('learning', '--input', str(other), *window, success=False)
        one = json.loads(self.run_cli('learning', '--exports-only', '--input', str(other), *window, '--format', 'json'))
        self.assertEqual(len(one['sources']), 1)
        self.assertNotIn('by_source', one)
        chosen = json.loads(self.run_cli('learning', '--input', str(exported), '--input', str(other), *window,
                                         '--source', document['source_id'], '--format', 'json'))
        self.assertEqual(chosen['filters']['source'], document['source_id'])
        self.assertNotIn('by_source', chosen)
        self.assertIn('derives --since', self.run_cli('learning', '--since', '2026-09-01', success=False))
        self.assertIn('local calendar date', self.run_cli('learning', '--until', '2026-09-08T12:00:00Z', success=False))

    def test_learning_prints_in_every_format(self):
        db = Path(self.temp.name) / 'learning.sqlite3'
        learning_fixture(db, learning_rows())
        with utc():
            table = self.run_cli('learning', *LEARNING_ARGS, db=db)
            exported = self.run_cli('learning', *LEARNING_ARGS, '--format', 'csv', db=db)
        lines = list(csv.DictReader(io.StringIO(exported)))
        self.assertIn('$.l_ttl.histogram.never | 3', table)
        self.assertIn('$.l_avoid.avoidable_miss_rate.wilson_low |', table)
        self.assertTrue(any(row['path'] == '$.l_reuse.reuse_rate.status' for row in lines))

    def test_text_free_records_keep_rank_metrics(self):
        before = self.result()['coverage']
        self.assertEqual(before['text_free'], 0)
        def overall():
            return self.result('trend', '--days', '7', '--until', '2026-09-08')['series']['overall'][-1]['rolling_28d']
        trend_before = overall()
        self.assertIn('a', [cid for issue in self.result('ranking-issues', '--min-count', '1')['issues'] for cid in issue['composition_ids']])
        db = sqlite3.connect(self.db)
        self.addCleanup(db.close)

        def strip(raw):
            page = json.loads(raw)
            page.update(rawInput='', selectedPrefix='', precedingContext='', textCaptured=False)
            for candidate in page['candidates']:
                candidate['text'] = ''
            return json.dumps(page)
        for cid in ('a', 'c', 'd'):
            snapshot, first = db.execute('SELECT snapshot_json,first_page_json FROM candidate_decisions WHERE composition_id=?', (cid,)).fetchone()
            db.execute('UPDATE candidate_decisions SET selected_text=NULL,snapshot_json=?,first_page_json=? WHERE composition_id=?',
                       (strip(snapshot), strip(first), cid))
            db.execute("UPDATE commits SET text='' WHERE composition_id=?", (cid,))
        db.commit()
        after = self.result()['coverage']
        for key in ('valid', 'known_rank', 'unknown_rank', 'comparable', 'top1_selected', 'top3_selected',
                    'top1_matches', 'top1_rate', 'top3_rate', 'top1_match_rate', 'mean_display_rank',
                    'mean_native_rank', *DECISION_FIELDS[:12]):
            self.assertEqual(after[key], before[key], key)
        self.assertEqual(after['text_free'], 3)
        self.assertEqual((before['length_unavailable'], after['length_unavailable']), (0, 0))
        trend_after = overall()
        self.assertEqual(trend_after['by_selection_length'], trend_before['by_selection_length'])
        self.assertEqual((trend_before['text_free'], trend_after['text_free'], trend_after['length_unavailable']),
                         (0, 3, 0))
        issues = self.result('ranking-issues', '--min-count', '1')['issues']
        self.assertFalse({'a', 'c', 'd'} & {cid for issue in issues for cid in issue['composition_ids']},
                         'text-free decisions never form recurring-choice issues')
        inspected = json.dumps(self.result('inspect', 'a'), ensure_ascii=False)
        self.assertNotIn('shi', inspected)
        self.assertNotIn('使', inspected)
        self.assertIn('series', self.result('trend', '--days', '7'))

    def test_incomplete_evidence_bounded_ids_and_concurrent_reader(self):
        db = sqlite3.connect(self.db)
        self.addCleanup(db.close)
        db.execute("UPDATE candidate_decisions SET selected_text='different' WHERE composition_id='a'")
        db.execute("UPDATE candidate_decisions SET first_page_json=json_set(first_page_json,'$.generation',99) WHERE composition_id='b'")
        db.commit()
        result = self.result('ranking-issues','--min-count','1')
        normal = next(x for x in result['issues'] if x['ranking_fingerprint']=='ranking-A'
                      and x['measurement_fingerprint']=='measurement-A'
                      and x['caret']==3 and x['preceding_context']=='' and x['text_kind']=='chinese'
                      and x['matches_custom_phrase']==0)
        self.assertEqual(normal['composition_ids'],['c'])
        for index in range(6):
            cid=f'copy-{index}'
            source=dict(zip([x[1] for x in db.execute('PRAGMA table_info(compositions)')],
                            db.execute("SELECT * FROM compositions WHERE id='c'").fetchone()))
            source['id']=cid; insert(db,'compositions',**source)
            source=dict(zip([x[1] for x in db.execute('PRAGMA table_info(commits)')],
                            db.execute("SELECT * FROM commits WHERE composition_id='c'").fetchone()))
            source.update(id='commit-'+cid,composition_id=cid); insert(db,'commits',**source)
            source=dict(zip([x[1] for x in db.execute('PRAGMA table_info(candidate_decisions)')],
                            db.execute("SELECT * FROM candidate_decisions WHERE composition_id='c'").fetchone()))
            source.update(id='decision-'+cid,composition_id=cid,commit_id='commit-'+cid)
            insert(db,'candidate_decisions',**source)
        db.commit()
        issue=self.result('ranking-issues')['issues'][0]
        self.assertEqual(issue['occurrences'],7)
        self.assertEqual(len(issue['composition_ids']),5)
        db.execute('BEGIN IMMEDIATE')
        db.execute("UPDATE compositions SET app_bundle_id='uncommitted' WHERE id='c'")
        self.assertEqual(self.result('inspect','c')['composition']['app_bundle_id'],"app'quoted")
        db.rollback()

    def test_snapshot_consistency_during_intervening_write(self):
        before = self.result()
        original_rows = self.quality.rows

        def read_rows(db, sql, parameters=None):
            result = original_rows(db, sql, parameters)
            if 'FROM observations GROUP BY' in sql:
                with contextlib.closing(sqlite3.connect(self.db, timeout=0)) as writer:
                    writer.execute("UPDATE candidate_decisions SET outcome='unknown' WHERE composition_id='a'")
                    writer.commit()
            return result

        with mock.patch.object(self.quality, 'rows', side_effect=read_rows):
            during = self.result()
        for field in ('coverage', 'groups', 'rank_counts'):
            self.assertEqual(during[field], before[field], field)

        after = self.result()
        self.assertEqual((during['coverage']['valid'], after['coverage']['valid']), (12, 11))
        self.assertEqual(sum(group['valid'] for group in after['groups']), 11)
        self.assertEqual(sum(rank['count'] for rank in after['rank_counts']),
                         sum(rank['count'] for rank in before['rank_counts']) - 1)

    def test_timing_legacy_unknown_and_one_snapshot_per_composition(self):
        legacy = self.result('timing')
        self.assertEqual(legacy['coverage']['unavailable'], 21)
        self.assertEqual(legacy['coverage']['timing_v1'], 0)
        self.assertIsNone(legacy['durations']['ended']['postEditWait']['p50'])
        samples = [dict(sequence=0, offset=0, kind='typing', isRepeat=False),
                   dict(sequence=1, offset=0.2, interval=0.2, kind='typing', isRepeat=False),
                   dict(sequence=256, offset=4, interval=0.4, kind='ai_tab', isRepeat=True)]
        value = dict(version=1, keySamples=samples, droppedKeyCount=254, endedOffset=4,
                     postEditWait=0.8, observedVisibleDuration=0.5, phaseWait=0.3,
                     phaseObservedVisibleDuration=0.2, visibilityObservationInterval=0.1)
        with contextlib.closing(sqlite3.connect(self.db)) as db, db:
            db.execute("UPDATE compositions SET operations_json=? WHERE id='a'", (json.dumps(dict(OPS, timing=value)),))
            db.execute('UPDATE candidate_decisions SET operations_json=?', (json.dumps(dict(OPS, timing=value)),))
            unfinished = dict(value)
            unfinished.pop('endedOffset')
            unfinished.pop('observedVisibleDuration')
            unfinished['keySamples'] = []
            unfinished['droppedKeyCount'] = 0
            db.execute("UPDATE compositions SET operations_json=? WHERE id='b'", (json.dumps(dict(OPS, timing=unfinished)),))
            db.execute("UPDATE compositions SET operations_json=? WHERE id='c'", (json.dumps(dict(OPS, timing=dict(version=2))),))
        result = self.result('timing')
        self.assertEqual(result['scope'], 'composition_operations_once')
        self.assertEqual(result['coverage'], dict(compositions=21, timing_v1=2, unavailable=18, unsupported_version=1,
                                                ended=1, unfinished=1, truncated_compositions=1, dropped_keys=254, retained_keys=3))
        intervals = result['key_intervals']['all']
        self.assertEqual(intervals['count'], 2)
        self.assertEqual(intervals['unknown'], 1)
        self.assertAlmostEqual(intervals['p50'], 0.3)
        self.assertAlmostEqual(intervals['p95'], 0.39)
        self.assertEqual(result['key_intervals']['by_category_repeat'][0]['kind'], 'ai_tab')
        self.assertEqual(result['key_intervals']['by_category_repeat'][0]['intervals']['p50'], 0.4)
        self.assertEqual(result['durations']['ended']['observedVisibleDuration']['p50'], 0.5)
        self.assertIsNone(result['durations']['unfinished_observations']['observedVisibleDuration']['p50'])
        self.assertEqual(self.result('timing', '--kind', 'emoji')['coverage']['compositions'], 1)
        self.assertEqual(self.result('timing', '--kind', 'emoji')['coverage']['timing_v1'], 0)
        self.assertNotIn('rawInput', json.dumps(result))

    def test_timing_actual_controller_writer(self):
        result = self.result('timing', db=ENGINE_DB)
        self.assertEqual(result['coverage']['compositions'], 69)
        self.assertGreater(result['coverage']['timing_v1'], 0)
        self.assertGreater(result['key_intervals']['all']['count'], 0)
        self.assertIsNone(result['visibility_observation_interval']['p50'])
        self.assertEqual(result['visibility_observation_interval']['count'], 0)

    def test_actual_engine_candidates_carry_ranking_facts(self):
        with contextlib.closing(sqlite3.connect(ENGINE_DB.as_uri() + '?mode=ro', uri=True)) as db:
            facts = set(db.execute('''SELECT json_extract(c.value,'$.type'), json_extract(c.value,'$.corrected')
                FROM candidate_decisions d, json_each(d.snapshot_json,'$.candidates') c
                WHERE json_extract(d.snapshot_json,'$.page')=0'''))
            composition, decision = db.execute('''SELECT composition_id, id FROM candidate_decisions
                WHERE json_extract(snapshot_json,'$.page')=0 AND json_array_length(snapshot_json,'$.candidates')=9
                  AND json_extract(snapshot_json,'$.candidates[0].evidence') IS NOT NULL
                ORDER BY rowid DESC LIMIT 1''').fetchone()
        self.assertTrue({('phrase', 0), ('phrase', 1), ('user_phrase', 0)} <= facts, facts)
        inspected = self.result('inspect', composition, db=ENGINE_DB)
        candidates = next(d for d in inspected['decisions'] if d['id'] == decision)['snapshot']['candidates']
        self.assertEqual(len(candidates), 9)
        for candidate in candidates:
            fields = candidate['evidence'].split(',')
            self.assertEqual(len(fields), 8)
            self.assertEqual((candidate['type'], candidate['corrected']), (fields[6], fields[7] == '1'))

    def test_actual_engine_counts_match_the_stored_text(self):
        with contextlib.closing(sqlite3.connect(ENGINE_DB.as_uri() + '?mode=ro', uri=True)) as db:
            self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0], 4)
            self.assertGreater(db.execute(
                'SELECT count(*) FROM candidate_decisions WHERE selected_text IS NOT NULL').fetchone()[0], 0)
            self.assertGreater(db.execute("SELECT count(*) FROM commits WHERE text != ''").fetchone()[0], 0)
            self.assertEqual(db.execute('''SELECT count(*) FROM candidate_decisions WHERE selected_text IS NOT NULL
                AND selected_character_count IS NOT length(selected_text)''').fetchone()[0], 0)
            self.assertEqual(db.execute('''SELECT count(*) FROM commits WHERE text != ''
                AND character_count IS NOT length(text)''').fetchone()[0], 0)
        week = self.result('trend', '--days', '7', db=ENGINE_DB)['series']['overall'][-1]['rolling_7d']
        self.assertGreater(week['known_rank'], 0)
        self.assertEqual(week['length_unavailable'], 0)
        self.assertEqual(sum(b['known_rank'] for b in week['by_selection_length'].values()), week['known_rank'])

    def test_actual_engine_schema_and_controller_cohort(self):
        db=sqlite3.connect(ENGINE_DB.as_uri()+'?mode=ro',uri=True)
        self.addCleanup(db.close)
        result=self.result(db=ENGINE_DB)
        self.assertEqual([result['coverage'][x] for x in ['compositions','decisions','commits']],[69,63,65])
        self.assertEqual(result['coverage']['valid'],54)
        coverage = result['coverage']
        self.assertEqual(coverage['pair_identity'] + coverage['pair_unavailable'], coverage['known_rank'])
        self.assertGreater(coverage['pair_identity'], 0)
        self.assertEqual(result['coverage']['regular_issued'],55)
        self.assertEqual(result['coverage']['regular_not_issued'],2)
        self.assertGreaterEqual(sum(g['valid'] for g in result['groups'] if g['text_kind']=='emoji'),3)
        cohort=self.result('summary','--app','inkflow.recording-client',db=ENGINE_DB)
        self.assertGreater(cohort['coverage']['valid'],0)
        issues=self.result('ranking-issues','--min-count','1',db=ENGINE_DB)
        self.assertGreater(len(issues['issues']),0)
        selected=issues['issues'][0]['composition_ids'][0]
        inspected=self.result('inspect',selected,db=ENGINE_DB)
        self.assertTrue(inspected['commits'][0]['insertion_issued'])
        self.assertEqual(db.execute('PRAGMA foreign_key_check').fetchall(),[])
        carried = db.execute('''SELECT json_extract(w.value,'$.commitID') FROM compositions c,
            json_each(c.operations_json,'$.postCommitWindows') w WHERE json_extract(w.value,'$.end')='next_code'
            AND json_extract(w.value,'$.deletions')=2 AND json_extract(w.value,'$.leadingDeletions')=2''').fetchall()
        self.assertEqual(len(carried), 1)
        owner = db.execute('SELECT composition_id FROM commits WHERE id=?', carried[0]).fetchone()[0]
        windows = self.result('inspect', owner, db=ENGINE_DB)['windows']
        self.assertEqual(windows, [dict(commit_id=carried[0][0], end='next_code', elapsed_ms=windows[0]['elapsed_ms'],
                                        deletions=2, forward_deletions=0, undo=0, direct_text=0, paste=0,
                                        leading_deletions=2, leading_forward_deletions=0, leading_undo=0)])
        self.assertTrue(0 <= windows[0]['elapsed_ms'] <= 10000)
        ends = result['coverage']['windows_by_end']
        self.assertTrue(ends['next_code'] > 0 and ends['client_changed'] > 0 and ends['deactivated'] > 0, ends)
        self.assertEqual(result['coverage']['commit_windows'], sum(ends.values()))
        exported = Path(self.temp.name) / 'engine.json'
        self.run_cli('export', '--output', str(exported), db=ENGINE_DB)
        exchanged = self.result('summary', '--exports-only', '--input', str(exported))
        self.assertEqual(exchanged['coverage'], result['coverage'])
        self.assertEqual(exchanged['groups'], result['groups'])
        for command, options in [('timing', []), ('trend', ['--days', '28', '--until', '2026-10-01'])]:
            local = self.result(command, *options, db=ENGINE_DB)
            imported = self.result(command, *options, '--exports-only', '--input', str(exported))
            for key, value in local.items():
                if key not in ('filters', 'command'):
                    self.assertEqual(imported[key], value, f'{command}.{key}')


if __name__ == '__main__':
    unittest.main(verbosity=2)
