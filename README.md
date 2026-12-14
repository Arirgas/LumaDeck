# LumaDeck

**Make text easier to read on a 4K TV, match brightness across monitors, or restore your desk setup from the Mac menu bar.**

LumaDeck is a free, open-source display manager for macOS. It works with every monitor and TV that macOS recognizes, as well as your Mac’s built-in display. Every feature is included. No account or subscription required.

**[Download LumaDeck 0.6.0 for Apple silicon](https://github.com/Arirgas/LumaDeck/releases/download/v0.6.0/LumaDeck-0.6.0-arm64.zip)** · [Website](https://arirgas.github.io/LumaDeck/en/) · [Release notes and source](https://github.com/Arirgas/LumaDeck/releases/tag/v0.6.0) · [Русский](README.ru.md)

## Get started

**Requires macOS 14 or later on Apple silicon.** The app runs natively on arm64. Control Center widgets require macOS 26 or later.

LumaDeck is signed with Developer ID and notarized by Apple. The notarization ticket is attached to the app for offline verification. [Verify the download](docs/Release.md).

1. Unzip the download, move `LumaDeck.app` to **Applications**, and open it.
2. Select a display in the sidebar. If two monitors have the same name, choose **Arrangement → Identify**.
3. In **Settings → Language**, choose **System Default**, **English**, or **Русский**. Quit and reopen LumaDeck to apply the change.

Close the window to keep LumaDeck in the menu bar. Click the display icon for quick settings. Right-click or Option-click it to reopen the full window.

## Try it on your setup

| What you want to do | Where to start |
| --- | --- |
| Make text larger on a 4K display | Filter **Resolution** by **HiDPI**. A 1920 × 1080 desktop can render at 3840 × 2160. Star your favorite sizes and choose a refresh rate. |
| Check what reaches your TV | **EDID & Signal** shows the timing, color format, and bit depth reported by the driver. Check **TV Remote** for supported controls. |
| Adjust a monitor from your Mac | Try **Monitor** for DDC/CI brightness, contrast, volume, and input controls. **Brightness & Color** offers software dimming, white balance, and ICC profiles. |
| Switch between work and movie night | Save the layout, brightness, and HDR settings in **Profiles**. Use **Automation** to recall a profile when a display connects or your Mac wakes. |
| Keep two screens in sync | Group displays in **Profiles**. Choose **Match** for equal levels or **Relative** to preserve the difference until a control reaches its limit. |
| Watch one window while working in another | In **Studio**, float a preview above other apps. Crop it, flip it for a teleprompter, or send it to another display. |

Need a size macOS doesn’t list? **Resolution → Custom HiDPI Resolution** creates a virtual display and mirrors it to your screen. This can add latency, introduce black bars, or limit HDR. Disconnect the virtual display in **Studio** to switch back.

## Guides

- [Set up a monitor or TV](docs/en/Displays.md) covers readable 4K scaling, HDR, DDC/CI, TV remotes, and recovery.
- [Adjust brightness, color, and audio](docs/en/Media.md) also explains how to use virtual displays and Picture in Picture.
- [Automate your setup](docs/en/Automation.md) walks you through profiles, window layouts, Shortcuts, and local commands.

## Before changing hardware settings

- **Confirm mode and layout changes within 15 seconds.** Otherwise LumaDeck tries to restore the previous setup, provided the original displays and modes are still available.
- **Hardware controls** take effect immediately. Before changing inputs, check how to switch back using the monitor’s buttons. DDC/CI, HDMI-CEC, and HDR depend on your hardware and connection.
- **Audio** adds software volume for stereo HDMI outputs. The mixer requires macOS 14.2 or later and system audio permission. Lower the TV volume first. Stopping the mixer restores the original level.
- **Test EDID edits on a copy first.** System overrides require administrator access and can affect every display of the same model.

Some advanced features use private macOS interfaces and may stop working after a system update.

## Privacy and offline use

**Offline Mode is on for new installations.** Profiles and preferences stay on your Mac. Live previews and audio are processed in memory. macOS asks separately for screen recording, system audio, or Accessibility access when a feature needs it.

Offline Mode pauses network remotes, external HTTP requests, and custom Bash scripts. Local commands, loopback HTTP, DDC/CI, and supported HDMI-CEC controls still work. Upgrades preserve existing active integrations. Review **Settings → Offline Mode** after upgrading.

To force offline operation for one session, quit LumaDeck and run the following command.

```sh
open /Applications/LumaDeck.app --args --offline
```

## Inspect displays from Terminal

These commands read display information without changing settings. The last command checks the running app’s status, including `offline` and `forcedOffline`.

```sh
LUMA="/Applications/LumaDeck.app/Contents/MacOS/LumaDeck"
"$LUMA" list --json
"$LUMA" modes
"$LUMA" ctl status
```

Run `"$LUMA" help` for more commands. Requests to the running app are read-only by default. Enable changes in **Automation**.

## Build from source

Use full Xcode 26 or later with the macOS 26 SDK or newer and Swift 6.2 or later. The project uses Swift 5 language mode with no external package dependencies.

```sh
git clone --branch v0.6.0 https://github.com/Arirgas/LumaDeck.git
cd LumaDeck
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./Scripts/build.sh
open build/release-arm64/LumaDeck.app
```

Local builds use ad hoc signing by default. The script checks the architecture of every executable in the bundle. Intel builds are untested for this release.

```sh
Scripts/check-native.sh build/release-arm64/LumaDeck.app arm64
LUMADECK_LANGUAGE=en swift test --arch arm64
LUMADECK_LANGUAGE=ru swift test --arch arm64 --skip-build
```

The virtual display smoke test is opt-in because it temporarily changes the desktop. Hardware tests also require explicit opt-in.

## Further reading

Additional technical references are available in Russian. See the [feature matrix](docs/Features.md), [hardware test results](docs/Validation.md), [monitor and EDID guide](docs/Monitors.md), [offline behavior](docs/Offline.md), and [CLI, URL, and MCP reference](docs/CLI.md).

LumaDeck is an independent project released under the [MIT License](LICENSE). It is unaffiliated with BetterDisplay.
