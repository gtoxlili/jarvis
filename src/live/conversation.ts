import type { Dict } from '../types'

export interface Fragment {
  speaker: 'me' | 'assistant' | 'report' | 'agent'
  text: string
  start: number
  end: number
  newLine?: boolean
  steps?: string[]
  turn?: string
}

export function captionsFor(parts: readonly Fragment[]) {
  const rows: Fragment[] = []
  const last: Partial<Record<Fragment['speaker'], Fragment>> = {}
  for (const part of parts) {
    const prior = last[part.speaker]
    if (prior && !part.newLine && part.start - prior.end < 1450 && prior.text.length < 180) {
      prior.text += part.text
      prior.end = part.end
    } else {
      const row = { ...part }
      rows.push(row)
      last[part.speaker] = row
    }
  }
  return rows.filter((row) => row.text.trim().length > 0)
}

export type Delegation = { type: 'delegate'; delegation: string; input: number; changes: string }
export type Signal =
  | { type: 'caption'; part: Fragment; speech?: number; serial?: number; reply?: string }
  | Delegation

// GPT Live accepts ~500 tokens per event. Split UTF-8 cleanly between facts;
// overly long outputs stay in the local transcript ledger.
const encoder = new TextEncoder()
const partBuffer = new Uint8Array(410)
function updates(text: string) {
  const parts: string[] = []
  while (text) {
    if (parts.length === 12) return ['完整回答较长，已放在「字幕与过程」里。']
    const { read } = encoder.encodeInto(text, partBuffer)
    let end = read
    if (read < text.length) {
      const head = text.slice(0, read)
      const cut = Math.max(head.lastIndexOf('\n'), head.lastIndexOf('。'), head.lastIndexOf('；'))
      if (cut >= read / 2) end = cut + 1
    }
    parts.push(text.slice(0, end))
    text = text.slice(end)
  }
  return parts
}

// Tracks transcript segments and native client delegations for GPT Live WebRTC.
export class Conversation {
  private fragments: Fragment[] = []
  private seen = new Set<string>()
  private delegated = new Set<string>()
  private lastWord = -1
  private lastEnd = -1
  private lastCut = -1
  private revision = 0
  private serial = 0
  private reply = ''
  private pending = false
  private active?: { id: string; input: number; steps: string[]; stale?: boolean; live: string | null }

  constructor(
    private send: (message: Dict) => void,
    private deliver?: (text: string, live: string | null) => void,
  ) {}

  recover(input: number, serial: number): Delegation | undefined {
    if (!this.pending || input !== this.revision || serial !== this.serial) return
    return this.claim(null, this.lastEnd)
  }

  private claim(live: string | null, offset: number): Delegation {
    this.lastCut = offset
    this.pending = false
    const changes = JSON.stringify(
      captionsFor(this.fragments).map(({ speaker, text }) => ({
        说话方: speaker === 'me' ? '用户' : speaker === 'assistant' ? '语音助手' : '状态',
        内容: text,
      })),
    )
    this.fragments.length = 0
    const id = live ?? `local:${this.serial}`
    this.active = { id, live, input: this.revision, steps: this.active?.steps ?? [] }
    return { type: 'delegate', delegation: id, input: this.revision, changes }
  }

  receive(packet: Dict): Signal | undefined {
    const { type, event_id: event } = packet
    if (!event || typeof event !== 'string' || packet.client_event_id || this.seen.has(event)) return
    if (type === 'session.delegation.created') {
      const { delegation, offset_ms: offset } = packet
      if (
        delegation?.target !== 'client' ||
        typeof delegation.id !== 'string' ||
        !delegation.id ||
        !Number.isFinite(offset) ||
        this.delegated.has(delegation.id)
      )
        return
      this.delegated.add(delegation.id)
      if (!this.pending || offset < this.lastWord || offset <= this.lastCut) return
      return this.claim(delegation.id, offset)
    }
    const me = type === 'session.input_transcript.delta'
    if (!me && type !== 'session.output_transcript.delta') return
    const { delta: text, start_ms: start, end_ms: end } = packet
    if (
      typeof text !== 'string' ||
      !text ||
      !Number.isFinite(start) ||
      !Number.isFinite(end) ||
      start < 0 ||
      end <= start
    )
      return
    this.seen.add(event)
    const part: Fragment = { speaker: me ? 'me' : 'assistant', text, start, end }
    if (!me || end > this.lastCut) this.fragments.push(part)
    if (!me) this.reply = (this.reply + text).slice(-160)
    if (!me || end <= this.lastCut || (!this.pending && !/[\p{L}\p{N}]/u.test(text)))
      return { type: 'caption', part }
    this.lastWord = Math.max(start, this.lastWord)
    this.lastEnd = Math.max(end, this.lastEnd)
    if (!this.pending) {
      this.pending = true
      part.newLine = true
      this.revision++
    }
    const reply = part.newLine && this.reply ? this.reply : undefined
    if (reply) this.reply = ''
    return { type: 'caption', part, speech: this.revision, serial: ++this.serial, reply }
  }

  interrupt(reason: 'mute' | 'connection') {
    this.pending = false
    this.reply = ''
    this.fragments = this.fragments.filter((p) => p.speaker !== 'me')
    if (reason === 'connection' && this.active) this.active.stale = true
  }

  current(input: number) {
    return input === this.revision && this.active?.input === input && !this.active.stale
  }

  report(part: Fragment) {
    this.fragments.push(part)
  }

  progress(label: string) {
    const job = this.active
    if (!job || !label || label === '正在思考' || !this.current(job.input) || job.steps.at(-1) === label)
      return
    job.steps.push(label)
    this.append('进行中：' + label, false, job.live)
  }

  finish(
    id: string,
    input: number,
    text: string,
    at: number,
    audibleThrough?: number,
  ): Fragment | undefined {
    const job = this.active
    if (job?.id !== id || job.input !== input) return
    this.active = undefined
    const speak =
      !job.stale && (input === this.revision || (this.pending && audibleThrough === this.serial))
    if (speak && this.deliver) this.deliver(text, job.live)
    else this.append(speak ? text : '先前问题的结果，仅作背景：' + text, speak, job.live)
    return { speaker: 'agent', text, start: at, end: at, steps: job.steps, newLine: true }
  }

  append(content: string, speak: boolean, delegation: string | null = null) {
    const parts = updates(content)
    for (const [index, part] of parts.entries()) {
      const last = index === parts.length - 1
      const prefix = parts.length === 1 ? '' : `本次结果 ${index + 1}/${parts.length}：`
      this.send({
        type: speak && last ? 'session.commentary.append' : 'session.thinking.append',
        delegation_id: delegation,
        content: prefix + part,
      })
    }
  }
}
