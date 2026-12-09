# Shared Rust dictionary generator

This crate generates the Chinese dictionary, all 32 spelling profiles and the context-ranking index. The preparation scripts run its CLI; the Swift dictionary update worker calls the same library through its C ABI.

Context index version 2 keeps separate frequencies for a phrase's terminal readings. Each fixed-width record contains
the NFC phrase key (three bytes per scalar), six bytes of zero-padded lowercase terminal Pinyin and the eight-byte
little-endian frequency. The 40-byte header and phrase-length tables keep their layout. The ranker also accepts
version 1; preparing resources upgrades the index.
An unsplit or unsupported code has an all-zero syllable, retaining its text evidence without claiming a terminal reading.
The index accepts 2–8 Han graphemes, each a single scalar. The sorted fixed-width tables let the ranker
load the index directly.

## Verify

From the repository root:

```sh
bash Core/Portable/dictionary/test.sh
```

The script tests Rust against the recorded fixtures and pinned corpus on every platform, then checks the Swift bridge on macOS. It uses the repository's Rust toolchain and this crate's `Cargo.lock`.

## Re-record the fixtures

The fixtures are the reference. Rust output is the only generator, so a rule change in `src/` or an edit to `Core/config/chinese-overrides.tsv` moves the hashes in `fixtures/reference.json` and `fixtures/corpus.json`. After an intended change, re-record both from the Rust generator:

```sh
bash Core/Portable/dictionary/test.sh --record
```

Re-record only for an intended rule or data change, and explain every moved case in the PR. Change a case in `fixtures/cases.json` only for a reasoned behaviour change.

## In-process preparation boundary

`include/inkflow_dictionary.h` and its Clang module map expose the generator's C ABI from `libinkflow_dictionary.a`, the production boundary of the update worker. Call it from preparation/update workers, never from key handling.

The C caller supplies valid, aligned, readable storage for nonempty buffers and arrays. Recoverable Rust panics
return `bridge-panic`. Invalid foreign pointers, allocator aborts, and process crashes are outside that guarantee.

Output pointers and names are length-delimited, not NUL-terminated, and remain valid until the caller frees the
result. Result accessors require a live non-null handle. Retain the result while reading its buffers and release it
once. Independent calls and results may be used on different threads because they share no mutable generator state.

The test script compiles and links a C consumer on both desktops. This proves the preparation boundary, not shipping worker sandbox, packaging, or resource activation behavior.

## Reference and compatibility contract

`catalog.json` is the one pinned copy of the production catalog: checks reject drift from it, so update it by hand when the catalog changes.

The parser preserves Foundation's whitespace character sets. Spelling profiles omit the legacy source's
consonant-only syllables so syllable coverage leaves abbreviations available. The doubled-initial typo rule
(`nnihao`) is an abbreviation, not a fuzz: a doubled n, g or r can also end the previous syllable, and librime drops
abbreviation spellings whenever a full or fuzzy reading covers the input, so `henniubi` stays `hen niu bi`. It runs
after the other typo rules because a later fuzz would turn it back into a fuzzy spelling.

Two details are deliberately preserved:

- Keys use canonical Unicode equivalence, but generated output keeps the first spelling of a key. The Rust map stores a normalized lookup key separately from its emitted text.
- The parser splits on the LF character, treating CRLF as one grapheme, so CRLF source dictionaries fail validation. Changing it would be a separate parser fix.

Generated schema headers keep the `IFSpellingGenerator` wording because the recorded hashes cover it.

## Scope and dependencies

Production callers share one generator; deployment, session policy, and personal-data migration still require their own verification.

The Rust dependency versions and checksums are in `Cargo.lock`. Hashing uses RustCrypto SHA-1/SHA-256; SHA-1 is used only for the existing Git blob identity, alongside SHA-256 verification. Serde handles the explicit catalog/manifest format. Unicode normalization, segmentation, and general-category tables implement the text contract that the fixtures record.

The dependency metadata lists MIT/Apache-2.0 alternatives for most crates, Apache-2.0 for `unicode-general-category`, MIT for `generic-array` and `zmij`, and an additional Unicode-3.0 requirement for the build-time `unicode-ident` crate. The app and worker statically link the library. `Core/scripts/dictionary-notices.py` collects the locked crate license files and the toolchain's standard-library notices for app packaging. The [dictionary distribution review](../licenses.md) still applies to the data.
