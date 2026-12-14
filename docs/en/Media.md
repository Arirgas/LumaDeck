# Brightness, color, audio, and Studio

[Back to LumaDeck](../../README.md)

Select a display in the sidebar before changing its picture. If it’s mirroring another display, open **Arrangement** to see which display supplies the image. Choose **Stop Mirroring** if you need an independent desktop.

## Make a display comfortable at night

1. Open **Overview** and lower **Brightness**. On a supported Apple display, this changes the backlight. **Software Brightness** means LumaDeck darkens the picture with an overlay while the backlight stays at its current level.
2. For an external monitor, try **Monitor → Hardware Controls → Refresh**. If the monitor reports brightness over DDC/CI, adjust it there first. Some TVs, docks, and adapters don’t pass these commands through.
3. If the lowest comfortable hardware setting is still too bright, increase **Dimming**. This adds up to 90% software dimming.
4. Open **Brightness & Color → White Balance** and try **Evening**. Use **Daylight** for a cooler starting point. For automatic changes, set the day and evening times under **Settings → Color Temperature Schedule**. The schedule applies to all active displays.

On supported displays, **Backlight & Dithering** lets you set a minimum backlight level. Below that threshold, LumaDeck uses software dimming. This may reduce flicker on some panels. It also pauses adjustments in nits.

**Reset Color** clears white balance, gamma, contrast, and channel adjustments. **Reset All Effects** also clears software dimming and brightness boost on that display. Ordinary hardware brightness changes persist after you quit. Manual changes to True Tone and Night Shift affect the whole Mac and also persist.

## Compare brightness and check HDR highlights

**Brightness in Nits** appears when LumaDeck can read the panel’s linear brightness and Apple display preset. The number estimates SDR brightness before software effects. For a closer match between displays, open **Profiles**, turn on **Sync Displays**, select the displays, and enable **Match brightness in nits**. LumaDeck uses percentages when a display can’t report nits.

To check how much brighter white can get on an HDR display, try this visual test.

1. For an external HDR display, enable **High Dynamic Range (HDR)** in **Brightness & Color** if available. Confirm that the picture looks right.
2. Set **XDR Boost** to 1.00× and stop live filters. Choose **Test White Levels Without Screen Recording**. The eight white patches disappear after 45 seconds.
3. Raise the multiplier until the two brightest patches blend together, then move back one step. Click **Save Limit**. This visual check helps preserve highlight detail. The limit lasts until you disconnect the display or quit LumaDeck.

Available headroom changes with the display mode and operating conditions. Boosting brightness uses more power and may distort HDR colors. Return to 1.00× for color work. **Direct XDR** is a separate experimental backlight control. It appears only on supported Apple panels. The driver must report headroom above SDR. Turn off automatic brightness, the minimum backlight setting, and other boosts before trying it.

## Try a color look or a live effect

For a color-managed SDR workflow, use **Desktop 3D LUT**. Reset color adjustments, turn off XDR Boost, and stop live filters. Open a `.cube` file, select its working space, and click **Preview for 15 Seconds**. Choose **Keep Until Quit** or let the previous profile return. Some apps and HDR content can ignore this temporary ICC profile. If colors look wrong after an unexpected quit, reselect the original profile in **System Settings → Displays**.

For sharpening, flipping, or a side-by-side comparison, open **Live Desktop Filters**. Choose **Filter Area → Left**, adjust **Sharpness** or **Style**, and preview for 15 seconds. Allow screen recording if prompted. Click **Keep Until Quit** to continue. **Hold Control and Option together to stop all live desktop filters.** The pointer still uses the original screen coordinates, so a flipped picture can make clicking difficult.

## Adjust the volume of an HDMI TV

**Lower the volume on the TV or receiver first.** When the software mixer stops, the original output level returns and may be louder.

1. Open **Audio → macOS Audio** and select the output. This changes the default output for apps on your Mac. Selecting a display in the sidebar doesn’t switch audio.
2. If the output has no macOS volume control, check its name under **Software Volume**. Click **Turn On…** and allow system audio recording. The mixer processes audio from other apps in memory without using the microphone.
3. Start with **Flat** and raise the mixer volume gradually. For clearer dialogue, try **Speech**. If you hear distortion, reduce the volume or equalizer gain.
4. Click **Turn Off** to stop. Changing outputs, sleeping, or quitting also stops the mixer. Turn it on again after waking your Mac.

The mixer requires macOS 14.2 or later and a compatible output-only device. It produces stereo. For surround passthrough, leave it off.

## Present a window or use a teleprompter

1. Open **Studio → Picture in Picture**. Choose **Window** to show one app window, or **Display** to show the display selected in the sidebar. **Apps** can include windows you open later.
2. Set **Destination** to **Picture in Picture** for a floating preview or **Full Screen** on a second display. For a teleprompter, enable **Flip Horizontally**.
3. Click **Choose Window…** or **Start Stream**. If macOS requests screen recording access, grant it and reopen LumaDeck if needed.
4. Under **Active Streams**, open **Pointer, Window & Presets → Select Area…**. Drag a rectangle in the preview and press Return. **Full Frame** removes the crop.

**Pause** freezes the displayed frame while capture continues. **Stop** ends capture. Crops and masks affect the preview only. Protected video may appear black. Studio keeps frames on your Mac and captures no audio. If the preview lags, reduce **Frame Size** or **Frame Rate**. HDR streaming requires Apple silicon, macOS 15 or later, and a display with EDR headroom.

To control the source from the preview, choose **Forward Clicks, Drags, and Scrolling** under **Pointer, Window & Presets**. This optional mode requires Accessibility access. It works with display sources and, on macOS 15.2 or later, individual windows. LumaDeck forwards pointer actions only. Press Esc in the preview to stop forwarding.

### Give a presentation its own desktop

In **Studio → Virtual Displays**, choose a preset or enter a size. With HiDPI enabled, 1920 × 1080 points uses a 3840 × 2160 pixel buffer. Click **Create**, check the picture, and click **Keep Changes** within 15 seconds. If the screen goes blank, let the timer expire. If macOS starts mirroring, use **Arrangement → Stop Mirroring**. Move your presentation to the virtual desktop, select it in the sidebar, and stream it to the projector. Move your windows back before clicking **Disconnect**. Quitting LumaDeck disconnects its virtual displays.

For more detail in Russian, see [Brightness & Color](../Light.md), [Audio](../Audio.md), and [Studio](../Studio.md).
