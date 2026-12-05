# Fcitx5 adapter

Fcitx5 input-method addon over the shared Rust/Rime engine. Targets Omarchy/Hyprland and Steam Deck Desktop Mode (KDE Plasma); GNOME/IBus and Steam Deck validation are deferred.

## What it does

- `src/engine.cpp`: one engine per addon (`ifr_engine_create` on load, from XDG paths), one engine session per Fcitx5 input context (an `InputContextProperty`).
- `src/candidates.cpp`: mouse clicks go back through the ABI with the snapshot they were shown from.
- Focus and reset: client preedit uses `DontCommit` so Fcitx5 does not commit raw Pinyin before the focus-out handler runs. Password and `Sensitive` contexts never compose and get raw keys, so nothing can be learned from them.
- Configuration (`src/config.h`, `~/.config/fcitx5/conf/inkflow.conf`, also through `fcitx5-configtool`): candidates per page (3–9), the fourteen input options under their macOS names, and custom phrases as `code=text` entries. Settings reach every live session through `ifr_session_set_configuration` and apply at the session's next composition boundary; new sessions are configured when they are created on first use.
- Personal-data import (`ImportBackup=/path/to/backup.json` in that file, then reload with `fcitx5-remote -r` or apply in the configuration tool). Compositions in progress are lost, which is why the entry point is explicit.

Without resources the addon loads, logs a warning and passes every key through.

## Build on Linux

Requirements: the repository's Rust toolchain, CMake 3.31.6 and Ninja 1.11.1.4 for the pinned native build, a C++20 compiler, Python 3, and the Fcitx5 development files (`fcitx5` on Arch/SteamOS, `libfcitx5core-dev` plus `extra-cmake-modules` on Ubuntu 26.04). Resource preparation uses `sha256sum` when available, otherwise `shasum -a 256`. From the checkout root:

```sh
python3 Core/Portable/build-native.py
CARGO_TARGET_DIR=$PWD/build/portable/cargo cargo build --locked --release --manifest-path Core/Portable/Cargo.toml
bash Core/Portable/prepare-resources.sh build/portable/resources
cmake -S Linux/fcitx5 -B build/fcitx5 -G Ninja -DCMAKE_INSTALL_PREFIX=/usr/local \
  -DINKFLOW_RESOURCES=$PWD/build/portable/resources
cmake --build build/fcitx5 && ctest --test-dir build/fcitx5
```

The addon links the crate's `staticlib` (which bundles the C++ bridge) and the pinned `librime.so`, installed under `<prefix>/lib/inkflow` with a matching rpath. `cmake --install build/fcitx5` places the addon in Fcitx5's addon directory, its `addon/` and `inputmethod/` descriptors in Fcitx5's data directory, and the prepared resources under `<prefix>/share/inkflow/rime`. Installing and enabling the input method change the user's input configuration: keep another input method enabled while testing.

`bash Linux/fcitx5/test.sh` runs the helper tests anywhere; with `FCITX5_SOURCE=<fcitx5 source tree>` it also compiles the addon syntax-only against those headers, which is how it was checked from macOS against fcitx5 5.1.14. Headers from 5.1.14 need C++20; older Fcitx5 releases are unverified and may need `FCITX_ADDON_FACTORY` (the fallback is compiled in).

## Continuous integration

CI builds and links the addon and runs CTest; see [macOS testing](../../macOS/TESTING.md#continuous-integration). CTest runs only the pure bridge helpers, so installed-addon behavior, real application input, focus, personal-data migration, upgrade and rollback need the installed-addon tests below and target-device validation. Steam Deck/KDE Plasma validation remains deferred.

## User-local installation and installed-addon test

Packaging, installation, the service restart, symlink layout and XDG paths are in [Linux installation](../README.md). Ordinary builds and tests never install or activate the addon.

The installed-addon test requires `dbus-run-session` and Python with `dbus-next==0.2.3`:

```sh
PYTHON=/path/to/test-venv/bin/python bash Linux/fcitx5/test-installed.sh "$HOME/.local"
```

### Frontend latency

Run the same checkout's harness against each release prefix on the same target, using matching production
resources and the default five candidates. Record the package revisions, CPU and Fcitx5 version with the output.

```sh
PYTHON=/path/to/test-venv/bin/python bash Linux/fcitx5/test-installed.sh "$HOME/.local" --latency
```

The first measurement starts when the focused client switches from the US keyboard to InkFlow and ends when the
first nonempty candidate panel signal arrives for `n`. Daemon startup, OS cache eviction and screen painting are
outside this interval.
Repeat invocations to compare first activations across fresh processes.

Compare `long_with_context` with `words.niyebuxiangnidepengyoushangxin` for the same long spelling.

Compare recording on and off with the same package and disposable profile:

```sh
export PYTHON=/path/to/test-venv/bin/python
INKFLOW_BENCH_RECORD_QUALITY=False bash Linux/fcitx5/test-installed.sh PREFIX --latency
INKFLOW_BENCH_RECORD_QUALITY=True bash Linux/fcitx5/test-installed.sh PREFIX --latency
```

## Frontend invariants

Candidate navigation can replace the panel's candidate list before its callback returns.
The callback copies the engine and input context it needs before requesting navigation.
A key release with an unchanged snapshot keeps the old page selectable and records no new quality decision.
Fcitx5's panel emptiness test excludes the input-method overlay, which lets switch-trigger releases keep the overlay.

The frontend captures up to 32 code points to cover combining sequences within the engine's 16-grapheme context.

Addon teardown releases the engine handle before Fcitx5 unregisters its property factory. The factory drops
the sessions, and the last reference finalizes Rime. Explicit backup import drops every session and the engine
before replacing dictionaries. Startup restores any interrupted import before opening Rime. If recovery
fails, the addon passes keys through to avoid mixing dictionaries from two versions.

A segmented choice counts only when the committed text matches the selected
prefix and candidate, with optional punctuation excluded from the measurement.
