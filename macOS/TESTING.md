# Testing

Tests are standalone executables driven by `macOS/scripts/test.sh`. They use synthetic data, temporary Rime user roots and random defaults suites; they never read production learning data, credentials or telemetry.

## Which tests to run

| Change | Run |
| --- | --- |
| SwiftUI views, layout, copy | [Build only](DEVELOPMENT.md#build-and-try-the-development-version). The user checks it in the app. |
| Engine, ranking, English mixing, controller | `test.sh quick` (about 3 min), plus the specific unit if it isn't in quick |
| One subsystem | Name it: `test.sh quality`, `test.sh ai`, `test.sh voice`, `test.sh dictionary`, or a single unit |
| Release | `test.sh all` once, through `release-verification.sh` |

```sh
bash macOS/scripts/test.sh quick
bash macOS/scripts/test.sh engine-english controller
bash macOS/scripts/test.sh --help     # lists every unit
bash Core/scripts/test.sh             # standalone Core package, no app build
```

Run `test.sh all` only for a release or when the user explicitly asks for it. The first Swift unit of a run
needs CMake and Ninja for the Rust core; see the [portable build requirements](../Core/Portable/README.md#build-and-test).

## What the units cover

`test.sh --help` lists the units and groups. `ai-*` never call a paid API. GUI harnesses in `manual_harnesses`
are manual diagnostics only; live AI scripts cost money and need explicit approval.

## Continuous integration

The [macOS](../.github/workflows/macos.yml), [CI](../.github/workflows/ci.yml) and
[Linux Release](../.github/workflows/linux-release.yml) workflows are the source of truth. Two choices in them:

- The macOS PR workflow always runs and skips its two required jobs for docs-only changes, so GitHub satisfies the
  required checks without allocating a Mac.
- The Fcitx5 job and its cache use Ubuntu 26.04 because 24.04's Fcitx5 lacks `CandidateWord::setComment`.

## Python query checks

`test-quality-query.sh` uses `python3` from `PATH` (override with `INKFLOW_PYTHON`) and only the standard library. Its scorecard and replay expectations are in [Python query fixtures](Docs/QualityQueryFixtures.md).

## Test fixture constraints

Fixture rules for the full runner, Rime learning, package, controller and build metadata tests are in [test harness contracts](Docs/TestHarnessContracts.md#test-fixture-constraints).
