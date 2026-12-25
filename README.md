# Resolve Control

![Resolve Control, BYOD setup prototype for DaVinci Resolve. A Traktor Kontrol S2 Mk3 over a Resolve timeline.](docs/assets/resolve-control-header.png)

We spent so long making the video that we accidentally built version 2 before posting it. The new version is even better: Hammerspoon is no longer required.

The video shows the original Hammerspoon prototype. In the app, choose your MIDI
device, assign a shortcut, and turn on the built-in **Resolve Bridge** when
you're ready to test in DaVinci Resolve.

Resolve Control is an experimental macOS project for controlling DaVinci Resolve with external devices. It currently supports MIDI, with a demonstrated setup using the Traktor Kontrol S2 Mk3.

Gamepad support and a possible Salai integration are ideas for future exploration.

## Requirements

- macOS with Git and Swift from Xcode Command Line Tools or Xcode.
- A CoreMIDI controller and DaVinci Resolve for live shortcut delivery.

Resolve Control needs Accessibility only for live shortcuts. Learning controls
and saving mappings work without it. The bridge starts off. Click
**Enable Resolve Bridge…** to opt in. It sends keyboard events only while
DaVinci Resolve is the active app. Click **Stop Resolve Bridge** or quit Resolve Control
to end the session. If macOS asks for access, grant it to the installed
**Resolve Control** app in **System Settings → Privacy & Security → Accessibility**.
Return to Resolve Control and enable the bridge again. If it still asks after
the grant, quit and reopen that same app, then retry on a copied timeline.

The optional legacy Lua workflow requires Hammerspoon. It needs its own
Accessibility grant for live shortcuts.

## Install from source

