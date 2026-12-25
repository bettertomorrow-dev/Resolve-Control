# Resolve Control

![Resolve Control, BYOD setup prototype for DaVinci Resolve. A Traktor Kontrol S2 Mk3 over a Resolve timeline.](docs/assets/resolve-control-header.png)

Resolve Control is an experimental macOS project for controlling DaVinci Resolve with external devices. It currently supports MIDI, with a demonstrated setup using the Traktor Kontrol S2 Mk3.

Gamepad support and a possible Salai integration are ideas for future exploration.

The demonstrated setup uses the S2 Mk3 in MIDI mode. MIDI Mapper records its events through CoreMIDI. Hammerspoon listens to the same MIDI source independently and sends shortcuts to the active Resolve app. The Mapper window can be closed while editing.

## Requirements

- A Mac with DaVinci Resolve Free and Hammerspoon with the Lua console and `hs.midi`.
- Xcode Command Line Tools or Xcode with a working `swiftc` to build MIDI Mapper. [Apple setup](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/)
- An S2 Mk3 with firmware that supports MIDI mode. The Mapper window looks for a CoreMIDI source named like a Traktor Kontrol S2. Other controllers can be tried through Hammerspoon capture, with compatibility checked per device.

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

## Controls and Mappings prototype

Build and open with `./"MIDI Mapper.command"`, then click **Controls & Mappings**.
The build places the app at `.scratch/MIDI Mapper.app` in this checkout. Connect one
Traktor in MIDI mode. In **Controls**, click **Learn**, operate the control, name
it and click **Save Control**. In **Mappings**, select that control, click **Capture
Shortcut**, press the shortcut, then click **Save Mapping**. Operate the control
again with this window focused to see the action. The prototype only displays
shortcuts.

For a note release, choose **Note release** before learning. For a relative jog,
learn each direction as a separate exact event. For the right jog, learn its note
press as **Note touch · hold K**. Learn the two directions with that control
selected under **Rotation condition**. Use **Mappings** to assign each direction.
Focus loss or disconnect clears the preview's held state.

Run `open -n ".scratch/MIDI Mapper.app" --args --mapping-demo` after building to see
a synthetic play press followed by touch, rotation and release. This mode does
not open MIDI or save files.

### JSON contract v1

The install layout places `source/`, `mappings/`, `MIDI Mapper.app` and `update.sh`
in the same Resolve Control directory. The checkout launcher uses
`~/Library/Application Support/Resolve Control Prototype/mappings/` for the
prototype. Each `device-<uid>.json` holds one CoreMIDI endpoint's mapping. The
Mapper stores both UID and display name and checks both before editing.
An installed app writes to the sibling `mappings/` directory.

A device file has `version`, `uid`, `device` and `controls`. Each control has a
unique `label` plus `bytes` for its MIDI message. Include `shortcut` with `key`
and `mods` to assign a keyboard shortcut. A shortcut may have a `label`.
A release matches either note-off or note-on with velocity zero. A touch
control adds `release` for its note-up and uses its shortcut as a hold.
A rotation can name that touch control under `whileHeld`. Call reset when
the input session ends or focus changes. The same shortcut can appear on
multiple controls. The validator rejects competing actions for one exact
message. A wrapped jog uses address bytes, plus `wrap` with `direction` (-1
or 1), `modulus` and `maxDelta`. The two directions share position and limits.
The first position establishes a baseline. Steps larger than the limit
update that baseline without firing a shortcut.

`mapping-preview.lua` validates the whole directory and listens in Hammerspoon
with `dofile(pathToPreview).start(pathToMappings)`. Keep the returned module
and call `stop()` when done. Restart to reload files. The dry preview uses
unique names and rejects duplicate configured names. Hammerspoon's MIDI API
does not expose the CoreMIDI endpoint UID, so this preview cannot prove that
a replacement with the same name is the same controller. Live JSON dispatch
needs UID-aware routing before it can safely enable keystrokes.

`migrate-mapping.lua` converts a trusted, already-loaded legacy mapping table,
with a separately chosen UID and display name. It returns a validated table
for local JSON serialization. Use a copy of the input and keep both the Lua
mapping and any separate Mapper signal captures. Conversion groups legacy
bindings into named exact events, plus wrap and touch controls where present.
The existing Lua bridge remains available for the existing verified setup.

Review still needed for wrapped jog learning and editing, multiple physical
devices in Mapper, and stable device identity across reconnects and Macs.
The editor refuses to rewrite configurations that contain wrapped controls.
`lua test-mapping-json.lua` exercises the contract and synthetic conversion.
