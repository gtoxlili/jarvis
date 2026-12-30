# Providers Guide

## 1. Local Coding Agents

Jarvis invokes local CLIs already installed and authenticated on your Mac. Discovery inspects both your interactive login shell `PATH` (`zsh -lic` / `$SHELL`) and standard macOS installation locations (Homebrew `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, `~/.bun/bin`, `~/.cargo/bin`, `nvm`, `volta`, `mise`, `asdf`, `fnm`, pnpm/npm global bins).

If an installed agent is still not detected (e.g., custom wrapper script), open **Settings → Agent → 指定可执行路径…** to point directly to its executable, or run **诊断检查** to see the searched paths and `--version` output.

### Built-In Coding Agents

| Provider | Binary | Native Permission Modes | Mid-Turn Steer |
| --- | --- | --- | --- |
| Codex | `codex` | Full Access (`full-access`), Workspace Auto (`auto`), Ask (`auto-review`) | Yes |
| Claude Code | `claude` | Bypass Permissions (`bypassPermissions`), Auto (`auto`), Accept Edits (`acceptEdits`), Default (`default`), Plan (`plan`) | Yes |
| Antigravity | `agy` / `antigravity` | Full Access (`full-access`), Ask (`ask`) | ACP capability |
| OpenCode | `opencode` | Full Access (`full-access`), Ask (`ask`) | Yes (ACP steering) |
| Oh My Pi | `omp` | Full Access (`full-access`), Ask (`ask`) | Yes (ACP steering) |
| Pi | `pi` | Full Access (`full-access`), Ask (`ask`) | Yes (Pi RPC steer) |
| Gemini CLI | `gemini` | Full Access (`full-access`), Ask (`ask`) | ACP capability |
| GitHub Copilot CLI | `copilot` | Full Access (`full-access`), Ask (`ask`) | ACP capability |
| Cursor Agent | `cursor-agent` / `agent` | Full Access (`full-access`), Ask (`ask`) | ACP capability |
| Kimi Code | `kimi` | Full Access (`full-access`), Ask (`ask`) | ACP capability |
| Qwen Code | `qwen` | Full Access (`full-access`), Ask (`ask`) | ACP capability |
| Tencent CodeBuddy | `codebuddy` | Full Access (`full-access`), Ask (`ask`) | ACP capability |
| TRAE CLI | `trae-cli` / `trae` | Full Access (`full-access`), Ask (`ask`) | ACP capability |
| Qoder | `qodercli` / `qoder` | Full Access (`full-access`), Ask (`ask`) | ACP capability |
| MiniMax Code | `minimax-code` / `minimax` | Full Access (`full-access`), Ask (`ask`) | ACP capability |
| Kiro CLI | `kiro-cli` / `kiro` | Full Access (`full-access`), Ask (`ask`) | ACP capability |
| Goose | `goose` | Full Access (`full-access`), Ask (`ask`) | ACP capability |
| Cline | `cline` | Full Access (`full-access`), Ask (`ask`) | ACP capability |

### Custom ACP Agents

Any CLI implementing [Agent Client Protocol v1](https://agentclientprotocol.com/) can be added in **Settings → Agent → 自定义** by specifying its display name, executable command (or absolute path), and launch arguments (for example `acp` or `--experimental-acp`).

---

## 2. Realtime Voice Providers (`同频`)

Jarvis supports four wire protocols under one unified voice UI:

| Preset | Wire Protocol | Default Endpoint | Collaboration Path |
| --- | --- | --- | --- |
| **OpenAI GPT Live 1.2** | `openai_live_webrtc` (or `openai_live_ws`) | `https://api.openai.com/v1/live/sessions` | Native `delegation: { type: "client" }` |
| **OpenRouter Realtime** | `openai_realtime_ws` (GA schema) | `wss://openrouter.ai/api/alpha/realtime` | Function calling (`qwen/qwen3.8-omni-flash-realtime`, GPT Realtime, Gemini Live, Grok Voice) or Native Muse delegation (`meta/muse-realtime-voice-1.0`) |
| **Alibaba Cloud DashScope** | `openai_realtime_ws` (DashScope schema) | `wss://dashscope.aliyuncs.com/api-ws/v1/realtime` (or regional `dashscope-intl.aliyuncs.com` / workspace URL) | Function calling (`qwen3.8-omni-flash-realtime`, 16kHz in / 24kHz out) |
| **OpenAI Realtime Direct** | `openai_realtime_ws` (GA schema) | `wss://api.openai.com/v1/realtime` | Function calling (`gpt-realtime`, 24kHz PCM) |
| **Google Gemini Live** | `gemini_live_ws` (`BidiGenerateContent`) | `wss://generativelanguage.googleapis.com/ws/...` | Function calling (`gemini-2.5-flash-native-audio-*`, 16kHz in / 24kHz out) |
| **Custom Compatible** | Any of the above | User-configured `https://` or `wss://` (or `localhost` `http://`/`ws://`) | Configurable dialect, sample rate, VAD, transcription & delegation mode |

### Protocol Quirks Handled Automatically
- **OpenRouter + Qwen3.8 Omni**: Automatically configures 16kHz PCM16 input and omits `audio.input.transcription` when set to `auto` (OpenRouter rejects non-null transcription objects on Qwen).
- **OpenRouter + Gemini Live**: Sends `session.update` first, avoids unsupported `response.cancel` on barge-in (flushes local `AVAudioPlayerNode` immediately instead), and omits `response.create` after `function_call_output`.
- **Both GA and Beta/DashScope Events**: Accepts both `response.output_audio.delta` / `response.output_audio_transcript.delta` and `response.audio.delta` / `response.audio_transcript.delta`.

---

## 3. Decision Model Providers (Optional)

Any service compatible with the TypeSafe System One choice-probability schema can be configured under **Settings → 决策**:

- **TypeSafe Direct**: `https://api.typesafe.ai/v1/systemone` (models discovered from `/v1/models`, e.g., `jev-latest`, `jev-preview`). Alias resolution (e.g., requesting `jev-latest` and receiving `jev-1.16.0` in `response.model`) is handled automatically.
- **OpenRouter System One**: `https://openrouter.ai/api/v1/systemone` (e.g., `typesafe/jev-latest`, `typesafe/jev-1.16`, `typesafe/jev-1.14`, `typesafe/jev-1.13`).
- **Custom Endpoint**: Any HTTPS (or localhost HTTP) System One compatible endpoint.
