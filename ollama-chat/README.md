# Ollama Chat for Noctalia

Chat with Ollama models straight from your Noctalia bar. Click the bar widget, pick a model, and start talking. It works with local models, with cloud models through your local Ollama server, or directly with the Ollama Cloud API.

## Features

- **Model picker** that lists every model your Ollama server has (local and `:cloud` models).
- **Chat drawer** with a scrollable conversation area and Markdown rendering for replies.
- **Persona support**: point it at a `.txt` or `.md` file and it is sent as the system prompt on every request.
- **Ollama Cloud API mode** with an API key.
- **Send / Clear / Refresh** buttons. Clear wipes the conversation (your persona stays), and Refresh reloads the model list.
- Configurable bar label and glyph.

## Requirements

- Noctalia v5 (plugin API 47)
- [Ollama](https://ollama.com) installed, unless you only use the Cloud API

## Installation

1. Copy the plugin folder into your Noctalia plugins directory:
   ```
   ollama-chat/
   ├── plugin.toml
   ├── drawer.luau
   ├── widget.luau
   └── translations/
       └── en.json
   ```
2. Enable **Ollama Chat** under **Settings → Plugins**.
3. Add the **Ollama Chat** widget to your bar.

## Setup

### Local models

1. Make sure Ollama is running:
   ```
   sudo systemctl start ollama
   ```
   or `ollama serve`.
2. Pull a model, for example:
   ```
   ollama pull gemma3:4b
   ```
3. Open the drawer. Your models appear in the picker.

### Ollama Cloud API

1. Create an API key at [ollama.com](https://ollama.com).
2. In the plugin settings, set:
   - **Ollama Backend URL** to `https://ollama.com`
   - **Ollama API key** to your key
3. Open the drawer and press **Refresh** to load the cloud model list.

The header shows **Local Ollama** or **Ollama Cloud API**, so you always know which mode you're in.

### Persona (optional)

Under the advanced settings, choose a persona file. A `.txt` or `.md` file is sent as-is as the system prompt. The drawer shows `Persona: <file name>` when it has loaded. Files over 64 KiB are rejected.

## Settings

| Setting | Default | What it does |
|---|---|---|
| Ollama Backend URL | `http://127.0.0.1:11434` | Server the plugin talks to |
| Ollama API key | *(empty)* | Only used when the URL is `https://ollama.com` |
| Persona file | *(empty)* | System prompt file |
| Widget label | `Ollama Chat` | Text shown on the bar |
| Widget glyph | `brain` | Bar icon |
| Show glyph | on | Show or hide the icon |

## Troubleshooting

| Problem | Fix |
|---|---|
| Drawer opens blank | A Luau syntax error. Check your last edit for a stray bracket or a missing `end`. |
| "Could not load models" | Ollama isn't running, or the URL is wrong. Run `ollama list` to check. |
| "model not found" | The model list is stale. Press **Refresh**. If Ollama was restarted by hand, check that it uses the same models folder (`OLLAMA_MODELS`). |
| `HTTP 0` on local models | No response came back, most likely because the request timed out. Large models on CPU are slow, so try a smaller model or enable your GPU. |
| Cloud API error 401 | The API key is missing or wrong. |

## License

MIT, by gonzobonzogit.
