# Resolve Control

![Resolve Control, BYOD setup prototype for DaVinci Resolve. A Traktor Kontrol S2 Mk3 over a Resolve timeline.](docs/assets/resolve-control-header.png)

Resolve Control is an experimental macOS project for controlling DaVinci Resolve with external devices. It currently supports MIDI, with a demonstrated setup using the Traktor Kontrol S2 Mk3.

Gamepad support and a possible Salai integration are ideas for future exploration.

## Requirements

- macOS with Git and Swift from Xcode Command Line Tools or Xcode.
- A CoreMIDI controller and DaVinci Resolve for live shortcut delivery.

MIDI Mapper can learn controls, save shortcuts and run its native Resolve
bridge without Hammerspoon. Only live delivery needs Accessibility for MIDI
Mapper. The legacy Lua bridge requires Hammerspoon and its own Accessibility
grant for live delivery.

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

Open `MIDI Mapper.app` in Finder. The installer can also create a shortcut in
`~/Applications` if you opt in. It points directly to the real bundle. If you
move the installation, both the app and mappings move with it. Check the target
of the old shortcut and remove it if stale. Then run the downloaded installer with
`--destination "/new/path/Resolve Control" --repair-shortcut` to recreate it.
The installer keeps any existing app or link at that name. The real bundle lives at `mappings/.app/MIDI Mapper.app`. Keep your user data
in `mappings/` and use `source/` for the Git checkout. The Signal Recorder uses
`mappings/signals.local.json`. The mapping editor saves a separate JSON file
per MIDI input.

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

Quit MIDI Mapper, then run `./update.sh` inside the installation. It fetches
`main` from the checkout's origin and shows the commit IDs and changes before
asking to build. It builds and runs the Mapper self-test in a temporary directory.
A failed build or self-test leaves the old app and mappings in place. The updater
requires a clean, fast-forwardable checkout. Back up or stash local edits before
retrying. Updates run only when you call the script.

To reinstall, quit Mapper and back up your mappings and any local source changes.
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

## Set up MIDI Mapper on a Mac

