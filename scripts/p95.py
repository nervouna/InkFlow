import argparse
import hashlib
import itertools
import json
import math
import os
from pathlib import Path
import platform
import re
import shutil
from statistics import median
import subprocess
from tempfile import TemporaryDirectory
import time


PIN = '4ee065d184c4b71e7ab21f9fe93601993fc1da0f'
CORPUS = 'Core/Fixtures/QualityBaseline/corpus.json'
BENCH = 'Core/Portable/src/bin/performance-baseline.rs'
LIMIT = 1.8
INPUTS = ['Core/Sources/InkFlowRimeNative', 'Core/config', 'Core/Data', 'Core/scripts', 'schemas',
          'rust-toolchain.toml', 'macOS/Info.plist', '.cargo']
INPUTS.extend('Core/Portable/' + part for part in (
    'src', 'native', 'dictionary', 'Cargo.toml', 'Cargo.lock', 'build.rs', 'build-native.py',
    'native-sources.lock.json', 'prepare-resources.sh',
))
CACHE = ['portable/prefix', 'portable/sources/rime/include', 'portable/native-deps.stamp']


def layout(corpus):
    keys = []
    for i in range(5):
        for sample in corpus['samples']:
            keys.extend((i, sample['id'], k) for k in range(len(sample['input'])))
    if corpus['candidateCount'] != 9 or len(corpus['samples']) != 24 or len(keys) != 1315:
        raise ValueError('invalid corpus')
    return keys


def unpack(report, keys):
    timings = report['timings']
    if report['candidateCount'] != 9 or len(timings) != len(keys):
        raise ValueError('incomplete run')
    values = []
    for expected, item in zip(keys, timings):
        if (item['pass'], item['sample'], item['offset']) != expected:
            raise ValueError('unexpected key')
        value = item['milliseconds']
        if type(value) not in (int, float) or not math.isfinite(value) or value <= 0:
            raise ValueError('invalid timing')
        values.append(value)
    return values[:263], values[263:]


def distribution(first, repeated):
    def rank(values, pct):
        return sorted(values)[math.ceil(len(values) * pct / 100) - 1]

    return dict(count=len(repeated), p95=rank(repeated, 95), p99=rank(repeated, 99), first_p99=rank(first, 99))


def series(read, rounds):
    blocks = []
    ratios, noise = [], []
    slower = 0
    pools = {arm: ([], []) for arm in 'ABC'}
    orders = ['ABC', 'BCA', 'CAB']
    if rounds == 12:
        orders = [''.join(p) for p in itertools.permutations('ABC')]
        orders += orders[::-1]
    for index, order in enumerate(orders):
        block = {'order': order}
        for arm in order:
            first, repeated = read(arm)
            block[arm] = distribution(first, repeated)
            if index < 5:
                pools[arm][0].extend(first)
                pools[arm][1].extend(repeated)
        blocks.append(block)
        a, b, c = [block[arm]['p95'] for arm in 'ABC']
        reference = (a + c) / 2
        ratios.append(b / reference)
        noise.append(abs(a - c) / reference)
        slower += b > max(a, c)
    return dict(ratio=round(median(ratios), 12), noise=round(median(noise), 12), slower=slower, blocks=blocks,
                candidate=distribution(*pools['B']), control=distribution(*pools['A']),
                replica=distribution(*pools['C']))


def classify(run):
    if run['noise'] >= 0.05:
        return 'noisy'
    relative = run['ratio'] >= 1.10 and run['slower'] >= 10
    high = run['candidate']['p95'] > LIMIT
    shared = max(run['control']['p95'], run['replica']['p95']) > LIMIT
    reasons = []
    if relative:
        reasons.append('relative')
    if high and not shared:
        reasons.append('absolute')
    run['signals'] = reasons
    if reasons:
        return 'would_block'
    if high:
        return 'shared_overrun'
    if run['ratio'] >= 1.05:
        return 'review'
    return 'pass'


