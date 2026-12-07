# Ollama Chat

Chat with Ollama models straight from the Noctalia bar. Pick any local or cloud model, give it an optional persona,
and read replies as they stream in, without leaving your desktop.

## Plugin

| Field | Value |
| --- | --- |
| ID | `gonzobonzogit/ollama-chat` |
| Entries | Bar widget: `gonzobonzogit/olama-chat:bar`; panel: `gonzobonzogit/ollama-chat:drawer` |

- This plugin has no launcher provider,so there is no launcher prefix

## Requirements

- `ollama`: a running [Ollama](https://ollama.com) server (`sudo systemctl start ollama` or `ollama serve`). The
  plugin talks to it over HTTP at `http://127.0.0.1:11434` by default.
- At least one model, for example `ollama pull gemma3:4b`. Cloud models such as `deepseek-v4.1-flash:cloud` work
  through the local server after `ollama signin`.
- Optional: an Ollama API key, only if you want to talk to the Ollama Cloud API directly instead of a local server.

## Usage

Add the **Ollama Chat** widget to your bar in Settings, then click it to open the chat drawer. You can also toggle
the drawer from a terminal or a keybind:

```sh
noctalia msg panel-toggle gonzobonzogit/ollama-chat:drawer
```

In the drawer:

| Control | What it does |
| --- | --- |
| Model picker | Lists every model the server reports. Switching models starts a new conversation. |
| Message box | Type a message and press Enter or **Send**. The reply streams in live and renders Markdown. |
| **Clear** | Empties the conversation. The persona is kept. |
| **Refresh** | Reloads the model list, for example after pulling a new model or changing the server URL. |

The header shows **Local Ollama** or **Ollama Cloud API**, so you can see which backend you're using.

### Using the Ollama Cloud API directly

Set **Ollama Backend URL** to `https://ollama.com`, enter your key in **Ollama API key**, then press **Refresh** in
the drawer to load the cloud model list.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `ollama_base_url` | `string` | `http://127.0.0.1:11434` | Ollama server root. A trailing `/api` is optional. Use `https://ollama.com` for the Cloud API. |
| `api_key` | `string` | empty | Secret. Sent as a Bearer token only when the URL is exactly `https://ollama.com` or `https://ollama.com/api`. |
| `persona_file` | `file` | empty | Advanced. A `.txt` or `.md` file sent as the system prompt on every request. Maximum 64 KiB. |
| `label` | `string` | `Ollama Chat` | Bar widget text. Hidden on vertical bars. |
| `glyph` | `glyph` | `brain` | Bar widget icon. |
| `show_glyph` | `bool` | `true` | Show or hide the icon. |

## IPC

The bar widget handles two events, sent to the focused output's widget:

```sh
noctalia msg plugin gonzobonzogit/ollama-chat:bar focused toggle    # open or close the drawer
noctalia msg plugin gonzobonzogit/ollama-chat:bar focused settings  # open this plugin's settings
```

## Notes

- **Network:** the plugin only makes HTTP requests to the configured server: `GET /api/tags` for the model list and
  a streaming `POST /api/chat` for replies. Nothing else is contacted.
- **Files:** it reads the persona file if one is set. It writes no files and spawns no processes.
- **Privacy:** conversations stay in memory and are lost when the shell restarts. When using the direct Ollama cloud API, prompts and responses are sent to `ollama.com`
- Thinking is turned off (`think = false`) so models such as gemma4 answer directly.
- **"model not found":** press **Refresh**. If you restarted Ollama by hand, make sure it uses the same models
  folder (`OLLAMA_MODELS`).
