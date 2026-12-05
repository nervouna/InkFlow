# Shared dictionary preparation

Dictionary source data and build-time policy live under `Core/`. The recipe has one implementation.

| Input or step | Owner |
| --- | --- |
| Static English frequency snapshot and technical spellings | `Core/Data/` |
| English admission/scaling and exact corrections; Chinese corrections | `Core/config/` |
| Chinese source catalog | `Core/config/chinese-sources.json`, embedded in the Rust library and read by Swift through its C ABI |
| Merge/calibration rules and spelling profiles | `Core/Portable/dictionary/src/`; Swift preparation/update callers delegate through `DictionaryGenerator.swift` |
| Downloaded, verified dictionary sources | Ignored `build/deps/` and `build/dictionary-sources/` |
| English admission, mixed dictionary derivation, and resource assembly | `Core/scripts/prepare-rime.sh` |
| Chinese source verification and generation | `Core/scripts/prepare-chinese.sh` |
| Spelling profile generation | `Core/scripts/prepare-spelling.sh` |
| Schemas, Lua, and OpenCC text resources | `schemas/` |

## Commands

On Linux or macOS:

```sh
bash Core/scripts/resource-dependencies.sh
bash Core/scripts/prepare-chinese.sh --sources-only
bash Core/scripts/prepare-rime.sh build/shared-rime
```

The result contains source dictionaries and configuration. Compiled tables and prisms must be prepared by each target's runtime; never copy a macOS compiled cache to Linux.

```sh
bash Core/scripts/test-prepare-rime.sh
```

The shell fixtures use small stand-in generators to isolate admission and delivery. On macOS, run the
focused units to exercise the real generators.

```sh
bash macOS/scripts/test.sh preparation dictionary-generator quality-baseline quality-metadata
```

## Migration boundary

The cache is not a portable personal-data backup.