def compare(read, full, result):
    if not full:
        screen = series(read, 3)
        result['screen'] = screen
        screen['escalated'] = classify(screen) != 'pass'
        if not screen['escalated']:
            result['verdict'] = 'pass'
            return
    initial = series(read, 12)
    result['full'] = initial
    result['initial'] = classify(initial)
    if result['initial'] in ('pass', 'review'):
        result['verdict'] = result['initial']
        return
    repeat = series(read, 12)
    result['repeat'] = repeat
    result['confirmation'] = classify(repeat)
    if 'noisy' in (result['initial'], result['confirmation']):
        result['verdict'] = 'inconclusive'
    elif result['initial'] == 'shared_overrun' or result['confirmation'] == 'shared_overrun':
        result['verdict'] = 'inconclusive'
    else:
        result['confirmed'] = sorted(set(initial['signals']) & set(repeat['signals']))
        result['verdict'] = 'would_block' if result['confirmed'] else 'reversed'


def output(*args, cwd=None):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


def digest(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()


def resource_digest(resources):
    hashes = []
    for root in [resources / 'shared', resources / 'prepared/cache']:
        for file in sorted(root.rglob('*')):
            if file.is_file():
                hashes.append(f'{file.relative_to(resources)} {digest(file)}')
    return hashlib.sha256('\n'.join(hashes).encode()).hexdigest()


def seed_sources(tree, seed):
    def copy(folder, name, expected):
        if not re.fullmatch(r'[a-zA-Z0-9_.-]+', name):
            return
        source = seed / folder / name
        if source.is_file() and digest(source) == expected:
            dest = tree / 'build' / folder
            dest.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, dest / name)

    script = (tree / 'Core/scripts/resource-dependencies.sh').read_text()
    for name, sha in re.findall(r'^fetch (\S+) ([a-f0-9]{64}) ', script, re.MULTILINE):
        copy('deps', name, sha)
    for spec in json.loads((tree / 'Core/config/chinese-sources.json').read_bytes()):
        copy('dictionary-sources', spec['id'] + '.yaml', spec['pinnedSHA256'])


def prepare(tree, sha, seed, benchmark):
    archive = tree / 'sources.tar'
    subprocess.run(['git', 'archive', '--output', archive, sha], check=True)
    subprocess.run(['tar', '-xf', archive, '-C', tree], check=True)
    archive.unlink()
    shutil.copyfile(benchmark, tree / BENCH)
    seed_sources(tree, seed)
    portable = tree / 'build/portable'
    portable.mkdir(parents=True, exist_ok=True)
    for name in CACHE:
        source = seed / name
        if source.is_dir():
            shutil.copytree(source, tree / 'build' / name, symlinks=True)
        elif source.is_file():
            shutil.copyfile(source, tree / 'build' / name)
    for source in (seed / 'portable').glob('*.tar.*'):
        shutil.copyfile(source, portable / source.name)
    log = output('bash', 'Core/Portable/prepare-resources.sh', cwd=tree)
    resources = Path(log.splitlines()[-1].removeprefix('PASS production resources: '))
    if not (resources / 'prepared/complete').is_file():
        raise ValueError('missing resources')
    target = portable / 'cargo'
    subprocess.run(['cargo', 'build', '--locked', '--release', '--manifest-path', 'Core/Portable/Cargo.toml',
                    '--bin', 'performance-baseline'], cwd=tree, env=dict(os.environ, CARGO_TARGET_DIR=str(target)),
                   check=True)
    binary = target / 'release/performance-baseline'
    library = 'librime.1.dylib' if platform.system() == 'Darwin' else 'librime.so'
    provenance = dict(compiler=output('rustc', '--version', cwd=tree), built_from=sha, binary=digest(binary),
                      runtime=digest(portable / 'prefix/lib' / library), resources=resource_digest(resources))
    return binary, resources, provenance


def build_all(directory, report):
    arms, inputs = {}, {}
    seed = Path('build')
    benchmark = directory / 'benchmark.rs'
    benchmark.write_bytes(subprocess.check_output(['git', 'show', f'{PIN}:{BENCH}']))
    for sha in dict.fromkeys(report['revisions'].values()):
        report['stage'] = f'build {sha}'
        files = output('git', 'ls-tree', sha, '--', *INPUTS)
        if files not in inputs:
            tree = directory / sha
            tree.mkdir()
            inputs[files] = prepare(tree, sha, seed, benchmark)
            seed = tree / 'build'
        binary, resources, metadata = inputs[files]
        arms[sha] = binary, resources
        report['builds'][sha] = metadata
    compilers = {entry['compiler'] for entry in report['builds'].values()}
    if len(compilers) != 1:
        raise ValueError('compiler mismatch')
    return arms


