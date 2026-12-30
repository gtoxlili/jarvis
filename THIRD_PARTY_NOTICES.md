# Third-Party Notices

This project incorporates ideas, provider launch configurations, protocol adaptations, and dependencies from the following open-source projects:

---

## Paseo

- Repository: https://github.com/getpaseo/paseo
- License: Apache License 2.0 (https://www.apache.org/licenses/LICENSE-2.0)

Coding Agent provider discovery, launch configurations, ACP session adaptation details (Copilot CLI, Cursor Agent, Kimi Code, TRAE CLI, OpenCode, Oh My Pi, Gemini CLI, Qwen Code, CodeBuddy, Qoder, MiniMax Code, Kiro, Goose, Cline), and the Pi JSONL RPC adapter logic in `native/AgentProviders.swift`, `native/AgentACP.swift`, and `native/AgentPi.swift` are adapted from Paseo's agent provider implementations under the Apache-2.0 license.

---

## Agent Client Protocol (ACP) & Registry

- Specification & Registry: https://agentclientprotocol.com/
- License: Apache License 2.0

Standard ACP v1 handshake, permission request/response structures, and official CLI entrypoints follow the open Agent Client Protocol specification.

---

## Preact

- Repository: https://github.com/preactjs/preact
- License: MIT License

---

## marked

- Repository: https://github.com/markedjs/marked
- License: MIT License

---

## esbuild

- Repository: https://github.com/evanw/esbuild
- License: MIT License (build-time bundler only)
