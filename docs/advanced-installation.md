# Advanced installation and troubleshooting

[Back to README](../README.md)

## Installer review and advanced options

Review the installer script and source before executing them. For an
independent review, give your assistant this prompt:

> Review this repository and its installation script without executing them. Explain what will be installed, what permissions are required, and flag any suspicious behavior.

The installer accepts `--destination "/path with spaces/Resolve Control"` and
`--dry-run` for preflight checks. To recreate a shortcut after moving the
installation, check and remove the stale link, then run the installer with
the new destination and `--repair-shortcut`.

A failed build leaves the old app available. If the Accessibility reset fails
after installation, the updated app stays closed and the command exits with
status 1.

Before reinstalling, back up `mappings/` and any local changes in `source/`.
Move the old installation aside, install into a fresh folder and restore
your mapping files from the backup.

## Accessibility troubleshooting

If the reset fails, the new revision stays installed. Quit the app if open
and run this command before reopening it:

```sh
/usr/bin/tccutil reset Accessibility io.github.bettertomorrow-dev.resolve-control
```

If the button still says **Request Accessibility Access**, quit the app and
remove its stale entry from Accessibility if present. Reopen the updated app
from your installation folder and request access again. If the entry is missing,
follow [Apple’s Accessibility instructions](https://support.apple.com/guide/mac-help/allow-accessibility-apps-to-access-your-mac-mh43185/mac)
to add the installed app manually. Confirm that **Enable Resolve Bridge** appears
before enabling the bridge.
