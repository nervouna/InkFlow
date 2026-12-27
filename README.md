# 墨流 InkFlow

简体中文 | [English](README.en.md)

[![CI](https://github.com/nervouna/InkFlow/actions/workflows/ci.yml/badge.svg)](https://github.com/nervouna/InkFlow/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/nervouna/InkFlow)](https://github.com/nervouna/InkFlow/releases/latest)
![macOS 26+](https://img.shields.io/badge/macOS-26%2B-lightgrey)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

![墨流 InkFlow](docs/images/banner.jpg)

在本机运行的 macOS 拼音输入法：全拼、简拼、中英混输、Emoji、简繁切换和中文语音听写。AI 输入建议与语音润色默认关闭，开启后使用你自己的服务。

<img src="docs/images/settings.png" width="876" alt="墨流设置窗口">

## 状态

- 作者每天在用，持续更新；需要 Apple Silicon Mac 和 macOS 26 或更新版本。
- 设置等界面只有简体中文。
- 安装包经过签名和公证，装好后通过内置更新升级。
- 问题和修复欢迎提交，见[参与开发](CONTRIBUTING.md)；安全问题请按[安全策略](SECURITY.md)私下报告。

## 安装

1. 从[最新版本](https://github.com/nervouna/InkFlow/releases/latest)下载 `InkFlow-<版本>-<构建号>-arm64.pkg` 并运行。它安装到 `/Library/Input Methods`，需要管理员密码，结束后注销并重新登录一次。
2. 在「系统设置 → 键盘 → 文本输入 → 编辑」中添加「墨流拼音」（英文系统显示 InkFlow Pinyin），再从菜单栏的输入菜单选中它。

之后的版本由内置更新（Sparkle）安装，不需要密码，也不需要注销；在设置的「更新」中可以开启每日检查和自动安装。0.7.8 及更早版本装在 `~/Library/Input Methods`，需要再运行一次安装包才能迁移到新位置。

更新失败或墨流不再启动时，重新运行一次安装包即可，个人词库和设置不受影响。

## 按键

中英切换和语音按键可以在设置的「快捷键」中修改。

| 操作 | 按键 |
| --- | --- |
| 选择候选 | 空格、数字或点击 |
| 翻页 | `[` / `]`，或 `Page Up` / `Page Down` |
| 删除光标前一个拼音音节 | 组字时按 `Option` + 退格 |
| 输入嵌套直角引号 | 默认用 `{` 逐层打开、`}` 逐层闭合，如「外『内』外」 |
| 取消输入 | `Esc` |
| 原样提交字母 | 回车 |
| 切换中文／英文 | 单击左 `Shift` |
| 按住说话 | 按住右 `Shift` |
| 连续听写 | 双击右 `Shift` 开始和结束，`Esc` 取消 |
| 采纳 AI 建议 | `Tab` |

设置从输入菜单的「打开设置」进入。语音的细节见[语音输入说明](macOS/VOICE_INPUT.md)。

## 数据与联网

个人词库、自定义短语、设置和质量记录都保存在 `~/Library/Application Support/InkFlow/`，不会上传。

- **质量记录**用来改进候选排序，默认不含输入文本：候选排名、操作时序和用本机密钥生成的选词哈希保留 180 天，不含文本的学习效果事件保留 90 天（最多 16,384 条）。在设置的「数据」中可以暂停、清除、导出，或另行开启文本记录。输入文本在本机最多保留 180 天，关闭文本记录时会删除。导出格式见[质量数据导出](macOS/QUALITY-EXPORT.md)。
- **联网**：检查版本更新和词库更新时访问 GitHub；首次准备中文语音识别时，系统可能下载识别资源；设置里的「反馈」会在浏览器中打开一个预填好的 GitHub issue，由你决定是否提交。
- **AI 服务**默认关闭。开启「智能预测」后，当前拼音和光标前后的少量文字会发送给你配置的服务；开启「语音润色」后，发送的是本次转写的文字。API Key 保存在钥匙串里。

备份与恢复也在「数据」中，备份不含 API Key 和质量记录。

## 卸载

1. 在「系统设置 → 键盘 → 文本输入 → 编辑」中移除「墨流拼音」。
2. 删除 `/Library/Input Methods/InkFlow.app`，然后注销并重新登录。
3. 移除更新助手和安装记录：

   ```bash
   sudo launchctl bootout system/io.damao.inputmethod.inkflow.updater
   sudo rm /Library/LaunchDaemons/io.damao.inputmethod.inkflow.updater.plist
   sudo pkgutil --forget io.damao.inputmethod.inkflow.pkg
   ```

4. 如果不再需要个人数据，删除 `~/Library/Application Support/InkFlow`。

## 词库与许可

代码采用 Apache-2.0 许可。内置词库由公开数据编译而成，保留各自的许可：

- 白霜拼音 rime-frost、雾凇拼音 rime-ice：GPL-3.0
- rime-pinyin-simp 与 OpenCC：Apache-2.0
- ESDB（原 SCOWL）英文词表：见 [macOS/Licenses/esdb.txt](macOS/Licenses/esdb.txt)
- wordfreq 英文词频：CC BY-SA 4.0

每个版本都附带词库源码包 `InkFlow-<版本>-<构建号>-dictionary-source.tar.gz`，包含上游数据、修改、生成脚本和许可证全文。详见 [NOTICE](NOTICE)、[词库说明](macOS/DICTIONARIES.md) 和[许可证](macOS/Licenses/)。

## 开发

`bash macOS/scripts/build.sh` 构建开发版，`bash macOS/scripts/install.sh --developer-id` 安装。仓库约定见 [AGENTS.md](AGENTS.md)，其余文档：

- [输入源生命周期](macOS/Docs/InputSourceLifecycle.md)、[构建元数据](macOS/Docs/BuildMetadata.md)、[发布流程](.agents/skills/inkflow-release/SKILL.md)
- [共享词库准备](docs/shared-dictionary-preparation.md)、[黑盒基准](macOS/Experiments/BlackBoxBenchmark/README.md)