We currently distribute Resolve Control as source code because we don't have an Apple
Developer membership to sign and notarize prebuilt macOS apps. If you'd like to support
the project and help us offer ready-to-install builds for everyone, [donations are very welcome](https://litvinovich.dev/donate/).

Paste this command into Terminal.

```sh
( installer=$(mktemp -t resolve-control-install) && trap 'rm -f "$installer"' EXIT && curl -fsSL "https://raw.githubusercontent.com/bettertomorrow-dev/Resolve-Control/main/install.sh" -o "$installer" && /bin/zsh "$installer" )
```

The installer selects the latest commit on `main` and shows its full ID and the
installation path. Press Return at `Install here? [Y/n]` to confirm. The build
uses that commit even if `main` advances while you confirm.

The installer offers `~/Resolve Control` and shows the exact path before asking
for confirmation. Enter an absolute or relative path, or enter `.` to use the
current folder. Choose a new or empty folder. For scripted path selection, pass
`--destination "/path with spaces/Resolve Control"`. Use `--dry-run`
with the same command to check dependencies without cloning or installing.
If a dependency is missing, follow the installer’s instructions and rerun it.
Homebrew is optional. The installer uses your existing developer tools and needs no sudo.

Open `Resolve Control.app` in Finder. The installer can also create a shortcut in
`~/Applications` if you opt in. It points directly to the real bundle. If you
move the installation, both the app and mappings move with it. Check the target
of the old shortcut and remove it if stale. Then run the downloaded installer with
`--destination "/new/path/Resolve Control" --repair-shortcut` to recreate it.
The installer keeps any existing app or link at that name. The real bundle lives at `mappings/.app/Resolve Control.app`. Keep your user data
in `mappings/` and use `source/` for the Git checkout. The Signal Recorder uses
`mappings/signals.local.json`. The mapping editor saves a separate JSON file
per MIDI input. An update of a prerelease install can retain its original
`MIDI Mapper.app` filename so existing shortcuts keep working. New installs
use `Resolve Control.app`.

### Review or pin a version

For a source audit, pick a full commit ID from the stable `main` history and
review that revision on GitHub, including the Swift files and build launcher.
Download the installer from the same commit, read it with `less`, then run it
with the reviewed commit ID.

```sh
commit=PASTE_REVIEWED_40_CHARACTER_COMMIT_ID_HERE
installer=$(mktemp -t resolve-control-install)
curl -fsSL "https://raw.githubusercontent.com/bettertomorrow-dev/Resolve-Control/$commit/install.sh" -o "$installer" && less "$installer"
# After reviewing the script and source
/bin/zsh "$installer" --commit "$commit"
rm -f "$installer"
```

## Update or reinstall

Quit Resolve Control, then run `./update.sh` inside the installation. It fetches
`main` from the checkout's origin and shows the commit IDs and changes before
asking to build. It builds and runs the Mapper self-test in a temporary directory.
A failed build or self-test leaves the old app and mappings in place. The updater
requires a clean, fast-forwardable checkout. Back up or stash local edits before
retrying. Updates run only when you call the script.

To reinstall, quit Resolve Control and back up your mappings and any local source changes.
Move the old Resolve Control folder aside, then run the installer again in its
parent folder. Restore your mapping JSON and any local bridge configuration from
the backup. Keep the backup until you verify the new installation. For removal,
stop any bridge session you started and move the installation to Trash. If you
created a shortcut in `~/Applications`, remove it only after checking its target.

### Check or approve an update from Terminal

Run `update.sh` by absolute path from the installation root. The current working
directory can be anywhere. Run checks in the background because Git contacts the
checkout's origin.

- `update.sh --check` writes exactly one line to stdout. Exit 0 means `latest` or
  `update_available`. Exit 1 means `error`. Read stderr for Git diagnostics.
  The check compares the installed checkout's HEAD with remote `main` without
  fetching or writing installation files. Availability can still depend on a
  clean checkout and a fast-forward.
- `update.sh --check-details` writes the installed and remote commit IDs on one
  line separated by a space. On error it writes `error` and exits 1. Use the
  two IDs to link to a GitHub comparison before asking for confirmation.
- After explicit confirmation, run `update.sh --apply <remote-commit>` with
  the full reviewed commit ID. Launch the updater as an independent process
  and quit the old Mapper so it cannot write during the update. The updater
  aborts if remote `main` has moved. It opens the new app after installation.
  A nonzero exit means the update failed. Show the command output and let the
  user reopen their existing app. An app launch failure after a successful
  install is reported on stderr and the new app can be opened manually.

Running `update.sh` without arguments asks for confirmation in Terminal.
Use the CLI for updates. This build has no updater menu.

## Set up Resolve Control on a Mac

1. Install Xcode Command Line Tools if `swiftc` is unavailable.
2. Connect your MIDI controller. For the Traktor S2 Mk3, hold **left FLX** while connecting USB and look for the green pad flash. [Native Instruments instructions](https://support.native-instruments.com/support/solutions/articles/69000879412-traktor-switching-your-kontrol-s2-mk3-to-midi-mode)
3. Open the installed **Resolve Control.app**. For development, run `./"MIDI Mapper.command"` in the checkout.
4. Choose your input under **Choose MIDI Device**. Operate the controller. **MIDI Controls** adds a row and counts messages for each control. The three most recently used controls stay highlighted. Click a name to edit it.
5. In **Resolve Mappings**, use the row’s **…** menu to assign or edit its shortcut. Click an assigned row’s **Mapping Label** cell to edit its label. Press the shortcut in the sheet, then click **Apply**. Click **Save Config** to save changes for the selected device.
6. On a copied Resolve timeline, close any active Hammerspoon MIDI bridge. In Mapper, click **Enable Resolve Bridge…** and confirm. If macOS asks for Accessibility access, grant it to **Resolve Control** and enable the bridge again.
7. Bring Resolve to the foreground and press the pad. Click **Stop Resolve Bridge** or quit Resolve Control to end the session.

Both tabs show the device selected in the header. Each device has its own file.
Different devices can use the same MIDI message and the same Resolve shortcut.

**Clear Shortcut** returns a gesture to **Unassigned**. To remove the physical control
and its shortcuts, choose **Remove Control…** from the row's **…** menu in
**MIDI Controls**. The app asks for confirmation before staging the removal.
Mapper asks about unsaved edits when you close the window or switch devices.
If the device disconnects, you can still save its edits. Save before enabling
the Resolve bridge.

Mapper sends shortcuts to the foreground Resolve process. It cannot identify the active panel or timeline. A disconnect stops the bridge and releases held keys. Reconnect the same MIDI endpoint, then enable the bridge again. This build routes one selected input at a time. Mapping files remain separate per input.

The older event recorder is available under **Resolve Control → Signal Recorder**. An existing verified Hammerspoon setup can still use its Lua mapping through the workflow below.

## Optional legacy Hammerspoon setup

Use `source/resolve-midi.lua` from the installation and keep your private Lua
mapping in `mappings/`. Pass its absolute path as the second argument to
`start()`. The Lua bridge can run with Resolve Control closed.

1. Open **Console** from Hammerspoon's menu when no other MIDI bridge session is active. Run these lines separately. Substitute the absolute path to the Lua file. These console commands leave your existing `init.lua` intact.

   ```lua
   resolveMidiTrial = dofile("/absolute/path/to/resolve-midi/resolve-midi.lua")
   print(hs.inspect(resolveMidiTrial.list()))
   ```

2. Run `resolveMidiTrial.capture("exact source name")`. Record presses, releases and both jog directions separately. Use these Hammerspoon fields for the mapping. Run `resolveMidiTrial.stop()` when done. [Hammerspoon MIDI API](https://www.hammerspoon.org/docs/hs.midi.html)
3. Copy `mapping.example.lua` to a new ignored file such as `mapping.trial.local.lua`. Keep your existing mapping intact. Replace the sample path in both commands below with your trial file's absolute path. Set `device` and add a single PLAY press binding. Leave the other binding lists empty and keep `verified = false`. Use the [setup prompt](SETUP-PROMPT.md) to turn captured events into bindings. Mapper's JSON is a reference for this step.
4. Run `resolveMidiTrial.start("dry", "/absolute/path/to/mapping.trial.local.lua")`. Confirm that pressing PLAY prints one `play` action. Check that release and hold add no actions. Run `resolveMidiTrial.stop()`.
5. Open Resolve on the **Edit** page with a disposable copy of a timeline. Click the timeline and manually verify the PLAY shortcut there. The bridge checks the active app. It cannot tell which timeline or panel has focus.
6. Grant **Hammerspoon** access in **System Settings → Privacy & Security → Accessibility** for the live test. Confirm with `hs.accessibilityState(false)` in its console. Capture and dry tests do not require this grant. [Hammerspoon Accessibility API](https://www.hammerspoon.org/docs/hs.html#accessibilityState)
7. Set `verified = true` for the one-action mapping. In the console run `resolveMidiTrial.start("live", "/absolute/path/to/mapping.trial.local.lua")`, then focus the test timeline. Verify PLAY starts and stops playback. Switch away and verify pressing PLAY has no effect on Resolve. Run `resolveMidiTrial.stop()` before returning to real work. Set `verified = false` again before adding controls.

For later controls, repeat dry and live checks on the copy. Jog should move the playhead by frames. Test split at the playhead and one-frame nudges with a selected clip and room on both sides. Verify all corresponding shortcuts in Resolve's **Keyboard Customization**.

To remove the console integration, run `resolveMidiTrial.stop(); resolveMidiTrial = nil`. For a persistent menu after testing, back up your Hammerspoon config and append the module load and `resolveMidiTrial.installMenu()` to it. Reload when idle. The menu starts off. **Включить** enables it and **Выключить** stops it. To remove it, stop it, remove only the added lines, and reload when idle.

## What has been checked

The S2 Mk3 setup supplied real MIDI events for the demonstrated workflow. On macOS 26.5.2 arm64, a fresh local build passed the Mapper self-test with synthetic events. `test.lua` passed against the Lua bridge with mocked MIDI, focus and keystrokes, including menu reconnect logic. Run it with `lua test.lua` or `luajit test.lua` if installed.

A clean Mac still needs an end-to-end pass through first launch, permissions, real MIDI capture and shortcut delivery on a copied timeline. Other controllers, macOS versions and physical KVM reconnect behavior are unverified here.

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
file is absent. Click **Save** to create `device-<uid>.v2.json`. Mapper leaves
the v1 file intact and uses the v2 file on subsequent launches. An invalid v2
file blocks loading so an older configuration cannot start by accident.

`mapping-preview.lua` also prefers v2 when both files exist. Start its dry
Hammerspoon preview with `dofile(pathToPreview).start(pathToMappings)` and
call `stop()` when done. Restart to reload files. The preview rejects ambiguous
device names because Hammerspoon's MIDI API does not expose CoreMIDI UIDs.
For live JSON mappings, use Mapper.

`migrate-mapping.lua` converts a trusted, already-loaded legacy mapping table,
with a separately chosen UID and display name. It returns a validated v1 table
for local JSON serialization and import. Use a copy of the input and keep both the Lua
mapping and any separate Mapper signal captures. Conversion groups legacy
bindings into named exact events, plus wrap and touch controls where present.
The existing Lua bridge remains available for the existing verified setup.

Run `./"MIDI Mapper.command" --self-test` for the native tests, plus
`lua test.lua` and `lua test-mapping-json.lua` for the Lua paths. Native bridge
tests use a fake key sink. Check real controller input, Accessibility and
shortcut delivery on a copied timeline before release.
