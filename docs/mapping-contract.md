# Control detection and MIDI mapping contract

[Back to README](../README.md)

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
