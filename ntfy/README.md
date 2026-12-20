# ntfy

A native Noctalia panel for chatting with ntfy topics. Subscribe to multiple
topics, use different servers and credentials for each, send messages, and
receive Noctalia toast notifications. Copy messages, download attachments, and
send local files from the panel.

![ntfy panel](thumbnail.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `plucafs/ntfy` |
| Entries | Bar widget: `inbox`; panel: `chat`; service: `sync` |
| Minimum Noctalia plugin API | `43` |

## Requirements

`curl` is required for file uploads. Text messages and attachment downloads use
Noctalia’s HTTP API.

## Usage

Add the **ntfy** widget to a bar and click it to open the panel. You can also
open it directly:

```sh
noctalia msg panel-toggle plucafs/ntfy:chat
```

Choose **+ Add a topic…** in the selector above the chat. Each topic has its
own server URL, topic name, and optional authentication. The chat sends to the
selected topic; incoming messages appear in the panel and trigger Noctalia
toast notifications. Select **Edit** beside a topic’s connection status to
change its server or credentials. Messages show their local date and time;
use the copy button on a message to copy its title and text.
The trash button removes a message from this panel’s local history only; it
does not delete the message from the ntfy server.

Received attachments have a **Download** action and are saved to `~/Downloads`.
To send a file, paste its local path into the file field below the composer and
choose **Send file**. Uploads are limited to 15 MB.

## Local development

The community-plugins checkout is a plugin source containing the `ntfy/`
directory. Add the checkout as a path source and enable the plugin:

```sh
noctalia msg plugins source add dev path /path/to/community-plugins
noctalia msg plugins enable plucafs/ntfy
```

Run the manifest/API lint from the repository root with `noctalia plugins lint .`.

## Privacy and network access

- The plugin makes HTTP requests to each configured ntfy server: a streaming
  `GET` for incoming messages, `POST` for text, and `PUT` for file uploads.
  Attachment downloads use `GET`; downloads are limited to 64 MiB.
- File uploads use `curl --data-binary` because Noctalia’s current Luau HTTP
  request binding truncates binary request bodies at NUL bytes. The plugin
  invokes curl with argument-array execution and a short-lived, owner-only
  config file; credentials are not placed in process arguments. The config
  file is removed after the upload finishes; an abrupt shutdown may leave it
  behind in the owner-only plugin data directory.
- Topic names and credentials are saved in `topics.json` in the plugin’s
  private data directory. Noctalia creates that directory as owner-only and
  new files as owner-readable/writable. Credentials are stored as plaintext
  locally; the file is not encrypted.
- Bearer tokens and Basic credentials are sent in HTTP headers. Use HTTPS for
  remote servers. With public ntfy servers, treat topic names as secrets.
  Credentials are sent for attachment downloads only when the attachment URL
  matches the configured ntfy server; external attachment URLs do not receive
  the topic credentials.
- The service retains up to 100 recent messages per topic in Noctalia’s
  in-memory plugin state. Message history is not written to disk.
- A message sent by this plugin is still shown in the chat, but its echoed
  subscription event does not generate another desktop notification.
- The plugin only spawns `curl` for file uploads; it does not launch a UI
  helper or any other external process.

## Notes

Plugin notifications use Noctalia’s toast API. The panel remains the source of
recent message history; notifications are not a persistent notification-center
archive.
