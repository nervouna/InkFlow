# Linux release

Read before publishing a Linux release. It builds and drafts `linux-vX.Y.Z` independently of the macOS version.
Publishing is a user-authorized maintainer step like the macOS one in [SKILL.md](../SKILL.md).

1. **Draft.** Run **Linux Release** in GitHub Actions. The CI container uses Arch4Edu's import of the upstream
   generic Arch Linux ARM rootfs. On upload failure, rerun the failed job.
2. **Check.** For input-path changes, compare the previous published package and the draft on the same target using
   the [frontend latency probe](../../../../Linux/fcitx5/README.md#frontend-latency). While signed in, open the draft
   and follow its install instructions on an ARM64 Omarchy/Hyprland machine. Check that selecting InkFlow Pinyin and
   committing a candidate work.
3. **Publish without Latest.** After confirming the install, run the command the run summary prints. In the web
   editor, leave **Set as the latest release** unchecked.
4. **Check Latest.** `gh api repos/nervouna/InkFlow/releases/latest --jq .tag_name` must start with `v`.

A Linux release that becomes Latest breaks the macOS Sparkle feed, `releases/latest/download/appcast.xml`, which
resolves through Latest. It did from 2026-11-20 to 11-28. Restore it with `gh release edit v<stable> --latest`, using the
newest stable macOS tag.
