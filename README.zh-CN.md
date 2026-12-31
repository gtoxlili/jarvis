# Jarvis

住在 Mac 菜单栏里的私人贾维斯。

[官网](https://jarvis.gtio.work) · [下载 macOS 安装包（Apple Silicon）](https://github.com/gtoxlili/jarvis/releases/latest) · [English README](README.md)

![Jarvis 在同频通话中操作 Chrome 打开湖畔徒步路线](docs/media/hero-showcase.png)

按 `⌃⌥V`，直接开口。让 Jarvis 打开浏览器、往下翻一页、点进想看的链接，或者顺手把桌面上的截图按日期归档。把窗口收进菜单栏，通话不会断，顶部会留下一段跳动的紫色声纹，随时接着说。

不方便说话时，按 `⌃⌥J` 直接打字。

## 安装

前往 [GitHub Releases](https://github.com/gtoxlili/jarvis/releases/latest) 下载最新的 Apple Silicon DMG 安装包，打开后将 **Jarvis.app** 拖入「应用程序」即可。

- **系统要求**：macOS 26.0 及以上，Apple Silicon（`arm64`）
- **签名公证**：已使用 Developer ID 签名并通过 Apple 公证
- **自动更新**：内置经过 Ed25519 校验的应用内更新，后台准备好后会在通话与任务结束的空闲时机自动完成升级

## 体验亮点

### 同频实时语音

不用等上一件事做完再开口。你可以在 Jarvis 说话时直接打断，在执行中途补一句“其他文件先别动”，或者随口再派一件无关的事“对了，顺手把桌面截图按日期收一下”，正在运行的任务不会被粗暴中止。

![同频实时语音通话与浏览器联动](docs/media/voice-resonance.png)

### 文字对话与执行过程

文字和语音共用同一套本地引擎、模型、权限与工作目录。展开「处理过程」，可以随时查看每一步操作与耗时。

![文字对话整理桌面截图并在访达中展示结果](docs/media/chat-activity.png)

## 初次配置

打开「设置与服务」，按顺序接好语音和本机 Agent 即可开始使用。

![Jarvis 设置界面：语音、Agent、节奏与通用](docs/media/settings-providers.png)

### 1. 实时语音（必填）

实时语音是 Jarvis 的核心体验。任选一个服务填入 API Key 即可开启「同频」：

- **OpenAI GPT Live 1.2**：WebRTC / WebSocket（`gpt-live-1.2`）
- **OpenRouter Realtime**：`qwen/qwen3.8-omni-flash-realtime`、GPT Realtime、Gemini Live、Grok Voice、Muse
- **阿里云百炼 DashScope**：`qwen3.8-omni-flash-realtime`
- **OpenAI Realtime**：WebSocket 直连（`gpt-realtime`）
- **Google Gemini Live**：原生双向音频协议（`BidiGenerateContent`）
- **自定义服务**：支持任意兼容上述协议的端点

### 2. 本机 Agent（必填）

Jarvis 直接调用你 Mac 上已安装并登录的本地 Agent，完整复用你现有的订阅、权限、Skills 与 MCP 工具。

内置支持 18 种主流引擎：Codex、Claude Code、Antigravity、OpenCode、Oh My Pi、Pi、Gemini CLI、GitHub Copilot CLI、Cursor Agent、Kimi Code、Qwen Code、腾讯 CodeBuddy、TRAE CLI、Qoder、MiniMax Code、Kiro CLI、Goose、Cline，并支持添加任意兼容 ACP v1 的自定义命令。

### 3. 对话节奏（强烈推荐）

在「节奏」中接入 TypeSafe 的 Jev（`jev-latest`）、OpenRouter System One（`typesafe/jev-latest`）或任意兼容服务。它能更准确地区分你是在补充原任务、改口还是另派新活，并选在合适停顿开口汇报。暂不配置也能先用，但配好后通话中的插话和多任务衔接会自然很多。

详细协议与引擎清单见 [docs/providers.md](docs/providers.md)。

## 本地目录结构

Jarvis 将所有配置、凭据与默认工作区统一保存在 `~/.jarvis/` 下（可通过环境变量 `JARVIS_HOME` 覆写）：

```text
~/.jarvis/
├── config.json         # Agent、语音、节奏与应用偏好
├── credentials.json    # 本地 API 密钥（0600 权限）
├── workspace/          # 默认工作目录（可随时切换）
├── updates/            # 校验后的更新暂存
├── state/              # 运行状态
└── logs/               # 诊断日志
```

## 快捷键

| 快捷键 | 作用 |
| --- | --- |
| `⌃⌥V` | 开始或结束「同频」语音 |
| `⌃⌥J` | 呼出或收起 Jarvis |
| `⌘N` | 新建文字对话 |
| `⌘.` | 停止当前任务 |

## 从源码构建

需要 Apple Silicon Mac（macOS 26+）、Node.js 22+ 与 Xcode Command Line Tools。

```bash
git clone https://github.com/gtoxlili/jarvis.git
cd jarvis
npm ci
npm run app
open .build/Jarvis.app
```

运行类型检查、TypeScript 测试与原生 Swift 测试：

```bash
npm run test:all
```

## 相关文档

- [docs/providers.md](docs/providers.md)：内置引擎、自定义 ACP、实时语音与节奏服务协议说明
- [docs/architecture.md](docs/architecture.md)：原生 Swift 架构、WebGPU 声场与隔离边界
- [docs/release.md](docs/release.md)：签名、公证、Ed25519 更新密钥与 GitHub Actions 自动发版

## 开源许可

MIT + NO ANTHROPIC License (MITNA-1.0)，详见 [LICENSE](LICENSE) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
