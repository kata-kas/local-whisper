# local-whisper

> Fork of [luisalima/local-whisper](https://github.com/luisalima/local-whisper) by Luisa Lima, with Claude-powered meeting summaries, CI linting and security hardening.

A fast, fully-local speech-to-text dictation tool for macOS with voice commands, powered by [whisper.cpp](https://github.com/ggml-org/whisper.cpp). No subscriptions, no cloud — just local transcription optimized for Apple Silicon.

Hold **Right Cmd**, speak, release — text appears at your cursor.

## Features

- **Hold-to-dictate**: Hold a modifier key to record, release to transcribe and insert
- **Voice commands**: Say "voice command note buy coffee" to save a note, "voice command open app Safari" to launch apps, and more — fully customizable
- **Live preview**: Streaming overlay shows partial transcription while you speak
- **Recording indicator**: Pulsing red dot and elapsed timer in the overlay
- **Multi-language**: English, Portuguese, and auto-detect with preferred language fallback
- **App-aware processing**: Auto-capitalizes in most apps, skips in terminals and code editors
- **LLM refinement** (optional): Clean up dictated text with a local LLM via [Ollama](https://ollama.com) — fixes punctuation, removes filler words, formats numbered lists
- **Text post-processing**: Remove filler words (um, uh, hmm), clean whitespace
- **Custom vocabulary**: Provide a prompt file to improve recognition of domain-specific terms
- **Auto-stop on silence**: Automatically stops recording after 3 seconds of silence
- **Menu bar**: Waveform icon shows recording status (turns red), click for settings and recent dictations
- **Recent dictations**: View and re-paste your last 10 dictations from the menu bar
- **Fully local**: All processing on-device via whisper.cpp — nothing leaves your machine

## Voice Commands

Voice commands turn dictation into actions. All commands start with **"voice command"** to prevent false matches on normal speech.

| Say | What happens |
|-----|-------------|
| "voice command note buy coffee" | Saves to `~/whisper_notes.md` |
| "voice command remind call mom" | Creates a Reminder in the Reminders app |
| "voice command open app Safari" | Launches or focuses an app |
| "voice command copy" | Fires Cmd+C |
| "voice command paste" | Fires Cmd+V |
| "voice command select all" | Fires Cmd+A |
| "voice command undo" | Fires Cmd+Z |
| "voice command cancel" | Discards the current dictation (works mid-sentence) |

Voice commands are fully customizable — edit `~/.hammerspoon/local_whisper_actions.lua` to add your own. The config auto-reloads when you save.

For a full guide on writing custom commands, see **[docs/VOICE_COMMANDS.md](docs/VOICE_COMMANDS.md)**.

## Requirements

- macOS (Apple Silicon recommended — tested on M4)
- [Homebrew](https://brew.sh)

## Install

```bash
git clone https://github.com/kata-kas/local-whisper.git && cd local-whisper && ./install.sh
```

The installer handles everything: Homebrew dependencies, building whisper.cpp, downloading models, and setting up Hammerspoon. It then runs `setup.sh` which walks you through choosing your trigger key, microphone, and granting permissions.

To change the trigger key or re-run setup later:

```bash
./setup.sh
```

<details>
<summary>Manual install (if you prefer)</summary>

```bash
# 1. Dependencies
brew install ffmpeg cmake git
brew install --cask hammerspoon

# 2. Build whisper.cpp
cd ~
git clone --depth 1 --branch v1.9.6 https://github.com/ggml-org/whisper.cpp  # pinned; see install.sh
cd whisper.cpp
cmake -B build
cmake --build build -j --config Release

# 3. Download model (~1.5 GB)
./models/download-ggml-model.sh medium

# 4. Optional: download tiny model for faster live preview
./models/download-ggml-model.sh tiny

# 5. Copy Hammerspoon config
cp hammerspoon/init.lua ~/.hammerspoon/init.lua
cp -R hammerspoon/local_whisper ~/.hammerspoon/
```

</details>

## Uninstall

```bash
./uninstall.sh
```

Removes Hammerspoon config, `~/.local-whisper/` settings, and temp files. Optionally removes `~/whisper.cpp`. Does not uninstall Homebrew packages.

## Setup

### Permissions (System Settings > Privacy & Security)

| App | Permission |
|-----|-----------|
| Hammerspoon | Accessibility, Microphone |
| Terminal (or your terminal app) | Accessibility (for `hs` CLI) |

### Hammerspoon CLI

Open Hammerspoon console and run once:

```lua
hs.ipc.cliInstall()
```

This installs the `hs` command-line tool used for IPC.

### Audio device

The default `:default` uses your system input device — this is recommended as it survives dock/undock and audio device changes. To use a specific device, find its index:

```bash
ffmpeg -f avfoundation -list_devices true -i ""
```

Then update `AUDIO_DEVICE` in `~/.hammerspoon/local_whisper/config.lua` (e.g., `:0`, `:1`).

## Menu bar

A waveform icon in the menu bar shows recording status (turns red when recording). Click it to:

- See current language, model, output mode, enter mode, and LLM refine status
- Click any setting to cycle it
- View and re-paste recent dictations
- Open the settings overlay
- Reload voice commands
- Emergency stop

All settings are accessible from the menu bar — no keyboard shortcuts needed.

## Custom vocabulary prompt

Create `~/.local-whisper/prompt` with terms whisper should recognize better:

```
Claude, Hammerspoon, whisper.cpp, ffmpeg, macOS, Lua, Anthropic
```

This is passed as `--prompt` to whisper-cli for both partial and final transcription. Adding your voice command trigger words here improves recognition.

## LLM refinement (optional)

If you have [Ollama](https://ollama.com) installed, you can enable LLM-powered text cleanup. After transcription, the text is sent to a local LLM that fixes punctuation, removes filler words, and formats numbered lists — all on-device.

1. Install Ollama: `brew install ollama`
2. Pull a model: `ollama pull gemma3:4b` (small, fast, good at text cleanup)
3. Start Ollama: `ollama serve` (or `brew services start ollama`)
4. Toggle in the menu bar or click **refine** in the overlay

Refinement only runs on text longer than 50 characters. Short dictations are inserted as-is.

### Customizing refinement

| File | What it does |
|------|-------------|
| `~/.local-whisper/refine` | ON/OFF state (also togglable from menu bar / overlay) |
| `~/.local-whisper/refine_model` | Ollama model to use (default: `gemma3:4b`) |
| `~/.local-whisper/refine_prompt` | Custom instructions for the LLM |

## Meeting mode (optional)

Captures call audio (Zoom, Meet, Teams…) and your microphone, and transcribes both **live**, Granola-style:

- **Me / Them**: your mic is labelled **Me**, call audio is **Them** (speaker separation by source, not by voice: several remote people all show as Them)
- **Streaming**: a grey live line updates about every second while someone talks; when they pause it becomes a final, timestamped line
- **Fast**: a resident `whisper-server` keeps the model loaded on a private Unix socket (no network port). It uses `ggml-large-v3-turbo-q5_0` if present (the installer downloads it), otherwise your dictation model
- **Speakers instead of headphones**: lines your mic picks up from the call are detected and dropped as echo
- Transcripts are saved to `~/.local-whisper/meetings/` with speaker labels, plus an optional summary (below)

**How call audio is captured**

- **macOS 14.4+ (default):** a small helper (`tools/system-audio-capture.swift`) records what your Mac plays with a Core Audio process tap. No virtual driver, and your output device is never switched. The first meeting may ask you to allow **local-whisper system audio** under *System Settings › Privacy & Security › Screen & System Audio Recording*. If a meeting captures only silence, local-whisper tells you how to fix it.
- **Older macOS, or as a fallback:** the [BlackHole](https://github.com/ExistentialAudio/BlackHole) virtual driver plus an automatic Multi-Output Device; output is switched only while recording. To force this path when BlackHole is installed: `echo blackhole > ~/.local-whisper/call_audio`.
- The native helper requests permission for itself through an undocumented macOS function, because Hammerspoon doesn't declare the system-audio permission. If a future macOS update breaks this, use the BlackHole fallback.

## Meeting summaries with Claude (optional)

Meeting mode can summarize transcripts with the [Claude Code](https://claude.com/claude-code) CLI instead of Ollama. **This sends the meeting transcript to Anthropic** — everything else stays local.

1. Install and log in to Claude Code (`claude` on your PATH, e.g. `~/.local/bin/claude`)
2. Click **Meeting summary** in the menu bar to switch from Ollama to Claude (or `echo claude > ~/.local-whisper/summary_provider`)

| File | What it does |
|------|-------------|
| `~/.local-whisper/summary_provider` | `ollama` (default, local, needs LLM Refine ON) or `claude` |
| `~/.local-whisper/summary_model` | Claude model alias (default: `sonnet`) |

The summary runs `claude -p` with built-in tools, MCP servers, hooks, plugins and your Claude settings disabled (`--tools '' --restricted --strict-mcp-config --safe-mode`) and a 3-minute timeout; the transcript is always saved even if summarization fails. For long-lived unattended use, consider `claude setup-token`.

## Faster live preview

By default, partial transcription uses the same model as final transcription. For faster live preview, download a smaller model:

```bash
cd ~/whisper.cpp/models
./download-ggml-model.sh tiny
```

The system automatically picks the smallest available model (tiny > base > small) for partials while keeping your chosen model for the final transcription.

## App-aware text processing

Post-processing adapts to the frontmost application when you start recording:

- **Terminals** (Terminal, iTerm2, Warp): skips auto-capitalize (commands are lowercase)
- **Code editors** (VS Code, Xcode, Zed, Sublime Text): skips auto-capitalize
- **Everything else**: auto-capitalizes first letter, removes filler words

The active app is also available in voice command hooks as `ctx.appName` and `ctx.appBundleID`.

## Writing custom voice commands

Edit `~/.hammerspoon/local_whisper_actions.lua` to add your own commands. The file returns a table with hooks that run on each dictation:

```lua
return {
    beforeInsert = function(ctx)
        -- Match and handle commands here
    end,
    actions = { },
    afterInsert = function(ctx)
        -- Post-insertion logic (logging, etc.)
    end,
}
```

### Hook context

| Field / Method | Description |
|---------------|-------------|
| `ctx.text` | Current text (mutable via `ctx:setText()`) |
| `ctx.textLower` | Lowercase version for case-insensitive matching |
| `ctx.originalText` | Original transcription (immutable) |
| `ctx.appName` | App name where dictation started (e.g. "Safari") |
| `ctx.appBundleID` | Bundle ID (e.g. "com.apple.Safari") |
| `ctx:setText(text)` | Replace text before insertion |
| `ctx:disableInsert()` | Skip cursor insertion (for command-only actions) |
| `ctx:appendToFile(path, line)` | Append a line to a file (creates parent dirs) |
| `ctx:launchApp("Safari")` | Launch or focus an app |
| `ctx:runShell("cmd", input)` | Run a shell command with optional stdin |
| `ctx:keystroke({"cmd"}, "a")` | Fire a keystroke |
| `ctx:notify("msg")` | Show a notification |
| `ctx.handled` | Set to `true` to skip remaining actions |

The config auto-reloads when you save the file. For more patterns and examples, see **[docs/VOICE_COMMANDS.md](docs/VOICE_COMMANDS.md)**.

## How it works

```
Modifier key hold/release (detected by Hammerspoon eventtap)
  → ffmpeg records chunked WAV segments (1s each)
  → Partial transcription loop: concat latest chunks → whisper-cli (tiny model)
  → On release: concat all chunks → final whisper-cli transcription (chosen model)
  → Post-processing: remove fillers, capitalize, app-aware adjustments
  → Optional LLM refinement via Ollama (punctuation, formatting, cleanup)
  → Voice command hooks: beforeInsert → actions → text insertion → afterInsert
  → Text inserted at cursor via paste (Cmd+V) or keystroke
```

## Auto-stop on silence

Recording automatically stops after 3 consecutive seconds of silence (< -40 dB). This is useful for hands-free dictation. Configure thresholds in `~/.hammerspoon/local_whisper/config.lua`:

```lua
local AUTO_STOP_SILENCE_SECONDS = 3
local AUTO_STOP_THRESHOLD_DB = -40
```

## Troubleshooting

- **No transcription output**: Check `$TMPDIR/whisper-dictate/whisper-dictate.log` for errors (run `echo $TMPDIR` to find the path)
- **ffmpeg exits immediately (code 251)**: `AUDIO_DEVICE` is missing the colon prefix — use `:0` not `0`. The `:` tells avfoundation it's an audio device.
- **Wrong microphone**: Run `ffmpeg -f avfoundation -list_devices true -i ""` and update `AUDIO_DEVICE` in `local_whisper/config.lua` (or use `:default`)
- **Trigger key does nothing**: Accessibility permission may need toggling. Go to System Settings > Privacy & Security > Accessibility, toggle Hammerspoon **OFF then ON**, then run `hs.reload()` in the Hammerspoon console
- **External keyboard mapping**: Some keyboards (e.g., Logitech MX Keys) send non-standard modifier flags. Try different `TRIGGER_KEY` values (`rightAlt`, `rightCmd`, `rightCtrl`) in `local_whisper/config.lua`
- **`hs` command not found**: Run `hs.ipc.cliInstall()` in Hammerspoon console
- **Voice commands not triggering**: Check the log to see what whisper transcribed — add command words to `~/.local-whisper/prompt`
- **Overlay not appearing**: Hammerspoon may need Accessibility permission re-granted after updates

## Disclaimer

This project was **vibe-coded** — built quickly with AI assistance for personal use. It works on my machine (M4 MacBook Pro), it might work on yours. PRs and issues welcome.

## License

[MIT](LICENSE). Originally created by [Luisa Lima](https://github.com/luisalima/local-whisper); this fork keeps the original copyright notice.
