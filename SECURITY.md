# Security policy

InkFlow is an input method: it sees every key typed into every app while it is selected. Its installer runs as root and leaves a root update helper (`io.damao.inputmethod.inkflow.updater`) that installs new versions. It downloads updates and dictionaries, keeps API keys in the Keychain, and stores quality records on disk. A flaw in any of these can expose what people type or give an attacker code running as root.

## Reporting a vulnerability

Report privately through **Security → Report a vulnerability** on this repository, or directly at <https://github.com/nervouna/InkFlow/security/advisories/new>. Please do not open a public issue.

Include the steps to reproduce, your macOS version, and the InkFlow release or commit. You will get an answer within a week. Fixes land on `main` and ship in the next release; older releases are not patched.

## In scope

- Typed text, candidates or cursor context leaving the Mac other than as [README.md](README.md) describes, or reaching another user or process
- The installer, the update helper or the update download accepting a package that is not a signed InkFlow release, or running anything else as root
- Dictionary or update downloads that can change behavior beyond the data they carry
- API keys or quality records readable by other users, or written somewhere other than documented
- Text the input method inserts into an app without the user choosing it

## Out of scope

- Data sent to an AI service you configured, once you turned that feature on
- Attacks that need an administrator account or physical access to an unlocked Mac
- Problems in macOS, Sparkle, Rime or the upstream dictionaries themselves; report those upstream
- Ranking mistakes and other bugs with no security effect; open an issue instead
