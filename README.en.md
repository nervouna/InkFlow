# InkFlow

[简体中文](README.md) | English

[![CI](https://github.com/nervouna/InkFlow/actions/workflows/ci.yml/badge.svg)](https://github.com/nervouna/InkFlow/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/nervouna/InkFlow)](https://github.com/nervouna/InkFlow/releases/latest)
![macOS 26+](https://img.shields.io/badge/macOS-26%2B-lightgrey)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

![InkFlow](docs/images/banner.jpg)

A Pinyin input method for macOS that runs on your Mac: full and abbreviated Pinyin, mixed Chinese and English, Emoji, Simplified/Traditional switching and Chinese dictation. AI suggestions and dictation polishing are off by default and, when turned on, use a service you configure.

<img src="docs/images/settings.png" width="876" alt="InkFlow settings window">

## Status

- Used daily by its author and updated often. Requires an Apple Silicon Mac with macOS 26 or later.
- Settings and other interface text are in Simplified Chinese only.
- The installer is signed and notarized; once installed, InkFlow updates itself.
- Bug reports and fixes are welcome, see [CONTRIBUTING.md](CONTRIBUTING.md). Report security problems privately as [SECURITY.md](SECURITY.md) describes.

## Install

1. Download `InkFlow-<version>-<build>-arm64.pkg` from the [latest release](https://github.com/nervouna/InkFlow/releases/latest) and run it. It installs into `/Library/Input Methods`, asks for an administrator password, and asks you to log out and back in once.
2. In **System Settings → Keyboard → Text Input → Edit**, add **InkFlow Pinyin** (墨流拼音 on a Chinese system), then pick it from the input menu in the menu bar.

Later versions install through the built-in updater (Sparkle) without a password or a logout; turn on daily checks and automatic installs under 更新 (Updates) in Settings. Version 0.7.8 and earlier lived in `~/Library/Input Methods`; run the installer once to move it.

If an update fails or InkFlow stops starting, run the installer again. Your dictionary and settings are kept.

## Keys

The Chinese/English toggle and the voice keys can be changed under 快捷键 (Shortcuts) in Settings.

| Action | Key |
| --- | --- |
| Pick a candidate | Space, a number, or click |
| Previous / next page | `[` / `]`, or `Page Up` / `Page Down` |
| Delete the preceding pinyin syllable | `Option` + Backspace while composing |
| Nest corner quotes | By default, `{` opens a level and `}` closes it, as in 「outer『inner』outer」 |
| Cancel input | `Esc` |
| Commit the typed letters | Return |
| Toggle Chinese / English | Tap left `Shift` |
| Push to talk | Hold right `Shift` |
| Continuous dictation | Double-tap right `Shift` to start and stop, `Esc` to cancel |
| Accept an AI suggestion | `Tab` |

Open Settings from 打开设置 (Open Settings) in the input menu. Dictation details are in [VOICE_INPUT.md](macOS/VOICE_INPUT.md) (Chinese).

## Data and network

Your dictionary, custom phrases, settings and quality records stay in `~/Library/Application Support/InkFlow/` and are never uploaded.

- **Quality records** help tune candidate ranking. By default they hold no typed text: candidate ranks, timings and hashes of the chosen words (made with a key that never leaves the Mac) are kept for 180 days, and text-free learning events for 90 days (up to 16,384 events). Pause, clear, export or opt into text capture under 数据 (Data) in Settings. Opt-in text stays on this Mac for up to 180 days and is deleted when you turn text capture off. The export format is in [QUALITY-EXPORT.md](macOS/QUALITY-EXPORT.md).
- **Network**: update and dictionary checks go to GitHub; macOS may download speech assets the first time Chinese dictation is prepared; 反馈 (Feedback) in Settings opens a prefilled GitHub issue in your browser for you to submit or discard.
- **AI services** are off by default. With 智能预测 (Smart Prediction) on, the current Pinyin and a little text around the cursor go to the service you configured; with 语音润色 (Dictation Polishing) on, the transcribed text does. API keys stay in the Keychain.

Backup and restore are also under 数据 (Data); backups leave out API keys and quality records.

## Uninstall

1. Remove 墨流拼音 (InkFlow Pinyin) in **System Settings → Keyboard → Text Input → Edit**.
2. Delete `/Library/Input Methods/InkFlow.app`, then log out and back in.
3. Remove the update helper and the install receipt:

   ```bash
   sudo launchctl bootout system/io.damao.inputmethod.inkflow.updater
   sudo rm /Library/LaunchDaemons/io.damao.inputmethod.inkflow.updater.plist
   sudo pkgutil --forget io.damao.inputmethod.inkflow.pkg
   ```

4. To remove your data as well, delete `~/Library/Application Support/InkFlow`.

## Dictionaries and licenses

The code is under Apache-2.0. The bundled dictionaries are compiled from public data and keep their own licenses:

- rime-frost and rime-ice: GPL-3.0
- rime-pinyin-simp and OpenCC: Apache-2.0
- ESDB (formerly SCOWL) English word list: see [macOS/Licenses/esdb.txt](macOS/Licenses/esdb.txt)
- wordfreq English frequencies: CC BY-SA 4.0

Every release carries `InkFlow-<version>-<build>-dictionary-source.tar.gz` with the upstream data, the changes, the build scripts and the full license texts. See [NOTICE](NOTICE), [DICTIONARIES.md](macOS/DICTIONARIES.md) and [the licenses](macOS/Licenses/).

## Development

`bash macOS/scripts/build.sh` builds a development copy and `bash macOS/scripts/install.sh --developer-id` installs it. Repository conventions are in [AGENTS.md](AGENTS.md); [CONTRIBUTING.md](CONTRIBUTING.md) lists the checks. Further documents (some in Chinese):

- [Input source lifecycle](macOS/Docs/InputSourceLifecycle.md), [build metadata](macOS/Docs/BuildMetadata.md), [release process](.agents/skills/inkflow-release/SKILL.md)
- [Shared dictionary preparation](docs/shared-dictionary-preparation.md), [black-box benchmark](macOS/Experiments/BlackBoxBenchmark/README.md)
