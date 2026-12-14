# NectarLink

NectarLink connects your Android phone and PC for cross-device sync and control. From Noctalia, you can read phone notifications and messages, manage calls, browse photos, share files and clipboard text, and mirror or control your phone. Use the NectarLink bar widget to see your phone's connection and battery status and open the panel.

![NectarLink panel](screenshot.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `vladikchi/nectarlink` |
| Entries | Bar widget: `phone`; panel: `controls`; service: `connection` |
| Version | `1.1.0` |
| Plugin API | `32` |
| License | [GPL-3.0-or-later](LICENSE) |

## Requirements

- Noctalia 5.2.0 or later.
- Official `nectarlink-desktop` with [local API level 2](https://github.com/thtbee/nectarlink/blob/main/docs/api.md#api-level) on `/v1`. For Linux x86-64, choose the AppImage, `.deb`, or `.rpm` from the official [Nightly 2 (`0.1.7-nightly.2`) prerelease](https://github.com/thtbee/nectarlink/releases/tag/v0.1.7-nightly.2). Desktop `v0.1.6` can still show basic device and activity information.
- `xdg-open` on Noctalia's `PATH` for the **Linux packages** button.
- For the **Files** picker on API level 2 only: `python3` on `PATH`, system `PyGObject`, `libportal` with its `Xdp-1.0` typelib, and `xdg-desktop-portal` with a FileChooser backend. If the picker is unavailable, the tile offers **Open NectarLink** for manual sharing; **Refresh** tries the system picker on the next click.
- The official NectarLink Android app paired with Desktop. Available actions depend on the Android app version and the permissions you grant.

Run Desktop and Noctalia as the same user and use NectarLink's default data directory. If you use an AppImage, make it executable and set **NectarLink executable** to its absolute path.

## Usage

1. Start the desktop app. Under **Settings → Connection**, turn on **Local automation API**. To let the plugin read notifications, messages, call history and photos, turn on **Notifications and messages**.
2. In Noctalia, open **Settings → Plugins → Plugin Store**, find **NectarLink** in the built-in **community** source, and enable it. The `connection` service starts automatically.
3. In **Settings → Panels**, select your bar, open **Widgets**, and add the NectarLink `phone` widget. It shows the first online phone's battery. Left- or right-click the widget to open the `controls` panel.
4. Select a phone on **Home** to see its battery, notifications, and recent activity. You can ring the phone, change supported phone settings, or start screen mirroring, webcam, audio, and remote keyboard sessions. Use **Messages** for SMS and replies to supported notifications, **Calls** for call history and dialing, **Photos** for albums and originals, **Apps** to open supported phone apps, and **Deck** for tiles you've set up in NectarLink.

On local API level 2, **Clipboard** sends the current PC clipboard **text** in one click. **Files** closes the panel and opens the system picker with the recipient in its title. Select one or more local files and click **Open** to send them; cancelling sends nothing. The picker times out after one minute. Both actions use the selected device's full ID, even with multiple devices paired. Changing the selection before submission cancels the request. An accepted request is not a delivery receipt.

If **Text input** is unavailable, check **Settings → Permissions → Control from your PC → Use your PC’s mouse and keyboard** in NectarLink on Android. When the keyboard session is active, Enter sends the draft.

Open or close the panel from a terminal or key binding, even without the widget:

```sh
noctalia msg panel-toggle vladikchi/nectarlink:controls
```

If the panel can't connect, make sure the desktop app is running and its local API is enabled. Use **Check connection** on the setup screen or **Refresh** on **Home** to check again. If your phone is missing, check pairing in the desktop app.

If the panel shows **API feature unavailable**, check that the running Desktop build provides local API level 2. After an upgrade, restart Desktop and refresh the panel. If only private data is unavailable, check **Notifications and messages** in Desktop and the relevant permissions on Android.

## Settings

Use the gear on NectarLink's row in **Settings → Plugins**, or open **Plugin settings** from the panel.

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `show_percentage` | `bool` | `true` | Show the battery percentage in the bar widget. |
| `show_charging` | `bool` | `true` | Show a charging icon in the bar widget while the phone is charging. |
| `show_name` | `bool` | `false` | Show the phone name on horizontal bars. |
| `hide_offline` | `bool` | `false` | Hide the widget when no phone is online. |
| `panel_battery` | `bool` | `true` | Show the battery card on Home. |
| `panel_controls` | `bool` | `true` | Show phone switches and session controls on Home. |
| `panel_actions` | `bool` | `true` | Show quick actions and remote typing on Home. |
| `panel_timeline` | `bool` | `true` | Fetch and show recent activity on Home. |
| `panel_notifications` | `bool` | `true` | Fetch and show current notifications on Home. |
| `panel_navigation` | `bool` | `true` | Show the sidebar. The settings button and IPC navigation still work when it is hidden. |
| `apps_display` | `select` | `icons_text` | Show icons with app names. Choose `icons` to fit more apps on each page without labels. |
| `executable` | `file` | `""` | Absolute path to the desktop executable or AppImage. Leave it empty to use `nectarlink-desktop` from Noctalia's `PATH`. `~` and shell expressions are not expanded. |

## IPC

With the panel already open, switch to **Messages**:

```sh
noctalia msg plugin vladikchi/nectarlink:controls all navigate messages
```

Replace `messages` with `home`, `calls`, `photos`, `apps`, `deck`, or `guide` to open another section. This event can load data for the section, but cannot send a message, place a call, or execute another phone action.

## Notes

- **Network and privacy:** The plugin reads `~/.local/share/Nectarlink/api-token.json` and sends authenticated HTTP requests only to the desktop app at `127.0.0.1`. The desktop app talks to the phone. The plugin does not read pairing keys or the app database. If Noctalia uses an HTTP proxy, add `127.0.0.1` to its `no_proxy` environment variable. The plugin blocks the request rather than sending the token through the proxy.
- **Files and clipboard:** The plugin uses only the current `text` field of `GET /v1/clipboard`, never a history entry. Text and selected paths go directly to `POST /v1/send`; they are not saved in shared state, logs, or temporary files. Desktop reads the files and talks to the recipient.
- **Processes:** The file picker helper (`pick_files.py`) calls the FileChooser portal and returns local paths on stdout. It receives no credentials and makes no NectarLink requests. Opening the app, timeline, or legacy sharing shortcuts launches `nectarlink-desktop` (or the configured executable). **Linux packages** opens the Nightly 2 release page through `xdg-open`. All these processes use argument arrays without a shell.
- **Phone actions:** Action buttons send requests without an extra confirmation from the plugin. Entering or selecting a number doesn't dial it. Turning off Wi-Fi can disconnect your phone. The hotspot control asks you to choose **On** or **Off** because the phone doesn't report its current hotspot state. Desktop `v0.1.6` retains its native file and clipboard shortcuts only when exactly one device is paired and online. After a timeout, check your phone or PC before trying again; the plugin does not retry the action automatically.
- **Messages:** Chats built from notifications aren't a full message history. The app's privacy settings and Android permissions determine what the plugin can read.
