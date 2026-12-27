import fnmatch
import json
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import p95


def series(b, a=1, c=1, tail=8):
    samples = iter(b if isinstance(b, list) else [b] * 12)

    def read(arm):
        if arm == 'B':
            value = next(samples)
        elif arm == 'A':
            value = a
        else:
            value = c
        return [value] * 263, [value] * 1030 + [tail] * 22

    return p95.series(read, 12)


def assess(*rounds, full=True):
    result = {}
    with patch.object(p95, 'series', side_effect=rounds):
        p95.compare(None, full, result)
    return result


class PerformanceTests(unittest.TestCase):
    def test_screen_and_full(self):
        clean = series(1.049)
        warning = series(1.05)
        self.assertEqual(assess(clean, full=False)['verdict'], 'pass')
        self.assertEqual(assess(warning, warning, full=False)['verdict'], 'review')
        self.assertEqual(assess(warning, clean, full=False)['verdict'], 'pass')
        self.assertEqual(assess(clean)['verdict'], 'pass')
        self.assertEqual(len(clean['blocks']), 12)
        self.assertEqual(len(set(row['order'] for row in clean['blocks'])), 6)

    def test_relative_confirmation(self):
        ten = series([1.1] * 10 + [1] * 2)
        nine = series([1.1] * 9 + [1] * 3)
        self.assertEqual(assess(nine)['verdict'], 'review')
        self.assertEqual(assess(ten, ten)['confirmed'], ['relative'])
        self.assertEqual(assess(ten, nine)['verdict'], 'reversed')

    def test_absolute_pool_and_shared_overrun(self):
        clean = series(1.8, a=1.78, c=1.78)
        high = series([1.81] * 2 + [1.79] * 10, a=1.78, c=1.78)
        self.assertEqual(clean['candidate']['count'], 5260)
        self.assertEqual(assess(clean)['verdict'], 'pass')
        self.assertGreater(high['candidate']['p95'], 1.8)
        self.assertEqual(assess(high, high)['confirmed'], ['absolute'])
        shared = series(1.91, a=1.9, c=1.9)
        self.assertEqual(assess(shared, shared)['verdict'], 'inconclusive')

    def test_noisy_and_different_second_signal(self):
        noisy = series(1.2, a=0.975, c=1.025)
        regression = series(1.2)
        self.assertEqual(assess(noisy, noisy)['verdict'], 'inconclusive')
        self.assertEqual(assess(regression, noisy)['verdict'], 'inconclusive')
        self.assertEqual(assess(noisy, regression)['verdict'], 'inconclusive')
        self.assertEqual(assess(regression, series(1.81, a=1.78, c=1.78))['verdict'], 'reversed')

    def test_p99_only_observed(self):
        high = series(1.0, tail=999)
        self.assertEqual(high['candidate']['p99'], 999)
        self.assertEqual(assess(high, full=False)['verdict'], 'pass')
        self.assertEqual(assess(high)['verdict'], 'pass')

    def test_complete_timing_sequence(self):
        corpus = json.loads((ROOT / p95.CORPUS).read_text())
        layout = p95.layout(corpus)
        entries = [{'pass': i, 'sample': name, 'offset': k, 'milliseconds': 1} for i, name, k in layout]
        report = {'candidateCount': 9, 'timings': entries}
        self.assertEqual([len(part) for part in p95.unpack(report, layout)], [263, 1052])
        for value in [-1, 0, float('nan'), float('inf'), True, '1']:
            entries[-1]['milliseconds'] = value
            with self.assertRaises(ValueError):
                p95.unpack(report, layout)
        entries[-1] = entries[1]
        with self.assertRaises(ValueError):
            p95.unpack(report, layout)
        entries.pop()
        with self.assertRaises(ValueError):
            p95.unpack(report, layout)

    @patch.dict(os.environ)
    def test_refs_and_report_only(self):
        args = ['--head', 'a' * 40, '--base', 'b' * 40, '--full']
        with TemporaryDirectory() as tmp:
            os.environ['GITHUB_STEP_SUMMARY'] = str(Path(tmp) / 'summary.md')
            out = Path(tmp) / 'report.json'
            args += ['--output', str(out)]
            slow, fast = series(1.2), series(1)
            with patch.object(p95, 'build_all', return_value={}), patch.object(p95, 'series') as run:
                run.side_effect = [slow, slow, fast]
                p95.main(args)
            data = json.loads(out.read_text())
            self.assertEqual(data['verdict'], 'would_block')
            self.assertEqual(len(data['comparisons']), 2)
            self.assertEqual(data['comparisons'][p95.PIN]['confirmed'], ['relative'])
            self.assertTrue(data['shadow'])
            with patch.object(p95, 'build_all', side_effect=ValueError('private data')):
                p95.main(args)
            self.assertEqual(json.loads(out.read_text())['verdict'], 'error')
            self.assertNotIn('private data', out.read_text())

    def test_cache_uses_each_revision_pins(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            seed = root / 'seed'
            for name in ['deps/emoji.txt', 'deps/pinyin.tar.gz', 'dictionary-sources/base.yaml',
                         'dictionary-sources/removed.yaml']:
                (seed / name).parent.mkdir(parents=True, exist_ok=True)
                (seed / name).write_text('old')
            sha = p95.digest(seed / 'deps/emoji.txt')
            for tag, pin in [('initial', '0' * 64), ('matching', sha), ('repinned', '1' * 64)]:
                tree = root / tag
                (tree / 'Core/scripts').mkdir(parents=True)
                (tree / 'Core/config').mkdir()
                script = tree / 'Core/scripts/resource-dependencies.sh'
                script.write_text(f'fetch emoji.txt {pin} url\nfetch pinyin.tar.gz {sha} url\n')
                spec = [{'id': 'base', 'pinnedSHA256': pin}]
                (tree / 'Core/config/chinese-sources.json').write_text(json.dumps(spec))
                p95.seed_sources(tree, seed)
                build = tree / 'build'
                self.assertTrue((build / 'deps/pinyin.tar.gz').exists())
                self.assertEqual((build / 'deps/emoji.txt').exists(), pin == sha)
                self.assertEqual((build / 'dictionary-sources/base.yaml').exists(), pin == sha)
                self.assertFalse((build / 'dictionary-sources/removed.yaml').exists())
                if tag == 'matching':
                    seed = build

    def test_paths(self):
        file = (ROOT / '.github/workflows/p95.yml').read_text()
        triggers = file.split('    paths:\n')[1].split('  workflow_dispatch:')[0]
        paths = [s.strip()[2:].strip("'") for s in triggers.splitlines() if s.strip()]
        for name in ['Core/Portable/src/engine.rs', 'Core/Portable/native/bridge.cpp', 'schemas/lua/a.lua',
                     'Core/config/english.conf', 'macOS/Sources/InputController.swift', 'scripts/p95.py']:
            self.assertTrue(any(fnmatch.fnmatch(name, pattern) for pattern in paths), name)
        for name in ['README.md', 'Core/Portable/licenses.md', 'macOS/Sources/Settings.swift',
                     'macOS/Sources/InputControllerVoice.swift', 'macOS/Sources/VoiceSession.swift']:
            self.assertFalse(any(fnmatch.fnmatch(name, pattern) for pattern in paths), name)


if __name__ == '__main__':
    unittest.main()
