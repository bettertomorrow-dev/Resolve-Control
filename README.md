# Resolve Control

![Resolve Control, BYOD setup prototype for DaVinci Resolve. A Traktor Kontrol S2 Mk3 over a Resolve timeline.](docs/assets/resolve-control-header.png)

We spent so long making the video that we accidentally built version 2 before posting it. The new version is even better: Hammerspoon is no longer required.

Resolve Control learns MIDI controls and sends assigned shortcuts through its
built-in **Resolve Bridge**.

## Install or update on macOS

You need Git and Swift from Xcode Command Line Tools or Xcode. For live
shortcuts, connect a CoreMIDI controller and open DaVinci Resolve.

Quit Resolve Control if it is running. Paste this command into Terminal for both installation and updates.

```sh
curl -fsSL https://raw.githubusercontent.com/bettertomorrow-dev/Resolve-Control/main/install.sh | zsh
```

The installer follows the shortcut in `~/Applications` to suggest a verified
installation folder. Otherwise it suggests `~/Resolve Control`. Press Return
to accept the suggested folder, or type the path to your installation.
For a new installation, review the commit and path and press Return. The
installer builds locally and offers a shortcut in `~/Applications`. No sudo
is needed. For an existing installation, review the changes and press Return
to update or type `n` to cancel. An occupied folder without a matching installation is rejected.

## Map a control and test it in Resolve

1. Connect your controller. For the Traktor S2 Mk3, hold the left **FLX** button while connecting USB and look for the green pad flash. [Native Instruments instructions](https://support.native-instruments.com/support/solutions/articles/69000879412-traktor-switching-your-kontrol-s2-mk3-to-midi-mode)
2. Open **Resolve Control.app** and choose your device. Operate a button or jog. Its row appears in **MIDI Controls**. Click its name to edit it.
3. In **Resolve Mappings**, open the row’s **…** menu. Choose **Assign Shortcut…**, press the shortcut, click **Apply**, then click **Save Config**.
4. Open a copy of your timeline in Resolve. Follow the bridge button states below to enable shortcuts.
5. Bring Resolve to the foreground, focus the copied timeline, and operate the mapped control. Click **Stop Resolve Bridge** or quit Resolve Control when done.

### Resolve Bridge and Accessibility

You can check all three states without a controller or saved mapping.

| Button | What to do |
| --- | --- |
| **Request Accessibility Access** | Click to open the macOS prompt. Allow **Resolve Control** in **System Settings → Privacy & Security → Accessibility**, then return to the app. The bridge stays off. |
| **Enable Resolve Bridge** | The running app has access. Click and confirm to start the bridge. |
| **Stop Resolve Bridge** | The bridge is on. Click to stop it. |

Learning controls and saving mappings require no Accessibility grant. The
bridge starts off and sends shortcuts only while DaVinci Resolve is active.
It cannot tell which panel or timeline has focus. Disconnecting stops the bridge
and releases any held keys.

Both tabs use the device selected in the header. Each device has its own file
in `mappings/`. **Clear Shortcut** keeps the gesture as **Unassigned**.
**Remove Control…** in **MIDI Controls** removes the control and its assignments
after confirmation. The event recorder is available under
**Resolve Control → Signal Recorder**.

## Update

Run the [same Terminal command](#install-or-update-on-macos) and select the
same folder. This downloads the current installer each time. Updates keep
`mappings/` in place and require a clean source checkout and a fast-forward.

Each build has a new ad-hoc signature. macOS can show an enabled entry for
the previous build while denying access to the new one. After installing a
new revision, the updater resets Accessibility for Resolve Control only,
then opens the app. Click **Request Accessibility Access**, grant access
manually, then click **Enable Resolve Bridge**. Checks, cancelled or failed
installations, ordinary launches and already-current updates skip the reset.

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

<details>
<summary>Review the installer and advanced options</summary>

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

We distribute source builds while we lack an Apple Developer membership for
notarized downloads. [Support the project](https://litvinovich.dev/donate/).

</details>

## What has been checked

The native bridge delivered shortcuts from a Traktor Kontrol S2 Mk3 to
DaVinci Resolve in a manual test on Apple silicon with macOS 26.5.2. That live
test preceded the bundle rename and final icon. The renamed build passed
the isolated installer, signature and Swift checks. Live delivery on the
final bundle and testing on other Macs, macOS versions and controllers are
still open.

## Detect control type

A new Control Change row starts with an unknown type. Click **Detect** and move
only that control in both directions. Sweep faders and bounded knobs through
their full range. Turn endless encoders several steps each way. Apply a proposed
type or retry if the sample is inconclusive.

For a detected relative encoder, Mapper lists observed values from both
directions in **Resolve Mappings**. Assign each gesture separately. The
absolute classification leaves existing assignments and MIDI matching intact.
To open the built-in synthetic mapping demo from an installed copy, run
`open -n "./Resolve Control.app" --args --mapping-demo` from its installation
folder. This mode does not open MIDI, write mappings or deliver shortcuts.

### JSON contract v2

The installed app stores each MIDI endpoint in `mappings/device-<uid>.v2.json`.
Mapper checks both the CoreMIDI UID and display name before loading a file.
For a separate test directory, pass `--mappings-directory "/absolute/path/to/test mappings"`
to the app or checkout launcher.

```json
{
  "version": 2,
  "deviceType": "midi",
  "uid": 123,
  "device": "Example MIDI controller",
  "physicalControls": [{"id": "pad-1", "label": "Play pad"}],
  "gestures": [
    {"id": "pad-1-press", "controlID": "pad-1", "label": "Press", "midi": {"bytes": [144, 1, 127]}},
    {"id": "pad-1-release", "controlID": "pad-1", "label": "Release", "midi": {"bytes": [128, 1, 0]}}
  ],
  "bindings": {"pad-1-press": {"key": "space", "mods": [], "label": "Play"}}
}
```

The `deviceType` is `"midi"`. The `uid` identifies a CoreMIDI endpoint and
`gestures[].midi` describes its MIDI input.

A physical control can own several gestures and may have a detected MIDI
`type`. Rename changes its label and keeps its ID. Each gesture has a stable ID and a MIDI recognizer. A binding maps that
ID to a shortcut with `key`, `mods`, optional `label` and optional macOS
`keyCode`. A gesture without a binding appears as **Unassigned**.

New note presses accept any positive velocity. A release recognizes note-off
and note-on with velocity zero. A touch recognizer
includes `midi.release` and uses its binding as a held key. A wrapped jog uses
address bytes and `midi.wrap` with `direction` (-1 or 1), `modulus` and
`maxDelta`. The two directions share their limits and position. The first
position sets the baseline. A step above the limit moves the baseline only.

Run `./"MIDI Mapper.command" --self-test` from the checkout for the native
tests. The bridge tests use a fake key sink.