def observe(args, report, directory):
    corpus = directory / 'corpus.json'
    corpus.write_bytes(subprocess.check_output(['git', 'show', f'{PIN}:{CORPUS}']))
    report['corpus'] = digest(corpus)
    keys = layout(json.loads(corpus.read_bytes()))
    report['stage'] = 'build'
    arms = build_all(directory, report)
    references = [PIN]
    if args.base and args.base != PIN:
        references.append(args.base)
    for reference in references:
        def read(arm):
            binary, resources = arms[args.head if arm == 'B' else reference]
            with TemporaryDirectory(dir=directory) as scratch:
                path = Path(scratch) / 'timings.json'
                subprocess.run([binary, resources, Path(scratch) / 'user', corpus, path],
                               check=True, stdout=subprocess.DEVNULL, timeout=90)
                return unpack(json.loads(path.read_bytes()), keys)

        report['stage'] = f'measure against {reference}'
        result = {}
        report['comparisons'][reference] = result
        compare(read, args.full, result)
    verdicts = [r['verdict'] for r in report['comparisons'].values()]
    for verdict in ['would_block', 'inconclusive', 'reversed', 'review', 'pass']:
        if verdict in verdicts:
            report['verdict'] = verdict
            break


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument('--head', required=True)
    parser.add_argument('--base')
    parser.add_argument('--output', type=Path, default=Path('build/p95.json'))
    parser.add_argument('--full', action='store_true')
    args = parser.parse_args(argv)
    started = time.monotonic()
    refs = dict(fixed=PIN, current=args.base or args.head, candidate=args.head)
    report = dict(shadow=True, revisions=refs, builds={}, comparisons={}, verdict='error', stage='setup',
                  system=platform.platform(), runner=os.getenv('RUNNER_ARCH'), full=args.full,
                  event=os.getenv('GITHUB_EVENT_NAME'), workflow=os.getenv('GITHUB_WORKFLOW'),
                  run=os.getenv('GITHUB_RUN_ID'), attempt=os.getenv('GITHUB_RUN_ATTEMPT'), pr=os.getenv('PR_NUMBER'))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    try:
        if not all(re.fullmatch('[0-9a-f]{40}', sha) for sha in refs.values()):
            raise ValueError('expected commit IDs')
        report['cpu'] = platform.processor()
        if platform.system() == 'Darwin':
            info = subprocess.run(['sysctl', '-n', 'machdep.cpu.brand_string'], text=True, capture_output=True)
            report['cpu'] = info.stdout.strip() or platform.machine()
        with TemporaryDirectory(dir=args.output.parent.resolve()) as directory:
            observe(args, report, Path(directory))
        del report['stage']
    except Exception as exc:
        report['error'] = type(exc).__name__
    report['seconds'] = round(time.monotonic() - started, 2)
    args.output.write_text(json.dumps(report, indent=2) + '\n')
    lines = [f"### Engine P95 (observation only): {report['verdict']}"]
    lines.append('Nine-candidate headless input only. Controller and display latency are outside the measurement.')
    if 'error' in report:
        lines.append(f"Measurement failed during {report['stage']} ({report['error']}).")
    elif len({arm['built_from'] for arm in report['builds'].values()}) == 1:
        lines.append('All revisions have identical engine inputs. Each trial uses a fresh process.')
    for sha, result in report['comparisons'].items():
        if result.get('verdict'):
            run = result.get('full') or result['screen']
            lines.append(f"- vs `{sha[:12]}`: {result['verdict']}, P95 {run['candidate']['p95']:.3f} ms, "
                         f"change {run['ratio'] - 1:+.1%}, A/A {run['noise']:.1%}, "
                         f"P99 {run['candidate']['p99']:.3f} ms (observed)")
    print('\n'.join(lines))
    if 'GITHUB_STEP_SUMMARY' in os.environ:
        Path(os.environ['GITHUB_STEP_SUMMARY']).write_text('\n'.join(lines) + '\n')


if __name__ == '__main__':
    main()
