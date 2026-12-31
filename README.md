# Jarvis

Your personal voice and desktop assistant in the macOS menu bar.

[Website](https://jarvis.gtio.work) · [Download for macOS (Apple Silicon)](https://github.com/gtoxlili/jarvis/releases/latest) · [中文文档](README.zh-CN.md)

![Jarvis opening a trail in Chrome during a live voice call](docs/media/hero-showcase.png)

Press `⌃⌥V` and talk. Ask Jarvis to open Chrome, scroll down a page, click into a link, or sort screenshots on your desktop while you keep talking. Tuck the window back into the menu bar and the call stays live as a pulsing purple waveform.

Press `⌃⌥J` whenever you prefer to type.

## Install

Download the latest Apple Silicon disk image from [GitHub Releases](https://github.com/gtoxlili/jarvis/releases/latest) and drag **Jarvis.app** into Applications.

- **Requirements**: macOS 26.0+ on Apple Silicon (`arm64`)
- **Signing**: Developer ID signed and notarized by Apple
- **Updates**: Built-in Ed25519 verified auto-updates download in the background and install during an idle moment after active calls and tasks finish

## What Jarvis does

### Live voice (`同频`)

Talk to Jarvis without waiting for one task to finish before saying the next thing. You can interrupt playback mid-sentence, redirect what it is doing ("Leave the other files alone"), or add a separate job ("While you are at it, sort the screenshots on my desktop by date") without cancelling work already underway.

![Jarvis browsing in Chrome during a live voice call](docs/media/voice-resonance.png)

### Text and activity trail

Everything voice can do works in text too, using the exact same local agent, model, permissions, and working directory. Expand the activity trail to inspect each step, tool call, and timing.

![Jarvis sorting desktop screenshots in Finder from text chat](docs/media/chat-activity.png)

## First-run setup

Open **Settings** to connect voice and a local agent.

![Jarvis settings showing Voice, Agent, Pacing, and General tabs](docs/media/settings-providers.png)

### 1. Live voice (Required)

Realtime voice is the core of Jarvis. Pick a provider and paste your API key:

- **OpenAI GPT Live 1.2**: WebRTC or WebSocket (`gpt-live-1.2`)
- **OpenRouter Realtime**: `qwen/qwen3.8-omni-flash-realtime`, GPT Realtime, Gemini Live, Grok Voice, and Muse
- **Alibaba Cloud DashScope**: `qwen3.8-omni-flash-realtime`
- **OpenAI Realtime**: `gpt-realtime` over WebSocket
- **Google Gemini Live**: `BidiGenerateContent` native audio
- **Custom**: any compatible WebRTC or WebSocket endpoint

### 2. Local agent (Required)

Jarvis drives an agent CLI already installed and signed in on your Mac, reusing your existing subscriptions, permissions, Skills, and MCP servers.

Built-in support covers 18 engines: Codex, Claude Code, Antigravity, OpenCode, Oh My Pi, Pi, Gemini CLI, GitHub Copilot CLI, Cursor Agent, Kimi Code, Qwen Code, Tencent CodeBuddy, TRAE CLI, Qoder, MiniMax Code, Kiro CLI, Goose, and Cline. You can also register any local CLI that speaks ACP v1.

### 3. Conversation pacing (Strongly recommended)

Under **Pacing (`节奏`)**, connect TypeSafe Jev (`jev-latest`), OpenRouter System One (`typesafe/jev-latest`), or a compatible endpoint. It helps Jarvis tell a mid-task revision from a new independent request and choose the right pause to report back. Jarvis runs without it, though interruptions and multi-task handoffs feel noticeably sharper when configured.

See [docs/providers.md](docs/providers.md) for full provider and protocol details.

## Local directory layout

All configuration, credentials, and the default working directory live under `~/.jarvis/` (override with `JARVIS_HOME`):

```text
~/.jarvis/
├── config.json         # Agent, voice, pacing, and app preferences
├── credentials.json    # Local API keys (0600 permissions)
├── workspace/          # Default working directory (changeable per session)
├── updates/            # Staged verified updates
├── state/              # Runtime state
└── logs/               # Diagnostics
```

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| `⌃⌥V` | Start or end live voice (`同频`) |
| `⌃⌥J` | Show or hide Jarvis |
| `⌘N` | Start a new text conversation |
| `⌘.` | Stop the active task |

## Build from source

Requires Node.js 22+ and Xcode Command Line Tools on Apple Silicon macOS 26+.

```bash
git clone https://github.com/gtoxlili/jarvis.git
cd jarvis
npm ci
npm run app
open .build/Jarvis.app
```

Run typechecks, TypeScript tests, and native Swift checks:

```bash
npm run test:all
```

## Documentation

- [docs/providers.md](docs/providers.md): Local agents, custom ACP, realtime voice protocols, and pacing endpoints
- [docs/architecture.md](docs/architecture.md): Native Swift bridge, WebGPU soundfield, and process boundaries
- [docs/release.md](docs/release.md): Code signing, Apple notarization, Ed25519 update keys, and GitHub Actions releases

## License

MIT + NO ANTHROPIC License (MITNA-1.0). See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
