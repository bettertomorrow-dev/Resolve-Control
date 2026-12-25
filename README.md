# Resolve Control

![Resolve Control, BYOD setup prototype for DaVinci Resolve. A Traktor Kontrol S2 Mk3 over a Resolve timeline.](docs/assets/resolve-control-header.png)

> [!NOTE]
> We spent so long making the video that we accidentally built version 2 before posting it. The new version is even better: Hammerspoon is no longer required.
>
> [Watch the original demo on Instagram](https://www.instagram.com/reel/DhYhPwcNdHS/). If you enjoyed it, give it a like and [follow Better Tomorrow](https://www.instagram.com/bettertomorrow.dev/) for more projects.

Resolve Control learns MIDI controls and sends assigned shortcuts through its
built-in **Resolve Bridge**.

## Install or update on macOS

You need Git and Swift from Xcode Command Line Tools or Xcode. For live
shortcuts, connect a CoreMIDI controller and open DaVinci Resolve.

Quit Resolve Control if it is running. [Review the installer](docs/advanced-installation.md#installer-review-and-advanced-options) before running it. Paste this command into Terminal for both installation and updates.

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
2. Open **Resolve Control.app** and choose your device. Operate a button or jog. Its row appears in **MIDI Controls**. Click its name to edit it. If the control type is unknown, click **Detect** and move the control in both directions.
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

macOS requires Accessibility permission so Resolve Control can send keyboard
shortcuts to DaVinci Resolve. Learning controls and saving mappings do not
require this permission. The bridge starts off and sends shortcuts only while
DaVinci Resolve is active.
It cannot tell which panel or timeline has focus. Disconnecting stops the bridge
and releases any held keys.

Both tabs use the device selected in the header. Each device has its own file
in `mappings/`. **Clear Shortcut** keeps the gesture as **Unassigned**.
**Remove Control…** in **MIDI Controls** removes the control and its assignments
after confirmation.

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

If Accessibility still doesn't work after an update, see
[troubleshooting](docs/advanced-installation.md#accessibility-troubleshooting).

## What has been checked

Installation, updates, Accessibility reauthorization and bridge start/stop have
been tested on two Macs. A Traktor Kontrol S2 Mk3 jog wheel has also been tested with
DaVinci Resolve on an Apple silicon Mac. Broader controller and macOS coverage
has not been verified.

## Support the project

Resolve Control is currently built from source and is not notarized. I don't
have an Apple Developer membership yet. If you'd like to help fund signed,
notarized downloads, [support the project](https://litvinovich.dev/donate/).

## Further reading

- [Control detection and MIDI mapping contract](docs/mapping-contract.md)
- [Advanced installation and troubleshooting](docs/advanced-installation.md)
