# Resolve Control

![Resolve Control, BYOD setup prototype for DaVinci Resolve. A Traktor Kontrol S2 Mk3 over a Resolve timeline.](docs/assets/resolve-control-header.png)

We spent so long making the video that we accidentally built version 2 before posting it. The new version is even better: Hammerspoon is no longer required.

The video shows the [original Hammerspoon prototype](https://github.com/bettertomorrow-dev/Resolve-Control/tree/d354f036a2deb00b00ae1f6a53e019e88a265f48).
The current app learns MIDI controls and sends assigned shortcuts through its
built-in **Resolve Bridge**.

## Install on macOS

You need Git and Swift from Xcode Command Line Tools or Xcode. For live
shortcuts, connect a CoreMIDI controller and open DaVinci Resolve.

Paste this command into Terminal.

```sh
( installer=$(mktemp -t resolve-control-install) && trap 'rm -f "$installer"' EXIT && curl -fsSL "https://raw.githubusercontent.com/bettertomorrow-dev/Resolve-Control/main/install.sh" -o "$installer" && /bin/zsh "$installer" )
```

The installer shows the selected commit and installation path. Press Return to
confirm. The default folder is `~/Resolve Control`. The app builds locally
and the installer can add a shortcut in `~/Applications`. No sudo is needed.

## Map a control and test it in Resolve

1. Connect your controller. For the Traktor S2 Mk3, hold the left **FLX** button while connecting USB and look for the green pad flash. [Native Instruments instructions](https://support.native-instruments.com/support/solutions/articles/69000879412-traktor-switching-your-kontrol-s2-mk3-to-midi-mode)
2. Open **Resolve Control.app** and choose your device. Operate a button or jog. Its row appears in **MIDI Controls**. Click its name to edit it.
3. In **Resolve Mappings**, open the row’s **…** menu. Choose **Assign Shortcut…**, press the shortcut, click **Apply**, then click **Save Config**.
4. Open a copy of your timeline in Resolve. In Resolve Control, click **Enable Resolve Bridge…** and confirm. If macOS asks for Accessibility, grant it to the installed **Resolve Control** app, then enable the bridge again. If the prompt repeats, quit and reopen that same bundle.
5. Bring Resolve to the foreground, focus the copied timeline, and operate the mapped control. Click **Stop Resolve Bridge** or quit Resolve Control when done.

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

Quit Resolve Control and run `./update.sh` from the installation folder.
It shows the available revision and asks before building. Updates leave
`mappings/` in place. The command-line updater is the current update workflow.

<details>
<summary>Review or pin a version, repair a shortcut, and check updates</summary>

For an audit, choose a full commit ID from the stable `main` history and review
the installer, build launcher and Swift files at that revision.

```sh
commit=PASTE_REVIEWED_40_CHARACTER_COMMIT_ID_HERE
installer=$(mktemp -t resolve-control-install)
curl -fsSL "https://raw.githubusercontent.com/bettertomorrow-dev/Resolve-Control/$commit/install.sh" -o "$installer" && less "$installer"
# After reviewing the script and source
/bin/zsh "$installer" --commit "$commit"
rm -f "$installer"
```

The installer accepts `--destination "/path with spaces/Resolve Control"` and
`--dry-run` for preflight checks. To recreate a shortcut after moving the
installation, check and remove the stale link, then run the installer with
the new destination and `--repair-shortcut`.

`update.sh --check` reports `latest` or `update_available` without fetching.
`--check-details` shows the installed and remote commits. To apply a reviewed
update, quit the app and run `update.sh --apply <remote-commit>`. The updater
requires a clean checkout and a fast-forward. A failed build leaves the old
app available.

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
Previously saved wrapped jogs still use their position and step settings.

Imported touch bindings still hold their key until touch-up, focus loss,
disconnect or Stop. Returning to Resolve after focus loss requires a fresh
touch-down. Existing rotation mappings that depend on a held touch still work.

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

New v2 files require `deviceType: "midi"`. The `uid` identifies a CoreMIDI
endpoint and `gestures[].midi` describes its MIDI input. A future gamepad type
can use its own identifier and input format with the same physical controls,
gestures and bindings. This release rejects unsupported types.

The reader accepts private v2 files made before this field existed as MIDI.
Saving one writes the discriminator.

A physical control can own several gestures and may have a detected MIDI
`type`. Rename changes its label and keeps its ID. Each gesture has a stable ID and a MIDI recognizer. A binding maps that
ID to a shortcut with `key`, `mods`, optional `label` and optional macOS
`keyCode`. A gesture without a binding appears as **Unassigned**.

New note presses accept any positive velocity. A release recognizes note-off
and note-on with velocity zero. A touch recognizer
includes `midi.release` and uses its binding as a held key. An imported gated jog
retains its legacy touch gesture ID in `legacyWhileHeld`. A wrapped jog uses
address bytes and `midi.wrap` with `direction` (-1 or 1), `modulus` and
`maxDelta`. The two directions share their limits and position. The first
position sets the baseline. A step above the limit moves the baseline only.

A future contract may define a gesture-level `condition` that references a held
action while `midi` describes the primary gesture. This release rejects files
with that reserved field. The editor creates individual actions.

#### Import a v1 mapping

Copy the v1 `device-<uid>.json` into the candidate's `mappings/` directory.
Connect and select the matching MIDI input. Mapper loads that copy if a v2
file is absent. Click **Save Config** to create `device-<uid>.v2.json`. Mapper leaves
the v1 file intact and uses the v2 file on subsequent launches. An invalid v2
file blocks loading so an older configuration cannot start by accident.

Run `./"MIDI Mapper.command" --self-test` from the checkout for the native
tests. The bridge tests use a fake key sink.
