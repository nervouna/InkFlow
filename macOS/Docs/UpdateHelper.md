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

## App side

Sparkle keeps the feed, the schedule, the version comparison, skipped versions and its windows, and never installs.
`IFHelperUpdates` (`InkFlowCore`) decides what to download, when to send and what a failure does. `macOS/App/main.swift`
only connects it to Sparkle and hands `askHelper` the privileged Mach service connection. Everything below is
injected, so `test.sh settings` runs it without Sparkle, the network or launchd.

- **Automatic.** `updater(_:shouldProceedWithUpdate:updateCheck:)` throws for every background check while
  `自动下载并安装更新` is on, so Sparkle shows nothing and downloads nothing. Its `didAbortWithError` for that throw
  is not logged as a failure. `IFUpdateDownloader` fetches the archive off the main thread. A finished download goes
  to `IFUpdateIdleInstaller`; at the idle moment, with the toggle still on, the open file and the feed item's
  `sparkle:edSignature` go to the helper. A download being fetched or waiting is not fetched again by the next
  check, and a different version replaces it. A failed download is logged, dropped without a window and downloaded
  again by the next daily check. A refusal or a missing helper is logged too, and the next daily checks do not
  download that version again. Both leave an `IFUpdateProblem` in `IFUpdateProblemStore` (one JSON value under
  `updateProblem` in `UserDefaults`), which `IFUpdaterAccess` shows in 「设置 → 更新」 with the date, the message and
  a link to the release page. It is hidden once a download finishes, an install succeeds or InkFlow runs a build at
  least as new as the version. Just before the file is sent, the same problem with the refusal text is stored under
  `updateSent`, without telling the window. The helper quits InkFlow and usually answers nobody: the next start moves
  `updateSent` to `updateProblem`, which shows nothing if the app is now the new build and the refusal if the previous
  app is back or the swap failed, and the version is not downloaded again in the background. A reply while InkFlow
  still runs replaces it, and a newer version or a click on Install is still tried. Whether a background check hands
  over is decided in `mayPerform`, before the feed is fetched, because Sparkle picks its own driver at that moment and
  a toggle switched off meanwhile must not let it install. Choosing Skip in Sparkle's window drops a matching download
  that was not sent.
