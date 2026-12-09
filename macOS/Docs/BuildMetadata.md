# Build metadata tools

`QualityBuildMetadata` stamps actual working-tree source bytes and the resources copied into the
bundle.

The ranking source digest uses exact bytes of the audited sources from
[`ranking-sources.txt`](../Quality/ranking-sources.txt). An edit to an audited comment changes the
recorded ranking fingerprint even when it leaves the executable policy unchanged. Do not interpret
a fingerprint change from those edits as a change in ranking accuracy.

`build.sh` writes `QualityBuild.json` once, before signing. Nothing re-verifies it: `bundleSHA256`
describes the unsigned build output and stays as recorded after release signing.
