# macOS migration reference

[macos-arm64.json](macos-arm64.json) is the compact performance/provenance report of the Swift engine from the phase-0 baseline.

## Capture and validation

- Source revision: `c918273edf1341199cf2b5a6bd84f98c5e473b79` (#53: prepared context-ranking index, bounded resource hashing).
- Host: Apple M5 Pro, 24 GiB RAM, macOS 27.0, Xcode 27.0, Swift 6.4, SDK 27.0, no Rust toolchain.
- Command: the Swift capture chain, run locally on the worktree; its scripts and products were removed in #259 and the recorded data is kept as is.
- Outcome: exit 0. Standalone boundaries, packaged-cache probe, ranking assertions, quality-baseline comparison, performance capture, and all seven selected regression units passed. `preparation`, `dictionary-generator`, `dictionary-store`, `dictionary-worker`, `dictionary-activation` and `check-bundle.sh` also passed on the PR branch.
- Regression units: `voice-lexicon`, `ai-learning`, `engine-basic`, `engine-options`, `engine-english`, `engine-context`, `engine-custom-phrases`.

All 21 behavioral observations match [the existing quality baseline](../QualityBaseline/baseline.json). Nineteen samples complete the five-selection learning recipe. `technical-api` and `technical-swiftui` remain unreachable, as in that baseline. First-choice matches: 15/21 initial, 17/21 after learning.

## Measurement boundaries

A key sample times synchronous `IFEngine.input`, `takeCommit`, and `snapshot`. The checked-in ASCII-letter
corpus uses uppercase modifiers, empty preceding context, no custom phrases, and nine candidates.
It measures headless key entry. Platform delivery, rendering, queued actor work, telemetry, deletion,
selection, and learned-user latency fall outside that measurement.

Darwin's `getrusage().ru_maxrss` reports peak resident memory in bytes after startup and after input.
That peak includes the in-memory timing records.

Compare release builds with matching hardware, OS, toolchain, resource hashes, options, and workload.
Review first-pass and repeated-pass distributions separately.

## Approved review limits

Approved for #33 as regression-review thresholds for this headless protocol. Since #414 the first-pass
and repeated-pass p99 values are observations only. The P95 trial compares the candidate with both the
#411 merge and the PR base on one runner. Its verdict is advisory.

| Metric | Approved limit |
| --- | ---: |
| Median startup across five processes | 2,300 ms |
| Maximum peak RSS after input across five processes | 344 MiB |
| Repeated-pass key p95 | 1.8 ms |
| Maximum first-key latency across five processes | 25 ms |

A breach calls for a focused repeat on the same machine. Also investigate new stalls that percentiles hide. The measurement protocol reports; it does not fail on thresholds.