- **By hand.** A subclass of `SPUStandardUserDriver` turns an Install click in Sparkle's window into `.dismiss`,
  then shows Sparkle's progress window for our download and sends the file at once. A waiting automatic download of
  the same version is used instead of a new one. A failure appears in Sparkle's error window, opened from
  `RunLoop.main.perform` because the alert is modal: the helper does not answer
  (`更新助手没有响应，请重新运行墨流的安装包。`), it refuses (`更新没有安装，墨流保持原样。`), or the download fails
  (the system's text). Cancel in the progress window stops the download. Until then `立即检查更新…` only brings that
  window forward, because another check would clear Sparkle's shared cancel handler. Once the file is complete and
  sent, the window switches to Sparkle's extracting text, which disables Cancel until the helper quits InkFlow.
- **The file.** The downloader opens it inside the session delegate and unlinks it at once, so nothing stays on disk
  after a quit. The read position is set to the start before each request.
- **XPC.** `askHelper` (`InkFlowCore`, `HelperConnection.swift`) takes the connection `main.swift` opens with
  `NSXPCConnection(machServiceName:options: .privileged)`, without a requirement on the helper. It is `nonisolated` and
  its handlers are `@Sendable`, because XPC calls them on a private queue; a main-actor handler traps there. Each answer
  is handed to the main queue once. The helper quits InkFlow first, so InkFlow usually ends before any reply. A lost
  connection counts as a failure only if InkFlow is still running to report it.
- **Diagnostics.** `update` events for the check (`sparkleCheck`), the download (`updateDownload`) and the
  installation (`updateInstall`), one correlation per update, no URL or signature. `updateInstall` `begin` is the
  last event of a normal update; the next start has the higher build. A failure is recorded only if the helper
  answers while InkFlow is still running. Anything later is in the helper's own log.

## Order of an installation

A failure at steps 1 to 9 ends the request with nothing changed except the staging folder, which is always removed.
If the new app starts in none of the sessions at step 10, the previous app is put back.

1. The handle must be a regular file of at most 256 MB (`fstat`). It is read once into memory.
2. The EdDSA signature is checked over those bytes, with `SUPublicEDKey` from the installed app. Nothing is written
   before this.
3. `/Library/Application Support/io.damao.inputmethod.inkflow.updater` is created with mode 700. A leftover is
   removed first. The bytes are written there and extracted with `/usr/bin/ditto -x -k --norsrc`.
4. `InkFlow.app` must be a real directory, not a symlink. Everything in it becomes `root:wheel` (`chown -R`), then
   setuid, setgid and group and other write bits are removed (`chmod -R ug-s,go-w`). `ditto` run by root restores the
   user ID, the modes, the ACLs and the extended attributes stored in the archive, and the code signature covers none
   of them. `--norsrc` drops the ACLs and extended attributes. `ditto --noacl` keeps the ACLs, and `chmod -R -N`
   follows symlinks out of the app.
5. `SecStaticCodeCheckValidity` with strict validation, all architectures and nested code, against: Apple-issued
   Developer ID Application certificate, team `T7976FL2LP`, identifier `io.damao.inputmethod.inkflow`.
6. `CFBundleVersion` of the extracted app must be an integer above that of the installed app.
7. The users running `/Library/Input Methods/InkFlow.app/Contents/MacOS/InkFlow` are found by executable path.
8. InkFlow is quit in each of their sessions. If one refuses, nothing is replaced, the sessions already stopped are
   started again and the request fails.
9. One `renameatx_np(RENAME_SWAP)` replaces the app. If it fails, the stopped sessions are started again.
10. InkFlow is started in each of those sessions, in order, and each result is logged. This also quits a process macOS
    started from the old copy in between. One session in which it starts proves the build: the request succeeds, and a
    failure in another session (a user who logged out, for example) is only logged. If there are sessions and it starts
    in none of them, the helper swaps the two apps back with the same call, then kills every process that runs the new
    copy (now in the staging folder) with `SIGKILL`, starts InkFlow in all those sessions again and fails the request
    with `build 7 did not start; the previous app is back`. The swap comes before the kill, so that macOS cannot start
    the new copy again in between. `SIGKILL`, because a copy that hangs before its event loop does not answer a normal
    quit. If the swap back fails, the new app stays, nothing is killed and the reply is `build 7 did not start and the
    previous app could not be put back: ...`. If the previous app does not start either, that is logged and nothing more
    is tried: there is no second swap. A start that fails after a declined quit or a failed swap is only logged.

The session steps run as the user through `launchctl asuser <uid> sudo -u '#<uid>' -H <helper> --quit` or `--start`,
with the helper inside the installed app. Root uses only the exit status and kills a step after 45 seconds (10 to stop
a stale copy, 15 to finish launching, 5 to stay alive, and a margin). `--start` opens the app and counts it as started
when the process has finished launching (`NSRunningApplication.isFinishedLaunching`, true once the app runs
`NSApp.run()`, after its recovery, engine setup and `IMKServer` creation) and has stayed alive for 5 more seconds. It
fails as soon as the process has exited or when the 15 seconds are over, polling every 100 milliseconds on the
suspending clock, so that a Mac that sleeps meanwhile does not use up the time. If the checked process fails, `--start`
looks once for another process at the target path and checks that one the same way, because macOS may start the new
copy by itself while the user types and the instance that was opened then exits. A hanging copy gets no second check.
The installer package uses `launchAndVerify` alone. The paths, the owner, the requirement and the session steps are
parameters of `IFUpdateInstallation`; the daemon passes only `IFUpdateProduction`.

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
| Influence through the session steps | They run as the user. Root uses only the exit status and a 45 second limit |
| A new copy that cannot start | The previous app is swapped back first, then the copy in the staging folder (root only) is killed |
| Injection into the helper | Hardened runtime, no entitlements, system libraries only (`check-bundle.sh`), environment from launchd |

Accepted: a user process can keep updates from installing, also for other accounts, by keeping InkFlow from quitting.
It can repeat this while an update is pending, and each attempt interrupts InkFlow for up to 45 seconds in the sessions
that were asked first. A process with InkFlow's signature can choose the moment, so the gap can be forced while someone
types. A user process that ends InkFlow during the 20 second check makes the helper put the previous app back, and the
previous app then reads whatever the new one already wrote to the user's data. A logout or an orderly restart during
the check does the same; a power loss keeps the new app. If the swap back fails, the previous app is deleted with the
staging folder. Only the `InkFlow` executable is killed, not a dictionary worker that it started. The rollback is done
by the helper of the installed version, so it protects updates from the first release that has it, not the update to
that release. An open file on a volume that stopped answering keeps the helper busy until the Mac restarts.
Notarization is not checked again. A development build with a higher build number than the next release is not
updated by it.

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
