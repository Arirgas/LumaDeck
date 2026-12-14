# Automate your Mac display setup

[Back to LumaDeck](../../README.md) · [Set up monitors and TVs](Displays.md)

Start with a profile you’ve tried manually. Let LumaDeck apply it when you connect a display, bring an app to the front, or start work each morning. To put your windows back as well, save a separate window layout.

## Switch profiles when an app becomes active

For example, save a warmer, dimmer profile for reading and a second profile with your usual settings.

1. Adjust **Brightness & Color**, open **Profiles**, name the setup *Reading*, and click **Save**.
2. Open **Automation → Profile Automation**. Set **Trigger** to **App Becomes Active**, click **Choose App…**, and select your reading app.
3. Choose *Reading* under **Profile**. Leave **Restore display modes and layout too** off to apply only brightness and color adjustments. Click **Add Rule**.
4. Switch to another app and back. Check **Session Activity** to see whether the rule ran.

The profile stays active when you leave the app. Add another rule for the app you normally return to, or apply your usual profile manually. Other triggers include **Display Connected**, **Display Disconnected**, **Mac Wakes Up**, and **Every Day**.

Full layout rules require the same set of displays. Confirm mode and layout changes in LumaDeck within 15 seconds. **Revert** stops the sequence and keeps changes you’ve already accepted. If a rule seems to have been skipped, check whether a previous change was awaiting confirmation.

## Put open windows back on the right screens

1. Open **Arrangement → App Windows**. If prompted, click **Open Accessibility Settings…** and allow LumaDeck to move windows.
2. Open your apps and arrange their windows. Enter a **Snapshot Name** and click **Save Window Layout**.
3. Move a window, then click **Restore** to check the result. **Undo Window Moves** works while the desktop dimensions remain unchanged and skips windows you’ve moved manually since the restore.
4. Turn on **Auto** to restore this snapshot when the same displays reconnect. Only one snapshot per display set can be automatic.

Open the apps and documents yourself before restoring. LumaDeck moves existing windows. It skips minimized, full-screen, and ambiguous matches. Snapshots store positions, sizes, app and display identifiers, and salted hashes of titles and window identifiers locally. Window contents and plain-text titles aren’t saved.

## Use Apple Shortcuts and Control Center

Open the installed `LumaDeck.app` once so macOS can register its actions. In Shortcuts, create a shortcut and search for **LumaDeck**.

- **Read brightness.** Add **Get Display Brightness**, followed by **Show Result**. Leave **Display** blank for the main screen. The result is a number from 0 to 100.
- **Recall a profile.** Add **Apply LumaDeck Profile** and select a saved profile. **Restore Layout and Resolution** is off by default. Turn it on only if you’ll be there to confirm changes.
- **Adjust one display.** Use **Set Display Brightness** or **Set Color Temperature**. These actions target a single screen independently of group sync. **Reset Display Adjustments** clears software effects and preserves hardware brightness.

On macOS 26 or later, edit Control Center and search for LumaDeck. Its buttons open sections such as **Resolution** or **TV Remote**. You make the actual changes in LumaDeck.

## Read the current state

In **Automation → LumaDeck Console**, enter `status` and press Return. Try `profiles` or use **Display Status** to insert a current display ID. The console works with the HTTP server off.

In Terminal, these commands only read information. The first two work independently. Commands beginning with `ctl` need LumaDeck running under your Mac account.

```sh
LUMA="/Applications/LumaDeck.app/Contents/MacOS/LumaDeck"
"$LUMA" list --json
"$LUMA" modes --json
"$LUMA" ctl status
"$LUMA" ctl profiles
```

Check `writes` for permission to make changes, `locked` for a busy or pending operation, and `offline` for the effective offline setting. Recheck display IDs after reconnecting a monitor.

## Query the local HTTP server

Use this option when another app on the same Mac needs an HTTP endpoint. In **Automation**, turn on **Local HTTP Server**. Leave changes disabled for this test.

Paste the whole block into **zsh**. Enter the port shown after `127.0.0.1`. When prompted, click **Copy Token**, paste the token, and press Return. The prompt hides the token, and curl reads it from standard input so it stays out of the command line.

```zsh
() {
  emulate -L zsh
  unsetopt xtrace
  local port token
  read -r 'port?LumaDeck port: ' || return
  [[ "$port" == <1-65535> ]] || return 1
  read -rs 'token?LumaDeck token: ' || return
  printf '\n'
  [[ ${#token} == 64 && "$token" != *[^0-9a-f]* ]] || return 1
  printf 'Authorization: Bearer %s\n' "$token" |
    /usr/bin/curl -q --noproxy '*' --http1.1 --header @- \
      --header 'Content-Type: application/json' --data '["status"]' \
      "http://127.0.0.1:${port}/v1/command"
  printf '\n'
}
```

Look for `"ok":true` and compare the fields inside `value` with `ctl status`. A 401 response means the token is invalid. **Generate New Token and Port** invalidates the previous credentials. Turn the server off when you’re done. It starts disabled each time you open LumaDeck.

## Choose what can make changes

**Automation → Control from Other Apps** has one switch for changes through `ctl`, MCP, HTTP, and the console. It’s off by default. Enabling it gives other processes under your account access to the running app. HTTP clients also need the session token. Keep it private, including in clipboard managers. Direct hardware commands such as `ddc` run separately from `ctl`.

For an MCP client, choose **Copy MCP Configuration**. The client starts a local process over standard input and output. Review which display or profile data your client shares with other services.

To send an action from LumaDeck, select a display and open **Automation → Integrations**. Add a slider, switch, button, or event. Save and enable it separately. Controls appear in **Overview**. HTTP requests can substitute `{display}` and `{value}` in a URL. Keep secrets out of integration settings. Review Bash files before enabling them. They run with your account’s privileges and must be selected again after edits.

**Offline Mode** is on for new installations. It pauses network remotes, external HTTP requests, and Bash scripts. Local notifications, loopback HTTP, and local commands still work. To force it for one session, quit LumaDeck and reopen it with `open /Applications/LumaDeck.app --args --offline`. Check `forcedOffline` in `ctl status`.

## Detailed references in Russian

[Shortcuts](../Shortcuts.md) · [Window layouts](../Windows.md) · [CLI and MCP](../CLI.md) · [HTTP](../HTTP.md) · [Integrations](../Integrations.md) · [Offline Mode](../Offline.md)
