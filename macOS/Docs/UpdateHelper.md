# Root update helper

`InkFlow.app/Contents/MacOS/InkFlowUpdater` installs a newer signed InkFlow over the installed copy without a password.
The installer package registers it as a LaunchDaemon. The decision record is
[#323](https://github.com/nervouna/InkFlow/issues/323).

## Parts

- `macOS/Package/io.damao.inputmethod.inkflow.updater.plist`: if it ever must change, that release needs the package.

The Mach service, the launchd label and the plist name are all
`io.damao.inputmethod.inkflow.updater`. The client must not check the helper's signature: after the swap the helper's
code has moved on disk and its reply would fail the check. Only root can register a name in the system domain.

## App side

Sparkle keeps the feed, the schedule, the version comparison, skipped versions and its windows, and never installs.
`IFHelperUpdates` (`InkFlowCore`) decides what to download, when to send and what a failure does.

- **Automatic.** Just before the file is sent, an `IFUpdateProblem` with the refusal text is stored under
  `updateSent`, without telling the window. The helper quits InkFlow and usually answers nobody: the next start moves
  `updateSent` to `updateProblem`, which shows nothing if the app is now the new build and the refusal if the previous
  app is back or the swap failed. Whether a background check hands over is decided in `mayPerform`, before the feed is
  fetched, because Sparkle picks its own driver at that moment and a toggle switched off meanwhile must not let it
  install.
- **By hand.** A subclass of `SPUStandardUserDriver` turns an Install click in Sparkle's window into `.dismiss`,
  then shows Sparkle's progress window for our download and sends the file at once. Until then `立即检查更新…` only
  brings that window forward, because another check would clear Sparkle's shared cancel handler. A failure appears in
  Sparkle's error window, opened from `RunLoop.main.perform` because the alert is modal.
- **The file.** The downloader opens it inside the session delegate and unlinks it at once, so nothing stays on disk
  after a quit. The read position is set to the start before each request.
- **XPC.** `askHelper` (`InkFlowCore`, `HelperConnection.swift`) takes the connection `main.swift` opens with
  `NSXPCConnection(machServiceName:options: .privileged)`, without a requirement on the helper. It is `nonisolated` and
  its handlers are `@Sendable`, because XPC calls them on a private queue; a main-actor handler traps there. Each answer
  is handed to the main queue once. The helper quits InkFlow first, so InkFlow usually ends before any reply. A lost
  connection counts as a failure only if InkFlow is still running to report it.

## Order of an installation

The bytes are extracted with `/usr/bin/ditto -x -k --norsrc`. `ditto` run by root restores the user ID, the modes, the
ACLs and the extended attributes stored in the archive, and the code signature covers none of them. `--norsrc` drops
the ACLs and extended attributes. `ditto --noacl` keeps the ACLs, and `chmod -R -N` follows symlinks out of the app.

If the new app starts in none of the sessions, the helper swaps the two apps back, then kills every process that runs
the new copy (now in the staging folder) with `SIGKILL`. The swap comes before the kill, so that macOS cannot start the
new copy again in between. `SIGKILL`, because a copy that hangs before its event loop does not answer a normal quit.

Root kills a session step after 45 seconds (10 to stop a stale copy, 15 to finish launching, 5 to stay alive, and a
margin). `--start` polls on the suspending clock, so that a Mac that sleeps meanwhile does not use up the time. If the
checked process fails, `--start` looks once for another process at the target path and checks that one the same way,
because macOS may start the new copy by itself while the user types and the instance that was opened then exits.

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
