# Release recovery

Fix the cause and rerun the same command with the original version and mode.

- **Interrupted attempt:** `package.sh prepare` refuses an existing `build/releases/InkFlow-X.Y.Z-BUILD/` left by a broken attempt. Move it aside and rerun prepare.
- **Notarization interrupted mid-upload:** rerun `release.sh`, which resubmits it. A duplicate submission is harmless.
- **Notarization rejected:** fix signing/entitlements, then remove the release directory and rerun `package.sh prepare` and `release.sh`.
- **Broken package/ZIP:** delete the `.pkg`, ZIP, appcast and `sparkle-receipt.plist` from the release directory and rerun `release.sh`; it rebuilds and re-signs the package from the stapled app.
- **Package signer or embedded tool rejected:** check that `INKFLOW_INSTALLER_IDENTITY` names the Developer ID Installer certificate and `INKFLOW_SIGN_IDENTITY` the Application one ([configuration.md](configuration.md)), delete the `.pkg` and rerun.
- **Notes edited after the package was built:** the notes are frozen into the `.pkg` (its welcome page), so delete the `.pkg` and rerun `release.sh`.
- **Tag exists on another commit / origin/main diverged:** stop and ask the user. Never force-push or move a published tag.
- **Local release after a CI draft:** the draft's assets carry another build, so `release.sh` stops at its asset check. Delete those assets (`gh release delete-asset`) and rerun.
