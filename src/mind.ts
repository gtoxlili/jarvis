import { AgentProblem, type Client, type EventUpdate, type Update } from './types'

export interface Answer {
  text: string
  model?: string
  recovered?: boolean
  interrupted?: boolean
}

export interface PartialAnswer extends EventUpdate {
  text?: string
  model?: string
}

// Constant session policy — never embeds per-turn timestamps or mutable state so
// every Coding Agent keeps high prompt-cache hit rates across multi-turn chats.
export const TEXT_SESSION_POLICY = [
  '你正在通过 macOS 菜单栏常驻应用与用户直接对话。',
  '用户希望你直接利用本机已配置的环境、文件、工具、Skills 和 MCP 协助完成真实任务。',
  '原则：',
  '- 回答清晰、克制、直接给出结论与关键依据；不要编造未核实的事实或文件状态。',
  '- 任务执行期间如果收到用户的追加消息，区分它是对当前任务的补充/修正还是独立的新请求；已经发生的现实改动如实说明，不要假装撤回。',
  '- 需要确认高风险操作或澄清需求时，简明说明意图与影响。',
].join('\n')

interface HistoryTurn {
  question: string
  additions: string[]
  answer: string
}

// Owns one logical chat room's session continuity, mid-turn follow-ups,
// streaming deltas, cancellation, and compact history restoration if the
// underlying CLI restarts mid-conversation.
export class Mind {
  readonly room = crypto.randomUUID()
  private history: HistoryTurn[] = []
  private activeId?: string
  private controller?: AbortController
  private queuedAdditions: string[] = []
  private sending = false

  constructor(private client: Client) {}

  get busy() {
    return this.sending
  }

  async follow(text: string): Promise<boolean> {
    const trimmed = text.trim()
    if (!trimmed || !this.sending || !this.activeId) return false
    if (!this.client.follow) return false
    try {
      const ok = await this.client.follow(this.activeId, trimmed)
      if (ok) this.queuedAdditions.push(trimmed)
      return ok
    } catch {
      return false
    }
  }

  cancel() {
    this.controller?.abort()
  }

  dispose() {
    this.cancel()
    this.client.forget(this.room)
  }

  // Produces a compact, deterministic transcript summary for cold session restore.
  restoreSummary(): string {
    if (!this.history.length) return ''
    const recent = this.history.slice(-8)
    const lines: string[] = []
    for (const h of recent) {
      lines.push(`用户：${h.question.slice(0, 800)}`)
      for (const a of h.additions) lines.push(`用户补充：${a.slice(0, 400)}`)
      lines.push(`助手：${h.answer.slice(0, 1400)}`)
    }
    return lines.join('\n')
  }

  async ask(
    question: string,
    onProgress: (step: string) => void,
    onPartial: (part: PartialAnswer) => void,
  ): Promise<Answer> {
    const id = crypto.randomUUID()
    const controller = new AbortController()
    this.activeId = id
    this.controller = controller
    this.queuedAdditions = []
    this.sending = true

    let preview = ''
    let seenModel = ''

    try {
      const result = await this.client.run(
        {
          id,
          room: this.room,
          continuing: this.history.length > 0,
          prompt: question,
          policy: TEXT_SESSION_POLICY,
        },
        {
          signal: controller.signal,
          restore: () => this.restoreSummary(),
          update: (packet: Update) => {
            if (controller.signal.aborted) return
            if (packet.step) onProgress(packet.step)
            if (packet.model) {
              seenModel = packet.model
              onPartial({ model: packet.model })
            }
            if (packet.delta !== undefined) {
              preview = packet.replace ? packet.delta : preview + packet.delta
              onPartial({ text: preview })
            }
            if (packet.activity || packet.request || packet.resolved) {
              onPartial({
                activity: packet.activity,
                request: packet.request,
                resolved: packet.resolved,
                decision: packet.decision,
              })
            }
          },
        },
      )
      const answerText = result.text || preview
      this.history.push({
        question,
        additions: [...this.queuedAdditions],
        answer: answerText,
      })
      if (this.history.length > 24) this.history = this.history.slice(-24)
      return {
        text: answerText,
        model: result.model || seenModel || undefined,
        recovered: result.recovered,
      }
    } catch (error) {
      if (controller.signal.aborted) {
        return { text: preview || '已停止', interrupted: true, model: seenModel || undefined }
      }
      const message =
        error instanceof AgentProblem || error instanceof Error
          ? error.message
          : '本机 Agent 未能完成本轮回答'
      return { text: message, interrupted: true, model: seenModel || undefined }
    } finally {
      if (this.activeId === id) {
        this.activeId = undefined
        this.controller = undefined
        this.sending = false
      }
    }
  }
}
