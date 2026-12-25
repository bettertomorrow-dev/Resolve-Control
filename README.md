# Resolve Control

![Resolve Control, BYOD setup prototype for DaVinci Resolve. A Traktor Kontrol S2 Mk3 over a Resolve timeline.](docs/assets/resolve-control-header.png)

Resolve Control is an experimental macOS project for controlling DaVinci Resolve with external devices. It currently supports MIDI, with a demonstrated setup using the Traktor Kontrol S2 Mk3.

Gamepad support and a possible Salai integration are ideas for future exploration.

The demonstrated setup uses the S2 Mk3 in MIDI mode. MIDI Mapper records its events through CoreMIDI. Hammerspoon listens to the same MIDI source independently and sends shortcuts to the active Resolve app. The Mapper window can be closed while editing.

## Requirements

- A Mac with DaVinci Resolve Free and Hammerspoon with the Lua console and `hs.midi`.
- Xcode Command Line Tools or Xcode with a working `swiftc` to build MIDI Mapper. [Apple setup](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/)
- An S2 Mk3 with firmware that supports MIDI mode. The Mapper window looks for a CoreMIDI source named like a Traktor Kontrol S2. Other controllers can be tried through Hammerspoon capture, with compatibility checked per device.

## Install from source

We currently distribute Resolve Control as source code because we don't have an Apple
Developer membership to sign and notarize prebuilt macOS apps. If you'd like to support
the project and help us offer ready-to-install builds for everyone, [donations are very welcome](https://litvinovich.dev/donate/).

Open Terminal. Copy a full commit ID from the project's stable `main` history and substitute it below. Review that
revision on GitHub, including the build launcher and Swift source. A coding agent
can help explain the code. Review its findings against the source before running it.

```sh
commit=PASTE_REVIEWED_40_CHARACTER_COMMIT_ID_HERE
installer=$(mktemp -t resolve-control-install)
curl --fail --location --output "$installer" \
  "https://raw.githubusercontent.com/bettertomorrow-dev/Resolve-Control/$commit/install.sh"
less "$installer"
# After reviewing the script and source:
/bin/zsh "$installer" --commit "$commit"
```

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
of the old shortcut and remove it if stale. Then run the reviewed installer with
`--destination "/new/path/Resolve Control" --repair-shortcut` to recreate it.
The installer keeps any existing app or link at that name. The real bundle lives at
`mappings/.app/MIDI Mapper.app` so the current Mapper saves its JSON in
`mappings/`. Treat `mappings/` as user data and `source/` as the Git checkout.
The shared JSON location is `mappings/signals.local.json`. Any mapping prototype
that changes how Mapper locates its data should preserve this installed path.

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

### Update interface for MIDI Mapper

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

Running `update.sh` without arguments still asks for confirmation in Terminal.

## Connect Hammerspoon manually

Use the console-only steps below with `source/resolve-midi.lua`. Keep your private
bridge Lua file in `mappings/` and pass its absolute path to `start`. The current
bridge reads Lua bindings. Use Mapper's JSON as a reference when creating them.
Grant Hammerspoon Accessibility only when you are ready for a live test on a copy
of a timeline. Installation and updates leave your Hammerspoon configuration alone.

## Set up on a Mac

1. Open a terminal in the project folder. Run `./"MIDI Mapper.command" --self-test` to build and check Mapper without opening its window.
2. Hold the **left FLX** button while reconnecting the S2 Mk3 over USB. Look for a brief green flash on the pads. [Native Instruments instructions](https://support.native-instruments.com/support/solutions/articles/69000879412-traktor-switching-your-kontrol-s2-mk3-to-midi-mode)
3. Run `./"MIDI Mapper.command"` to open Mapper. Choose **Start Recording**, operate one control, then stop. Label the events and choose **Save Signals** if you want to keep them locally. Some continuous controls appear as a range.
4. Open **Console** from Hammerspoon's menu when no other MIDI bridge session is active. Run these lines separately. Substitute the absolute path to the Lua file. This leaves your existing `init.lua` intact.

   ```lua
   resolveMidiTrial = dofile("/absolute/path/to/resolve-midi/resolve-midi.lua")
   print(hs.inspect(resolveMidiTrial.list()))
   ```

5. Run `resolveMidiTrial.capture("exact source name")`. Record presses, releases and both jog directions separately. Use these Hammerspoon fields for the mapping. Run `resolveMidiTrial.stop()` when done. [Hammerspoon MIDI API](https://www.hammerspoon.org/docs/hs.midi.html)
6. If `mapping.local.lua` is absent, create it with `cp -n mapping.example.lua mapping.local.lua`. If it already exists, create a new ignored file such as `mapping.trial.local.lua`. Pass that file's absolute path as the second argument to each `start()` call. Set `device` and add a single PLAY press binding. Leave the other binding lists empty and keep `verified = false`. Use the [setup prompt](SETUP-PROMPT.md) to turn captured events into bindings. Mapper's JSON is a reference for this step.
7. Run `resolveMidiTrial.start("dry")`. Confirm that pressing PLAY prints one `play` action. Check that release and hold add no actions. Run `resolveMidiTrial.stop()`.
8. Open Resolve on the **Edit** page with a disposable copy of a timeline. Click the timeline and manually verify the PLAY shortcut there. The bridge checks the active app. It cannot tell which timeline or panel has focus.
9. Grant **Hammerspoon** access in **System Settings → Privacy & Security → Accessibility** for the live test. Confirm with `hs.accessibilityState(false)` in its console. Capture and dry tests do not require this grant. [Hammerspoon Accessibility API](https://www.hammerspoon.org/docs/hs.html#accessibilityState)
10. Set `verified = true` for the one-action mapping. In the console run `resolveMidiTrial.start("live")`, then focus the test timeline. Verify PLAY starts and stops playback. Switch away and verify pressing PLAY has no effect on Resolve. Run `resolveMidiTrial.stop()` before returning to real work. Set `verified = false` again before adding controls.

For later controls, repeat dry and live checks on the copy. Jog should move the playhead by frames. Test split at the playhead and one-frame nudges with a selected clip and room on both sides. Verify all corresponding shortcuts in Resolve's **Keyboard Customization**.

To remove the console integration, run `resolveMidiTrial.stop(); resolveMidiTrial = nil`. For a persistent menu after testing, back up your Hammerspoon config and append the module load and `resolveMidiTrial.installMenu()` to it. Reload when idle. The menu starts off. **Включить** enables it and **Выключить** stops it. To remove it, stop it, remove only the added lines, and reload when idle.

## What has been checked

The S2 Mk3 setup supplied real MIDI events for the demonstrated workflow. On macOS 26.5.2 arm64, a fresh local build passed the Mapper self-test with synthetic events. `test.lua` passed against the Lua bridge with mocked MIDI, focus and keystrokes, including menu reconnect logic. Run it with `lua test.lua` or `luajit test.lua` if installed.

A clean Mac still needs an end-to-end pass through first launch, permissions, real MIDI capture and shortcut delivery on a copied timeline. Other controllers, macOS versions and physical KVM reconnect behavior are unverified here.
