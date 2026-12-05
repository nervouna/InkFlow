# Input-source installation lifecycle

`InputSourceManager` keeps TIS references on the login session's main actor and exposes value
snapshots. Unconfirmed enablement or selection is reported after the new process is verified. The user can
finish in Keyboard Settings.

AppKit's process state can lag. Query existence with signal zero and accept only `ESRCH` as
fallback proof that it exited. Use the SDK's `4 * MAXPATHLEN` buffer size for `proc_pidpath`,
since its macro is unavailable in Swift. A prior installer may already have removed the old image.
Launch Services can then identify the original installed URL for a graceful quit.

The system can relaunch the old app between quit and swap.

Preinstall requests a graceful application shutdown through the lifecycle tool so the incumbent app can run its
termination handler. Installer refuses changes inside the staged bundle, so ownership (`root:wheel`, not group- or
other-writable) comes from the payload and the scripts only swap. The swap keeps the registered path continuously
present, which macOS 27's input menu requires, and the update never restarts the menu agent, because
restarting it can make the input menu disappear. `refresh-menu.sh` is a separate current-user diagnostic
for that agent.

Local update checks process and input-source observations in the real login session. It checks for
an installed-app replacement even when the helper exits before confirming success.

The package also registers a root update helper that swaps the app the same way; see [the update helper](UpdateHelper.md).

See [the packaging workflow](../DEVELOPMENT.md#building-the-installer-package) for the shell entry points.