1. Install Xcode Command Line Tools if `swiftc` is unavailable.
2. Connect your MIDI controller. For the Traktor S2 Mk3, hold **left FLX** while connecting USB and look for the green pad flash. [Native Instruments instructions](https://support.native-instruments.com/support/solutions/articles/69000879412-traktor-switching-your-kontrol-s2-mk3-to-midi-mode)
3. Open the installed **MIDI Mapper.app**. For development, run `./"MIDI Mapper.command"` in the checkout.
4. Choose your input under **Choose MIDI Device**. Operate the controller and select its events in **Live MIDI events**. Use Command-click to select multiple rows. Click **Create Control** and enter a name.
5. In **Mappings**, click **Assign** on an unassigned gesture or **Edit** beside its existing shortcut. Click **Capture Shortcut**, press the shortcut, then click **Apply**. Operate the controller again with Mapper focused to check the preview. Click **Save** to write all changes for that device.
6. On a copied Resolve timeline, close any active Hammerspoon MIDI bridge. In Mapper, click **Enable Resolve Bridge…** and confirm. If macOS asks for Accessibility access, grant it to **MIDI Mapper** and enable the bridge again.
7. Bring Resolve to the foreground and press the pad. Click **Stop Resolve Bridge** or quit Mapper to end the session.

**Clear** returns the gesture to **Unassigned** and keeps it in the table.
Use **Remove…** in **Controls** to remove a physical control. Touch controls retain their required
hold shortcut. You can edit it in **Mappings**. Mapper marks edits as **Unsaved changes**
and asks whether to save them when you close the window or switch devices.
If the device disconnects, you can still save its edits. Save before enabling
the Resolve bridge.

Mapper sends shortcuts to the foreground Resolve process. It cannot identify the active panel or timeline. A disconnect stops the bridge and releases held keys. Reconnect the same MIDI endpoint, then enable the bridge again. This build routes one selected input at a time. Mapping files remain separate per input.

The older event recorder is available under **MIDI Mapper → Signal Recorder**. An existing verified Hammerspoon setup can still use its Lua mapping through the workflow below.

## Existing Hammerspoon setup

Use `source/resolve-midi.lua` from the installation and keep your private Lua
mapping in `mappings/`. Pass its absolute path as the second argument to
`start()`. The Lua bridge can run with MIDI Mapper closed.

1. Open **Console** from Hammerspoon's menu when no other MIDI bridge session is active. Run these lines separately. Substitute the absolute path to the Lua file. These console commands leave your existing `init.lua` intact.

   ```lua
   resolveMidiTrial = dofile("/absolute/path/to/resolve-midi/resolve-midi.lua")
   print(hs.inspect(resolveMidiTrial.list()))
   ```

2. Run `resolveMidiTrial.capture("exact source name")`. Record presses, releases and both jog directions separately. Use these Hammerspoon fields for the mapping. Run `resolveMidiTrial.stop()` when done. [Hammerspoon MIDI API](https://www.hammerspoon.org/docs/hs.midi.html)
3. If `mapping.local.lua` is absent, create it with `cp -n mapping.example.lua mapping.local.lua`. If it already exists, create a new ignored file such as `mapping.trial.local.lua`. Pass that file's absolute path as the second argument to each `start()` call. Set `device` and add a single PLAY press binding. Leave the other binding lists empty and keep `verified = false`. Use the [setup prompt](SETUP-PROMPT.md) to turn captured events into bindings. Mapper's JSON is a reference for this step.
4. Run `resolveMidiTrial.start("dry", "/absolute/path/to/mapping.local.lua")`. Confirm that pressing PLAY prints one `play` action. Check that release and hold add no actions. Run `resolveMidiTrial.stop()`.
5. Open Resolve on the **Edit** page with a disposable copy of a timeline. Click the timeline and manually verify the PLAY shortcut there. The bridge checks the active app. It cannot tell which timeline or panel has focus.
6. Grant **Hammerspoon** access in **System Settings → Privacy & Security → Accessibility** for the live test. Confirm with `hs.accessibilityState(false)` in its console. Capture and dry tests do not require this grant. [Hammerspoon Accessibility API](https://www.hammerspoon.org/docs/hs.html#accessibilityState)
7. Set `verified = true` for the one-action mapping. In the console run `resolveMidiTrial.start("live", "/absolute/path/to/mapping.local.lua")`, then focus the test timeline. Verify PLAY starts and stops playback. Switch away and verify pressing PLAY has no effect on Resolve. Run `resolveMidiTrial.stop()` before returning to real work. Set `verified = false` again before adding controls.

For later controls, repeat dry and live checks on the copy. Jog should move the playhead by frames. Test split at the playhead and one-frame nudges with a selected clip and room on both sides. Verify all corresponding shortcuts in Resolve's **Keyboard Customization**.

To remove the console integration, run `resolveMidiTrial.stop(); resolveMidiTrial = nil`. For a persistent menu after testing, back up your Hammerspoon config and append the module load and `resolveMidiTrial.installMenu()` to it. Reload when idle. The menu starts off. **Включить** enables it and **Выключить** stops it. To remove it, stop it, remove only the added lines, and reload when idle.

## What has been checked

The S2 Mk3 setup supplied real MIDI events for the demonstrated workflow. On macOS 26.5.2 arm64, a fresh local build passed the Mapper self-test with synthetic events. `test.lua` passed against the Lua bridge with mocked MIDI, focus and keystrokes, including menu reconnect logic. Run it with `lua test.lua` or `luajit test.lua` if installed.

A clean Mac still needs an end-to-end pass through first launch, permissions, real MIDI capture and shortcut delivery on a copied timeline. Other controllers, macOS versions and physical KVM reconnect behavior are unverified here.

## Jog and touch controls

For a relative jog, select both direction events and create one physical
control. Assign each gesture separately in **Mappings**. For an absolute jog,
select one event and create each direction with **Wrapped jog · increasing**
or **Wrapped jog · decreasing**. Use the same modulus and maximum step for both.

To assign a key that stays down while you touch the jog, select the matching
note press and release and choose **Note touch · hold K**. Assign rotation
directions separately in **Mappings**. The editor creates individual actions.
Existing mappings that require a held touch still work. Touch-up, focus loss, disconnect and Stop
release K. Returning to Resolve after focus loss requires a fresh touch-down.

After building, run `open -n ".scratch/MIDI Mapper.app" --args --mapping-demo`
for a synthetic Play press followed by touch, rotation and release. This mode
does not open MIDI, write mappings or deliver shortcuts.

### JSON contract v1

The installer defaults to `~/Resolve Control` and accepts a custom root. The root
contains `source/`, `mappings/`, `MIDI Mapper.app` and `update.sh`. Mapper resolves
the installed bundle through symlinks, including a launcher in `~/Applications`,
to find the installation root. The checkout launcher explicitly passes
`~/Library/Application Support/Resolve Control Prototype/mappings/` to retain
mappings created with the earlier prototype. Pass `--mappings-directory "/absolute/path/to/test mappings"`
to the launcher or app to choose a different dev directory. Each `device-<uid>.json` holds one CoreMIDI endpoint's mapping. The
Mapper stores both UID and display name and checks both before editing.
An installed app writes to the root’s `mappings/` directory.

A device file has `version`, `uid`, `device` and `controls`. An optional
`physicalControl` name groups gestures in the editor. Each gesture has a
unique `label` plus `bytes` for its MIDI message. Include `shortcut` with `key`
and `mods` to assign a keyboard shortcut. Mapper also records an optional macOS
`keyCode` for direct delivery. A shortcut may have a `label`.
A release matches either note-off or note-on with velocity zero. A touch
control adds `release` for its note-up and uses its shortcut as a hold.
A rotation can name that touch control under `whileHeld`. Call reset when
the input session ends or focus changes. The same shortcut can appear on
multiple controls. The validator rejects competing actions for one exact
message. A wrapped jog uses address bytes, plus `wrap` with `direction` (-1
or 1), `modulus` and `maxDelta`. The two directions share position and limits.
The first position establishes a baseline. Steps larger than the limit
update that baseline without firing a shortcut.

#### Reserved composite condition

A future contract version may add an optional `condition` to a gesture. The
gesture's existing `bytes` identify the primary action. The condition would
reference another hardware action whose held state must be active. A file that
uses this field must declare a newer contract version once one defines its
syntax and behavior. Omit `condition` from version 1 files.

This release rejects a file that contains `condition` before Mapper or the Lua preview can use its shortcuts. The file stays intact. The existing
`whileHeld` field still handles previously saved jog-touch mappings.

`mapping-preview.lua` validates the whole directory and listens in Hammerspoon
with `dofile(pathToPreview).start(pathToMappings)`. Keep the returned module
and call `stop()` when done. Restart to reload files. The dry preview uses
unique names and rejects duplicate configured names. Hammerspoon's MIDI API
does not expose the CoreMIDI endpoint UID, so this preview cannot prove that
a replacement with the same name is the same controller. For live JSON use Mapper, which opens the selected CoreMIDI endpoint by UID.

`migrate-mapping.lua` converts a trusted, already-loaded legacy mapping table,
with a separately chosen UID and display name. It returns a validated table
for local JSON serialization. Use a copy of the input and keep both the Lua
mapping and any separate Mapper signal captures. Conversion groups legacy
bindings into named exact events, plus wrap and touch controls where present.
The existing Lua bridge remains available for the existing verified setup.

Run `./"MIDI Mapper.command" --self-test` for the native tests, plus
`lua test.lua` and `lua test-mapping-json.lua` for the Lua paths. Native bridge
tests use a fake key sink. Check real controller input, Accessibility and
shortcut delivery on a copied timeline before release.
