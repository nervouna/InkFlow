# Dictionary preparation and activation

## Preparation boundary

Compiling in a separate process keeps initialization and finalization away from any serving Rime runtime.

To compare filesystem paths, use the canonical identity obtained from `realpath`; Foundation can collapse
`/private` aliases differently before and after creation. Hashing reuses one read buffer because
`FileHandle` chunks could accumulate as autoreleased objects during a large read.

The bundled `InkFlowDictionaryWorker` copies the current application-owned schema, Lua, English and emoji
resources, generates the Chinese dictionary from verified inputs and compiles it in an isolated user directory
through the Rust core's resource compile. A second clean user directory loads only the prepared cache, and the
core's resource probe selects the two required first choices plus mixed English, standalone English and emoji
candidates. Compile and verification failures are reported separately, and no real learning or custom-phrase
data enters the helper.

`DictionaryWorkerRunner` starts the local helper through `IFSandboxedWorkerLauncher`, which runs `sandbox-exec`
without a shell, with an environment that excludes inherited credentials, user paths and dynamic-loader
overrides. The profile denies network access. `sandbox-exec` is deprecated, but a failure to start it is a fatal
preparation error, never a reason to run the helper unsandboxed.

Cache fingerprints cover the current schemas, Lua, English, emoji, corrections, helper and libraries, and
checksums cover the prepared resources and cache files. Downloaded artifacts retain their verified raw sources, so
a changed correction policy can regenerate offline; a flat-only artifact whose correction policy changed falls
back to the bundled dictionary, as do manifests from an older recipe. Proven same-content source receipts are
stored apart from the journal and bound to the active content version, so checking or downloading never
suppresses a later retry.

## Startup and active dictionary replacement

Production `bootstrapForServing` starts from the packaged compiled cache before constructing the
input server. Deferred recovery validates artifacts on a background executor while the packaged
engine keeps serving. The synchronous bootstrap entry is used by the focused harnesses and reads inert data only, never executable code from an old bundle.
The standalone engine initializer can compile into the user's `build` directory when no prepared
cache is supplied. This cache path is retained for compile-free rollback. Its missing-resource
error retains the standalone `NSError` contract. Production supplied caches skip deployment.

Journal updates at the switch are compact.

Diagnostic errors carry a Chinese stage summary and bounded technical fields and reach an injected sink and the
unified log (see [DEBUGGING.md](../../macOS/DEBUGGING.md#logs-and-diagnostic-archives)). The journal, manifest and
observations never contain error payloads.

## Store and recovery

A state write's rename is its commit boundary. A later directory-sync hint cannot turn success
into an uncommitted transaction. Begin and confirm specializations take a descriptor resolved
in the same serialized operation.
