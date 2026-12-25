# Configure a MIDI controller with Codex or Claude Code

Use this prompt for the optional legacy Hammerspoon bridge. Open this project in your coding assistant and paste the block below.

```text
Help me connect my MIDI controller to Resolve Control on this Mac.

Read README.md, mapping.example.lua and resolve-midi.lua first. Check my controller model and MIDI mode instructions. Keep changes inside this checkout. Preserve existing Hammerspoon and Resolve settings, and do not reload or restart either app. Never send keys to a working timeline. Keep all mappings, captures, signal labels and machine-specific paths local. Do not publish or commit them.

Have me load resolve-midi.lua as resolveMidiTrial using the absolute module path in README.md. Guide me through listing MIDI sources in the Hammerspoon Lua console and selecting the exact device name. Use Resolve Control for an S2 Mk3 if available. Use Hammerspoon capture for the exact fields consumed by the bridge and for devices Resolve Control cannot see. Ask me to paste short excerpts with one labelled physical action per excerpt. If the device is unavailable or the excerpts are ambiguous, stop before proposing any binding.

Record separate button presses, holds and releases. Distinguish noteOff and noteOn with velocity zero from a positive noteOn press. For CC buttons, identify press and release from the observed values. Check repeat messages during holds. For jog, record touch without movement, slow and fast rotation both ways, and any wrap. Determine whether the data shows relative values or a wrapping absolute counter. Never infer numbers, channels, values or direction from the controller name.

Make a one-action test map from mapping.example.lua in a new ignored file such as mapping.trial.local.lua. Keep the existing mapping intact. Replace the sample path in both calls below with the same absolute path to the trial file. For each binding use kind, channel, number and value from Hammerspoon's capture. Use note and velocity for noteOn, controllerNumber and controllerValue for controlChange, and omit number for pitchWheelChange. Preserve the captured channel. Leave the other bindings empty.

Start with PLAY or another non-editing action I choose. Keep verified = false and run resolveMidiTrial.start("dry", "/absolute/path/to/mapping.trial.local.lua") in the Hammerspoon console. Have me check for exactly one action per press and zero on release or hold. After I confirm the MIDI and manually check its shortcut, ask me to open Resolve on the Edit page with a disposable timeline copy. Have me check Hammerspoon Accessibility and focus the timeline. Only with my approval set verified = true for this map and have me run resolveMidiTrial.start("live", "/absolute/path/to/mapping.trial.local.lua"). Confirm the action in Resolve and no effect when another app is active. Then stop the bridge.

After that first test, set verified = false again and expand the draft only from captured events. For relative jog, map observed direction values separately. Use absoluteJog only for a confirmed wrapping counter. Repeat dry checks before any new live test and only test on the copied timeline. Stop before returning to editing. Tell me what worked, which signals remain ambiguous and which files changed.
```
