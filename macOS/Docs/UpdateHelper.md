# Root update helper

`InkFlow.app/Contents/MacOS/InkFlowUpdater` installs a newer signed InkFlow over the installed copy without a password.
The installer package registers it as a LaunchDaemon. It is signed, notarized, updated and removed with the app. Nothing
runs between updates: launchd starts it on the first message to its Mach service, and it exits after that request was
answered or after a minute without one. The decision record is [#323](https://github.com/nervouna/InkFlow/issues/323).

## Parts

- `InkFlowUpdate` (`macOS/Updater/InkFlowUpdate`): `IFUpdaterProtocol`, the production constants (`IFUpdateProduction`),
  the installation (`IFUpdateInstallation`), the session steps (`IFUpdateSessions`) and the XPC object (`IFUpdaterService`).
  It depends on `InkFlowInputSources` and system frameworks only.
- `InkFlowUpdater` (`macOS/Updater/InkFlowUpdater`): the entry points. With no argument it is the daemon and refuses to
  run as anyone but root. `--quit` and `--start` are the session steps and refuse to run as root.
- `macOS/Package/io.damao.inputmethod.inkflow.updater.plist`: label, program path, Mach service and
  `AssociatedBundleIdentifiers`. No `RunAtLoad`, `KeepAlive` or log paths. If it ever must change, that release needs the
  package. `postinstall` installs it to `/Library/LaunchDaemons` (`root:wheel`, 644) after the swap and before
  `--finish-update`, then runs `launchctl bootout` (may fail) and `launchctl bootstrap system`. A failed load is
  logged and does not fail the package. `install.sh` does not install it.
- `macOS/Tests/UpdaterTests`: `test.sh updater`. It signs fixture apps ad hoc, uses a throwaway Ed25519 key and runs
  as a normal user on fixture folders with a second group of its own user in place of `wheel`.

The only method is `install(_:signature:reply:)`: an open archive and its EdDSA signature. `nil` means installed, a
string is the reason for the failure. The Mach service, the launchd label and the plist name are all
`io.damao.inputmethod.inkflow.updater`. The listener accepts only a caller that satisfies the Developer ID
requirement with InkFlow's identifier. The client must not check the helper's signature: after the swap the helper's
code has moved on disk and its reply would fail the check. Only root can register a name in the system domain.

## Order of an installation

A failure at any step ends the request with nothing changed except the staging folder, which is always removed.

1. The handle must be a regular file of at most 256 MB (`fstat`). It is read once into memory.
2. The EdDSA signature is checked over those bytes, with `SUPublicEDKey` from the installed app. Nothing is written
   before this.
3. `/Library/Application Support/io.damao.inputmethod.inkflow.updater` is created with mode 700. A leftover is
   removed first. The bytes are written there and extracted with `/usr/bin/ditto -x -k --norsrc`. `ditto` restores ACLs, setuid bits and extended
   attributes from the archive, and the code signature covers none of them, so `--norsrc` drops the ACLs and
   extended attributes.
4. `InkFlow.app` must be a real directory, not a symlink. Everything in it becomes `root:wheel` (`chown -R`), then setuid, setgid and group and
   other write bits are removed (`chmod -R ug-s,go-w`, which also covers a setuid bit the extraction kept). `ditto` run by root gives files the user ID stored in the
   archive, so without this the installed app would belong to a normal user.
5. `SecStaticCodeCheckValidity` with strict validation, all architectures and nested code, against: Apple-issued
   Developer ID Application certificate, team `T7976FL2LP`, identifier `io.damao.inputmethod.inkflow`.
6. `CFBundleVersion` of the extracted app must be an integer above that of the installed app.
7. The users running `/Library/Input Methods/InkFlow.app/Contents/MacOS/InkFlow` are found by executable path.
8. InkFlow is quit in each of their sessions. If one refuses, nothing is replaced, the sessions already stopped are
   started again and the request fails.
9. One `renameatx_np(RENAME_SWAP)` replaces the app. If it fails, the stopped sessions are started again.
10. InkFlow is started in those sessions. This also quits a process macOS started from the old copy in between. A start
    that fails is logged and does not undo the swap.

The session steps run as the user through `launchctl asuser <uid> sudo -u '#<uid>' -H <helper> --quit` or `--start`, with
the helper inside the installed app. Root uses only the exit status and kills a step after 30 seconds. The paths, the
owner, the requirement and the session steps are parameters of `IFUpdateInstallation`; the daemon passes only
`IFUpdateProduction`.

## Threat model

Protected: root on the Mac, and the rule behind #312 that only an administrator can change what is in
`/Library/Input Methods`, which is why macOS sends keys to InkFlow during Secure Input. Trusted: root and whoever holds
both InkFlow signing keys (Developer ID and Sparkle's EdDSA key). Both keys are in the GitHub `release` environment, so
that includes everyone who can change `main` and run the release workflow. Not trusted: every process that runs as a
user, including InkFlow itself, the network, the feed and the release downloads.

| Attack | What stops it |
| --- | --- |
| A user process asks for an install | It can cause only the installation of a newer InkFlow release. The connection requires InkFlow's own signature |
| It sends its own or a modified archive | The EdDSA signature over the whole archive is checked first, with the key from the installed, root-owned app |
| It changes the file between check and swap | The bytes are read once, checked, and extracted in a folder only root can enter |
| It replays an older signed release | The build number must be higher than the installed one, read from the extracted app under its signature |
| It picks another app, path or feed | The target and staging folder are constants. The feed gives a download address and a signature only |
| One stolen key | Both are needed: the app must satisfy the Developer ID requirement with its seal intact. What the seal does not cover (owner, modes, ACLs) is set by the helper, not by the archive |
| A new app a user could change | Everything is made `root:wheel` without group and other write before the code check and the swap |
| Symlinks in shared folders | `/Library`, its `Application Support`, `Input Methods` and `LaunchDaemons` are writable by root only |
| Influence through the session steps | They run as the user. Root uses only the exit status and a 30 second limit |
| Injection into the helper | Hardened runtime, no entitlements, system libraries only (`check-bundle.sh`), environment from launchd |

Accepted: a user process can keep updates from installing, also for other accounts, by keeping InkFlow from quitting.
A process with InkFlow's signature can choose the moment, so the gap can be forced while someone types. Notarization
is not checked again. Refusing to quit can be repeated while an update is pending, and each attempt interrupts
InkFlow in the sessions that were asked first, for up to 30 seconds. An open file on a volume that stopped answering
keeps the helper busy until the Mac restarts. A development build with a higher build number than the next release is not updated by it.

## Not checked

Several accounts logged in at once: the code quits and starts InkFlow once per user found, and the tests use stand-in
steps. The owner's Mac has one account. The real package, the real daemon and a real update run together with the app
side, not in `test.sh`.

## Looking at it

```sh
sudo launchctl print system/io.damao.inputmethod.inkflow.updater
log show --last 1h --predicate 'subsystem == "io.damao.inputmethod.inkflow" AND category == "updater"'
```

`launchctl print` shows the job as not running between updates. The log has one line per step and per refusal.
