# Architecture & Security Boundaries

## 1. Three-Role Intelligence Separation

```
User (Text / Realtime Voice)
   │
   ├── Text Chat ─────────────────────────────────────────────┐
   │                                                          ▼
   └── Realtime Voice (同频)                            Coding Agent Host
         ├── WebRTC (GPT Live 1.2)                       (Codex / Claude / ACP / Pi)
         ├── Native WebSocket + AVAudioEngine            • Shared model, effort,
         │    • OpenRouter (Qwen3.8 Omni / GPT / ...)      permission mode & cwd
         │    • Alibaba DashScope (Qwen Omni)            • User's own Skills & MCP
         │    • OpenAI Realtime / GPT Live WS            • Deterministic TurnAccess
         │    • Google Gemini Live                       • AgentInbox (steer vs queue)
         │                                                    ▲
         └── Optional Decision Engine (System One) ───────────┘
              • Overlap relation (extend / revise / separate / progress / stop / aside)
              • Missed delegation recovery
              • Delivery pacing (now / gap / later / silent)
```

### Why Three Decoupled Roles?
1. **Coding Agent** owns deep reasoning, file inspection, edits, commands, and tool ecosystems. Switching the voice model never changes which Coding Agent executes work or resets its configuration.
2. **Realtime Model** owns natural speech-to-speech interaction.
   - Models with native client delegation (`gpt-live-1.2`, `meta/muse-realtime-voice-1.0`) emit delegation events directly.
   - Models without native delegation (Qwen3.8 Omni Flash Realtime, OpenAI Realtime, DashScope, Gemini Live) collaborate with the local Coding Agent through **three non-blocking function tools**:
     - `delegate_task(request)`: hands the task/supplement/correction to `AgentVoice` -> `AgentInbox` and returns immediately (`<50ms`) so voice never blocks.
     - `check_task_status()`: reports live running state, queued tasks, current step, and whether the agent is waiting for user approval.
     - `cancel_task(scope)`: cancels `current`, `queued`, or `all` tasks cleanly without claiming executed side effects were undone.
   - Completed Coding Agent results are injected back into the voice session for concise spoken reporting while full Markdown + `ActivityTrail` stay in the local transcript ledger.
3. **Decision Model** is an optional fast classifier following the System One choice-probability protocol. When disabled, unconfigured, or unreachable:
   - Jarvis never falls back to keyword/regex intent lists and never silently forwards data elsewhere.
   - Follow-ups route directly to the running Coding Agent (via mid-turn `steer` when supported, or sequential queueing), pending permission dialogs remain answerable, and completed answers are spoken at the next natural pause.

## 2. Security & Process Isolation

| Boundary | Enforcement |
| --- | --- |
| **API Keys** | Stored locally in `~/.jarvis/credentials.json` (`0600` POSIX permissions inside `0700` `~/.jarvis/`). Never written to `config.json`, never sent to `WKWebView`, never logged, and never injected into Coding Agent child processes. |
| **WebView CSP** | `connect-src 'none'`; `WKWebView` loads only bundled local assets. All HTTPS/WSS API calls (Realtime WebSocket, GPT Live SDP exchange, model discovery, Decision requests, auto-update fetches) execute inside native Swift. |
| **Audio Privacy** | Hardware microphone capture activates only during an explicitly user-initiated voice call and is revoked natively on hangup, screen sleep, system sleep, or heartbeat timeout. |
| **Decision Privacy** | Only short user utterances and numeric task IDs cross to the Decision endpoint — never code, local files, tool outputs, approval form inputs, or credentials. |
| **Local Directory Layout** | Independent Bundle ID (`work.gtio.jarvis`), global hotkeys (`⌃⌥J` / `⌃⌥V`), and unified `~/.jarvis/` home (`config.json`, `credentials.json`, `workspace/`, `updates/`, `state/`, `logs/`, overridable via `JARVIS_HOME`). |

## 3. Prompt-Cache Discipline

- Session instructions (`TEXT_SESSION_POLICY` and `AgentVoice.defaultVoicePolicy`) are static per session without per-turn timestamps or volatile metadata.
- Mid-turn supplements append through each provider's native turn-steering or append-only thread boundary instead of rewriting prior turns.
