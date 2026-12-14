# Set up a monitor or TV with LumaDeck

[Back to LumaDeck](../../README.md)

You can use a TV as your Mac’s only display. You can change the desktop size and refresh rate even if the TV doesn’t respond to remote commands.

## Connect the display

1. Connect the monitor or TV to your Mac and select the correct input on the display. Start with a direct connection if possible. Keep the physical remote handy.
2. Open LumaDeck and select the display in the sidebar. If two displays have the same name, open **Arrangement → Identify**.
3. Check **Overview** for the current desktop size and refresh rate. To keep the TV controls above other windows, choose **TV Remote → Pop Out**. Reopen the floating remote after reconnecting the TV.

Different controls use different connections. A working picture tells you that the video link is up. Check each control separately.

| Connection | What to try | What can get in the way |
| --- | --- | --- |
| HDMI, DisplayPort, or USB-C carrying video | **Resolution** for desktop size and refresh rate, **Brightness & Color** for software adjustments | macOS offers modes for the current display, cable, and adapter combination. |
| DDC/CI over the display cable | **Monitor** for hardware brightness, contrast, volume, and input | Some monitors disable DDC/CI in their menus. Docks, adapters, and KVM switches can block commands. |
| HDMI-CEC | **TV Remote → HDMI-CEC** for TV buttons | The Mac needs an active CEC channel and a playback device address. TV support varies. |
| Local network | **TV Remote → Local Network** for a compatible TV or receiver | Requires a supported protocol, local network access, and **Offline Mode** turned off. |

## Get sharp text on a 4K TV

Open **Resolution**, filter by **HiDPI**, and try **1920 × 1080 HiDPI**. Check the text in a familiar app. Choose **Keep Changes** within 15 seconds if it looks right. Use the refresh rate menu beside the size to try a different rate.

Three numbers help explain the result.

- **Desktop** is the workspace in points. A smaller desktop makes text and controls larger.
- **Render Size** is the image macOS draws. A 1920 × 1080 HiDPI desktop can render at 3840 × 2160 pixels.
- **EDID & Signal → Current Timing** shows the resolution and refresh rate reported by the driver. This can differ from the render size. With an adapter, **Monitor → DisplayPort Link Details (DPCD)** describes the DisplayPort side of the connection.

If the size you want is missing, try **Resolution → Custom HiDPI Resolution**. This creates a virtual display and mirrors it to the physical screen. Expect possible lag, black bars, or HDR limitations. Disconnect the virtual display in **Studio** to return to the original desktop.

## Set up a Hisense TV

Open **TV Remote** and check the available refresh rates. Turn on **HDR** if macOS offers the switch. If it disappears after a resolution change, return to a previously supported size and refresh rate.

In [testing with one Hisense TV](../Validation.md), a 1920 × 1080 HiDPI desktop worked with a 4K 120 Hz signal and HDR10. At 2560 × 1440 HiDPI, macOS didn’t offer the HDR switch. The same setup had no DDC/CI response and an inactive CEC channel. Your TV’s model, operating system, and connection determine which controls work.

For HDMI control, open **HDMI-CEC** and let LumaDeck check the port. If available, click **Check TV Response**. **Control receiver volume** redirects only volume and mute commands to the audio system.

For a network remote, turn off **Settings → Offline Mode** and open **TV Remote → Local Network**. Choose the protocol for the TV’s operating system.

- **Roku OS** — Enable control by mobile apps on the TV. Select **Hisense / Roku TV**, enter the TV’s private IPv4 address, and click **Check**.
- **VIDAA, Android TV, or Google TV** — First add the TV to Home Assistant. Select **Home Assistant** and enter the server’s private IPv4 address, port, long-lived access token, and the TV’s `media_player` entity ID.

LumaDeck doesn’t scan your network. Tokens stay in memory until you leave the section or change the address. Use a trusted network. Without TLS, credentials travel in plain text.

## Adjust brightness and audio

Enable DDC/CI in the monitor’s own menu, then open **Monitor → Hardware Controls → Refresh**. Release a slider to send the value. LumaDeck reads it back to verify the change. **Check for Controls…** looks for additional settings such as RGB gain and sharpness.

If brightness is unavailable, try **Overview → Dimming**. For a fixed-volume stereo HDMI output, use **Audio → Software Volume** on macOS 14.2 or later. Grant system audio access when prompted. Lower the TV’s own volume first. Stopping the mixer restores the original output level.

## Save work and movie profiles

1. Set up your desktop in SDR. In **Profiles**, select **Include HDR, Apple presets, and ICC profiles** and save a profile called *Work*.
2. Enable HDR on a compatible mode, confirm the picture, and save *Movie* with the same option.
3. Use **Apply** with the same displays connected. Confirm each step separately. **Revert** stops the sequence and keeps earlier confirmed changes. If you’ve disconnected a display, try **Brightness & Color Only**.

To link monitors, open **Profiles → Display Groups**, name the group, and select at least two displays. Under **Sources and Receivers**, set the direction of changes. Choose **Match** to align levels or **Relative** to preserve an offset. On equal scales, raising one display from 40% to 50% raises the other from 60% to 70%. DDC synchronization is optional. Power and input remain independent. Click **Save Group** when you’re done.

## Inspect the signal and recover from changes

In **EDID & Signal**, **Driver Formats** lists reported capabilities. **Choose Format…** offers only RGB or YCbCr combinations that LumaDeck can verify against the active mode and driver. If the menu is missing, check whether you’re mirroring another display. After changing HDR or refresh rate, click **Refresh** if the data looks stale. Keep SDR and HDR10 protection rules separate. Hold Shift while launching LumaDeck to skip automatic format protection for that session.

The EDID describes what the display says it supports. An HDR entry there doesn’t mean HDR is on. Choose **Monitor → Save EDID…** before editing. In **EDID & Signal → EDID Editor**, load the file or click **Read from Monitor**. **Test Override on a Copy** checks the data in memory without contacting the display. A valid checksum doesn’t guarantee a usable picture. EDID files may contain a serial number.

| What changed | How to recover |
| --- | --- |
| Desktop mode or arrangement | Choose **Revert** or wait 15 seconds for an automatic restore attempt. |
| Signal format or temporary EDID | Wait 20 seconds without confirming. LumaDeck tries to restore the prior signal settings or request the factory EDID. Reconnect the cable if the picture stays blank. |
| System HiDPI override | Choose **Restore Original File…** and restart your Mac. Installing a system override requires administrator access and affects every display of that model. |
| Monitor input or power | Use the physical buttons or remote to turn the display on and select the Mac’s input. These changes can cut off software control immediately. |

For technical details in Russian, see [monitors and EDID](../Monitors.md), [TV protocols](../TV.md), [profiles and groups](../Profiles.md), and [audio](../Audio.md).
