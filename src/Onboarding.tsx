import { useState } from 'preact/hooks'
import { ArrowUpRight, Refresh, Signature, Sliders } from './LineMarks'
import { native } from './bridge'
import { AgentLight } from './AgentPicker'
import type { Agents } from './types'

const featuredIds = ['codex', 'claude', 'agy', 'opencode', 'kimi', 'gemini']

export function Onboarding({
  agents,
  onUpdated,
  onOpenSettings,
  notify,
}: {
  agents: Agents
  onUpdated: (next: Agents) => void
  onOpenSettings: () => void
  notify: (msg: string) => void
}) {
  const [scanning, setScanning] = useState(false)
  const featured = featuredIds
    .map((id) => agents.providers.find((p) => p.id === id))
    .filter((p): p is NonNullable<typeof p> => !!p)

  const rescan = async () => {
    setScanning(true)
    try {
      const next: Agents = await native('agents', { refresh: true })
      onUpdated(next)
      if (next.installedCount > 0) {
        notify(`已检测到 ${next.installedCount} 个可用 Agent`)
      } else {
        notify('仍未在常见路径中找到 Agent，可在设置中手动指定路径')
      }
    } catch (e) {
      notify((e as Error).message)
    } finally {
      setScanning(false)
    }
  }

  return (
    <section class="onboarding scroll" aria-label="开始使用 Jarvis">
      <div class="onboardingHero">
        <Signature online={false} />
        <h2>为 Jarvis 接入一个本地引擎</h2>
        <p>
          Jarvis 直接调用电脑上已安装的 Agent 帮你操作应用、整理文件或写代码，复用你现有的登录状态、Skills 与 MCP。装好任意一个后点重新检测即可开始。
        </p>
      </div>

      <div class="between">
        <button class="primary" disabled={scanning} onClick={rescan}>
          <Refresh size={14} />
          {scanning ? '正在检测…' : '重新检测本机 Agent'}
        </button>
        <button class="chip" onClick={onOpenSettings}>
          <Sliders size={13} />
          手动指定路径 / 自定义
        </button>
      </div>

      <div class="stack" style="gap: 8px">
        {featured.map((p) => (
          <div class="installCard" key={p.id}>
            <div class="between">
              <div class="row" style="gap: 7px">
                <AgentLight profile={p} />
                <b>{p.title}</b>
              </div>
              {p.docsURL && (
                <button
                  class="agentLink small"
                  onClick={() => void native('agentURL', { url: p.docsURL })}
                >
                  文档 <ArrowUpRight size={11} />
                </button>
              )}
            </div>
            {p.installCommand && (
              <div class="cmdRow">
                <code title={p.installCommand}>{p.installCommand}</code>
                <button
                  class="chip"
                  onClick={() =>
                    native('agentCopy', { text: p.installCommand }).then(() =>
                      notify(`已复制 ${p.shortTitle} 安装命令`),
                    )
                  }
                >
                  复制
                </button>
              </div>
            )}
            <small>安装后在终端运行 `{p.loginCommand}` 完成登录。</small>
          </div>
        ))}
      </div>

      <small style="text-align: center; padding: 4px 0 6px">
        共支持 {agents.providers.length} 种本地引擎及自定义命令。接好本地引擎并配置实时语音，即可唤醒完整的 Jarvis；同时推荐配好 Jev 节奏服务以获得最自然的插话体验。
      </small>
    </section>
  )
}
