import { ActivityLog, type Dict, type EventUpdate } from '../types'
import type { native } from '../bridge'
import { Conversation, type Fragment } from './conversation'

export type Phase = 'permission' | 'dialing' | 'connected'
export interface LinkEvents {
  state: (phase: Phase) => void
  caption: (part: Fragment) => void
  activity: (log?: ActivityLog) => void
  progress: (label: string) => void
  issue: (message: string) => void
  ended: (reason: string) => void
}

type NoticeKind = 'answer' | 'status' | 'urgent'
export type Delivery = 'now' | 'gap' | 'later' | 'silent'
type Notice = { text: string; kind: NoticeKind; id: string | null; decision?: Delivery }

// Paces spoken delivery of completed Coding Agent answers and status notices.
// Works seamlessly WITH a configured Decision model AND gracefully WITHOUT one
// (when judge returns null, defaults cleanly to natural-pause delivery without heuristics).
export class VoiceReports {
  private timer?: ReturnType<typeof setTimeout>
  private pending: Notice[] = []
  private busy = false
  private revision = 0
  private deciding = false
  private lastVoice = -Infinity
  private owner = ''
  private heard = ''

  constructor(
    private send: (text: string, speak: boolean, id: string | null) => void,
    private judge: (state: Dict) => Promise<Delivery[] | null>,
  ) {}

  add(text: string, kind: NoticeKind = 'status', id: string | null = null) {
    if (kind === 'urgent') {
      this.send(text, true, id)
      return
    }
    this.pending.push({ text, kind, id })
    this.schedule(160)
  }

  spoken(part: Fragment) {
    this.lastVoice = performance.now()
    if (part.speaker === 'me') {
      this.owner = ((part.newLine ? '' : this.owner) + part.text).slice(-240)
      this.revision++
      for (const item of this.pending) item.decision = undefined
    } else if (part.speaker === 'assistant') {
      this.heard = (this.heard + part.text).slice(-200)
    }
    if (this.pending.length) this.schedule(500)
  }

  pause(busy: boolean) {
    if (this.busy === busy) return
    this.busy = busy
    if (this.pending.length) this.schedule(160)
  }

  private schedule(delay: number) {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => void this.flush(), delay)
  }

  private async flush() {
    if (this.deciding || !this.pending.length) return
    const rev = this.revision
    const batch = this.pending.filter((n) => !n.decision).slice(0, 12)
    if (batch.length) {
      this.deciding = true
      let picks: Delivery[] | null = null
      try {
        picks = await this.judge({
          busy: this.busy,
          owner: this.owner,
          spoken: this.heard,
          items: batch.map(({ kind, text }) => ({
            kind,
            detail: kind === 'answer' ? '' : text.slice(0, 180),
          })),
        })
      } catch {
        picks = null
      } finally {
        this.deciding = false
      }
      if (rev !== this.revision) {
        if (this.pending.length) this.schedule(360)
        return
      }
      batch.forEach((item, i) => {
        const pick = picks?.[i] ?? (item.kind === 'answer' ? 'gap' : 'later')
        item.decision = pick
      })
    }

    const ready: Notice[] = []
    const gap = performance.now() - this.lastVoice
    let remaining = Infinity
    this.pending = this.pending.filter((n) => {
      if (!n.decision) {
        remaining = 0
        return true
      }
      if (n.decision === 'silent') {
        this.send(n.text, false, n.id)
        return false
      }
      if (n.decision === 'later' && this.busy) return true
      const delay = n.decision === 'now' ? 0 : n.decision === 'gap' ? 800 : 2000
      if (gap < delay) {
        remaining = Math.min(remaining, delay - gap)
        return true
      }
      ready.push(n)
      return false
    })
    const notes = new Set<string>()
    for (const n of ready) {
      if (n.kind === 'answer') this.send(n.text, true, n.id)
      else notes.add(n.text)
    }
    if (notes.size) this.send([...notes].join('；'), true, null)
    if (Number.isFinite(remaining)) this.schedule(Math.ceil(remaining))
  }

  clear() {
    this.revision++
    clearTimeout(this.timer)
    this.pending.length = 0
    this.owner = this.heard = ''
    this.busy = false
    this.lastVoice = -Infinity
  }
}

class Meter {
  readonly analyser: AnalyserNode
  private source: MediaStreamAudioSourceNode
  private samples = new Float32Array(1024)
  private spectrum = new Uint8Array(512)
  constructor(context: AudioContext, stream: MediaStream) {
    this.source = context.createMediaStreamSource(stream)
    this.analyser = context.createAnalyser()
    this.analyser.fftSize = this.samples.length
    this.analyser.smoothingTimeConstant = 0.68
    this.source.connect(this.analyser)
  }
  level() {
    this.analyser.getFloatTimeDomainData(this.samples)
    let power = 0
    for (const v of this.samples) power += v * v
    return Math.min(1, Math.max(0, Math.sqrt(power / this.samples.length) - 0.003) * 7)
  }
  sample(out: Float32Array, index: number) {
    const gain = this.level()
    out[index] += (gain - out[index]) * (gain > out[index] ? 0.71 : 0.19)
    this.analyser.getByteFrequencyData(this.spectrum)
    const bin = this.analyser.context.sampleRate / this.samples.length
    for (let k = 0; k < 15; k++) {
      const start = Math.floor((85 * 1.33 ** k) / bin)
      const end = Math.min(this.spectrum.length, Math.ceil((85 * 1.33 ** (k + 1)) / bin))
      let peak = 0
      for (let b = start; b < end; b++) peak = Math.max(peak, this.spectrum[b])
      out[index + k + 1] = (peak / 255) * out[index]
    }
  }
  close() {
    this.source.disconnect()
    this.analyser.disconnect()
  }
}

function gather(peer: RTCPeerConnection, signal: AbortSignal) {
  if (peer.iceGatheringState === 'complete') return
  return new Promise<void>((resolve) => {
    function done() {
      clearTimeout(timer)
      signal.removeEventListener('abort', done)
      peer.onicegatheringstatechange = null
      resolve()
    }
    const timer = window.setTimeout(done, 6500)
    signal.addEventListener('abort', done, { once: true })
    peer.onicegatheringstatechange = () => {
      if (peer.iceGatheringState === 'complete') done()
    }
  })
}

function failure(error: unknown) {
  if (error instanceof DOMException) {
    if (error.name === 'NotAllowedError') return '麦克风未获授权，请检查系统设置里的麦克风权限'
    if (error.name === 'NotFoundError') return '找不到麦克风，请检查声音输入设备'
    if (error.name === 'NotReadableError') return '麦克风暂时不可用，请检查输入设备'
    return '音频连接失败，请检查网络和声音输入设备'
  }
  return error instanceof Error && error.message ? error.message : '未能接通，请检查网络与配置'
}

// Unified realtime voice link supporting:
//  1) WebRTC (OpenAI GPT Live 1.2 direct)
//  2) Native WebSocket (OpenRouter Qwen3.8 Omni / GPT Realtime / Gemini Live / DashScope / Custom)
export class LiveLink {
  readonly id = crypto.randomUUID()
  readonly trails = new Map<string, ActivityLog>()

  private transport: 'webrtc' | 'websocket' = 'webrtc'
  private trayTimer?: number
  private lastInk = -1
  private lastPing = 0
  private quietReply = false
  private reading = false
  private task?: { turn: string; log: ActivityLog }
  private repaint?: number
  private muted = false
  private controller = new AbortController()
  private peer?: RTCPeerConnection
  private events?: RTCDataChannel
  private mic?: MediaStreamTrack
  private listening?: Meter
  private speaking?: Meter
  private audio?: AudioContext
  private player?: HTMLAudioElement
  private started = false
  private quiet?: number
  private dialTimeout?: number
  private disconnect?: number
  private connectedAt = 0
  private disconnected = false

  // Smoothed spectrum fed by native VoiceAudio during WebSocket calls.
  private wsIn = new Float32Array(16)
  private wsOut = new Float32Array(16)

  private conversation: Conversation = new Conversation(
    (message) => {
      if (this.ended || this.transport !== 'webrtc') return
      try {
        if (this.events?.readyState !== 'open') throw new Error()
        this.events.send(JSON.stringify(message))
      } catch {
        this.stop('通话连接已断开')
      }
    },
    (text, id) => this.reports.add(text, 'answer', id),
  )

  private reports: VoiceReports = new VoiceReports(
    (text, speak, id) => this.conversation.append(text, speak, id),
    (state) => this.bridge('voiceDelivery', { id: this.id, state }),
  )

  constructor(
    private ui: LinkEvents,
    private bridge: typeof native,
  ) {}

  private get ended() {
    return this.controller.signal.aborted
  }

  private updateTray() {
    if (!this.started || this.ended) return
    const input =
      this.transport === 'webrtc'
        ? this.mic?.enabled
          ? Math.round((this.listening?.level() ?? 0) * 10)
          : 0
        : 0
    const output = this.transport === 'webrtc' ? Math.round((this.speaking?.level() ?? 0) * 10) : 0
    const stamp = performance.now()
    const ink =
      input | (output << 4) | (+this.muted << 8) | (+this.quietReply << 9) | (+this.reading << 10)
    if (ink === this.lastInk && stamp - this.lastPing < 4000) return
    this.lastInk = ink
    this.lastPing = stamp
    void this.bridge('voiceStatus', {
      id: this.id,
      input,
      output,
      muted: this.muted,
      quiet: this.quietReply,
      reading: this.reading,
    }).catch(() => this.stop('通话已结束'))
  }

  private note(text: string, speak = false, kind: NoticeKind = 'status') {
    if (this.ended || !this.started) return
    const at = performance.now() - this.connectedAt
    const part: Fragment = { speaker: 'report', text, start: at, end: at, newLine: true }
    this.ui.caption(part)
    if (this.transport === 'webrtc') {
      if (speak) {
        this.conversation.report(part)
        this.reports.add(text, kind)
      } else {
        this.conversation.append(text, false)
      }
    }
  }

  private interrupt(reason: 'mute' | 'connection') {
    if (this.transport === 'webrtc') {
      this.conversation.interrupt(reason)
    }
    void this.bridge('voiceInterrupt', { id: this.id }).catch(() => {})
  }

  activity() {
    if (this.ended || !this.started) return
    clearTimeout(this.quiet)
    if (!this.task)
      this.quiet = window.setTimeout(() => this.stop('两分钟没有交谈，已自动挂断'), 120_000)
  }

  private operation(turn: string, change: EventUpdate) {
    const task = this.task
    if (!task || task.turn !== turn) return
    const { log } = task
    const wasWaiting = log.waiting.size > 0
    log.receive(change)
    if (change.request || change.resolved) {
      this.ui.activity(log)
      if (
        this.transport === 'webrtc' &&
        !wasWaiting &&
        log.waiting.size &&
        !this.quietReply &&
        !this.muted
      ) {
        this.conversation.append('有一项操作需要用户在窗口中确认，正在等待。', true)
      }
    } else if (this.repaint === undefined) {
      this.repaint = requestAnimationFrame(() => {
        this.repaint = undefined
        if (this.task === task) this.ui.activity(log)
      })
    }
  }

  private finishTask(interrupted: boolean) {
    if (this.repaint !== undefined) cancelAnimationFrame(this.repaint)
    this.repaint = undefined
    this.task?.log.finish(interrupted)
    this.task = undefined
    this.ui.activity()
    this.progress('')
  }

  private readonly fromNative = (id: string, packet: Dict) => {
    if (id !== this.id || this.ended) return
    if (packet.type === 'end') return this.stop(packet.reason)
    if (packet.type === 'issue') return this.ui.issue(packet.message)

    // Native WebSocket Realtime events
    switch (packet.type) {
      case 'wsConnected':
        if (!this.started) {
          this.started = true
          this.connectedAt = performance.now()
          clearTimeout(this.dialTimeout)
          this.ui.state('connected')
          this.updateTray()
          this.trayTimer = window.setInterval(() => this.updateTray(), 1000)
          this.activity()
        }
        return
      case 'wsSpectrum':
        if (Array.isArray(packet.in)) {
          for (let i = 0; i < 16; i++) this.wsIn[i] = Number(packet.in[i]) || 0
        }
        if (Array.isArray(packet.out)) {
          for (let i = 0; i < 16; i++) this.wsOut[i] = Number(packet.out[i]) || 0
        }
        return
      case 'wsSpeechStarted':
        this.activity()
        return
      case 'wsUserTranscript':
        if (packet.text) {
          const at = performance.now() - this.connectedAt
          this.ui.caption({
            speaker: 'me',
            text: packet.text,
            start: at,
            end: at,
            newLine: !!packet.final,
          })
          this.activity()
        }
        return
      case 'wsAssistantTranscript':
        if (packet.text) {
          const at = performance.now() - this.connectedAt
          this.ui.caption({
            speaker: 'assistant',
            text: packet.text,
            start: at,
            end: at,
          })
          this.activity()
        }
        return
      case 'wsResponseDone':
      case 'wsToolResult':
        this.activity()
        return
    }

    if (!this.started) return

    // Unified Coding Agent events (identical for WebRTC & WebSocket!)
    switch (packet.type) {
      case 'recover': {
        if (this.transport !== 'webrtc' || this.muted || this.disconnected) return
        const signal = this.conversation.recover(packet.input, packet.serial)
        if (signal) this.delegate(signal)
        break
      }
      case 'status':
        this.note(packet.text, true, 'status')
        break
      case 'segment': {
        const at = performance.now() - this.connectedAt
        this.ui.caption({ speaker: 'agent', text: packet.text, start: at, end: at, newLine: true })
        if (this.transport === 'webrtc') this.reports.add(packet.text, 'answer')
        break
      }
      case 'activity':
        if (packet.change?.step) this.progress(packet.change.step)
        this.operation(packet.turn, packet.change)
        break
      case 'question':
        if (this.task?.turn !== packet.turn) {
          if (this.task) this.finishTask(true)
          this.task = { turn: packet.turn, log: new ActivityLog() }
          this.progress('Agent 处理中')
        }
        break
      case 'done': {
        const at = performance.now() - this.connectedAt
        const task = this.task
        const steps: string[] = []
        if (task?.turn === packet.turn) {
          this.finishTask(false)
        }
        let result: Fragment | undefined
        if (this.transport === 'webrtc') {
          result = this.conversation.finish(
            packet.delegation,
            packet.input,
            packet.text,
            at,
            packet.audibleThrough,
          )
        } else {
          result = { speaker: 'agent', text: packet.text, start: at, end: at, steps, newLine: true }
        }
        if (result) {
          if (task && task.turn === packet.turn && task.log.rows.size) {
            this.trails.set(task.turn, task.log)
            if (this.trails.size > 12) this.trails.delete(this.trails.keys().next().value!)
            result.turn = task.turn
          }
          this.ui.caption(result)
        }
        break
      }
    }
    this.activity()
  }

  private progress(label: string) {
    this.reading = !!label
    this.reports.pause(this.reading)
    if (this.transport === 'webrtc') this.conversation.progress(label)
    this.ui.progress(label)
    this.updateTray()
  }

  private receiveWebRTC(data: string) {
    if (this.ended) return
    const packet: Dict = JSON.parse(data)
    if (packet.type === 'session.closed') return this.stop('通话已结束')
    if (packet.type === 'error') return this.stop(packet.error?.message || '语音服务已中断')
    if (packet.type === 'session.started' && !this.started) {
      this.started = true
      this.connectedAt = performance.now()
      clearTimeout(this.dialTimeout)
      if (this.mic) this.mic.enabled = true
      this.ui.state('connected')
      this.updateTray()
      this.trayTimer = window.setInterval(() => this.updateTray(), 128)
      this.activity()
      return
    }
    if (!this.started || this.disconnected) return
    if (this.muted && packet.type !== 'session.output_transcript.delta') return
    const signal = this.conversation.receive(packet)
    if (!signal) return
    this.activity()
    if (signal.type === 'caption') {
      this.reports.spoken(signal.part)
      if (signal.speech !== undefined) {
        void this.bridge('voiceSpeech', {
          id: this.id,
          input: signal.speech,
          serial: signal.serial,
          text: signal.part.text,
          reply: signal.reply ?? '',
        }).catch(() => this.stop('未能同步这次发言，通话已结束'))
      }
      this.ui.caption(signal.part)
      if (document.hidden && performance.now() - this.lastPing > 110) this.updateTray()
      return
    }
    this.delegate(signal)
  }

  private delegate(signal: { delegation: string; input: number; changes: string }) {
    void this.bridge('voiceDelegate', {
      id: this.id,
      ...signal,
    }).catch((error) => this.stop(failure(error)))
  }

  async start(subtitlesOnly: boolean) {
    this.quietReply = subtitlesOnly
    const { signal } = this.controller
    try {
      this.ui.state('permission')
      this.dialTimeout = window.setTimeout(() => this.stop('未能及时接通，请检查网络或密钥'), 48000)
      window.voiceAgent = this.fromNative

      const prepared: Dict = await this.bridge('voicePrepare', { id: this.id })
      if (this.ended) return

      this.transport = prepared?.transport === 'websocket' ? 'websocket' : 'webrtc'

      if (this.transport === 'websocket') {
        this.ui.state('dialing')
        await this.bridge('voiceStartWS', {
          id: this.id,
          instructions: prepared.instructions,
        })
        if (this.ended) return
        if (this.quietReply) {
          void this.bridge('voiceStatus', {
            id: this.id,
            muted: false,
            quiet: true,
            reading: false,
          }).catch(() => {})
        }
        if (!this.started) {
          this.started = true
          this.connectedAt = performance.now()
          clearTimeout(this.dialTimeout)
          this.ui.state('connected')
          this.trayTimer = window.setInterval(() => this.updateTray(), 1000)
          this.activity()
        }
        return
      }

      // WebRTC transport (OpenAI GPT Live 1.2)
      if (!window.RTCPeerConnection || !navigator.mediaDevices?.getUserMedia || !window.AudioContext)
        throw new Error('当前系统环境无法使用 WebRTC 音频')
      const audio = (this.audio = new AudioContext())
      await audio.resume()
      const local = await navigator.mediaDevices.getUserMedia({
        audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true },
        video: false,
      })
      if (this.ended) {
        for (const track of local.getTracks()) track.stop()
        return
      }
      const mic = (this.mic = local.getAudioTracks()[0])
      mic.enabled = false
      const lostInput = () => this.stop('麦克风已断开')
      mic.onended = lostInput
      this.listening = new Meter(audio, local)
      this.ui.state('dialing')

      const peer = (this.peer = new RTCPeerConnection())
      peer.addTrack(mic, local)
      peer.ontrack = ({ track }) => {
        if (this.ended || track.kind !== 'audio') return
        const remote = new MediaStream([track])
        this.speaking = new Meter(audio, remote)
        const player = (this.player = new Audio())
        player.autoplay = true
        player.muted = this.quietReply
        player.srcObject = remote
        void player.play().catch(() => this.stop('声音无法播放，请检查输出设备'))
        track.onended = () => this.stop('对方的音频已断开')
      }
      peer.onconnectionstatechange = () => {
        if (this.ended) return
        clearTimeout(this.disconnect)
        if (peer.connectionState === 'failed' || peer.connectionState === 'closed')
          this.stop('网络连接已断开')
        else if (peer.connectionState === 'disconnected') {
          this.disconnected = true
          this.reports.clear()
          if (this.started) this.interrupt('connection')
          this.ui.issue('网络不稳，正在恢复通话')
          this.disconnect = window.setTimeout(() => this.stop('网络已断开，请重新发起通话'), 5500)
        } else if (peer.connectionState === 'connected') {
          this.disconnected = false
          this.ui.issue('')
        }
      }
      const events = (this.events = peer.createDataChannel('oai-events'))
      events.onmessage = (event) => {
        try {
          this.receiveWebRTC(event.data)
        } catch {
          this.stop('未能读取通话事件')
        }
      }
      events.onerror = events.onclose = () => this.stop('通话连接已断开')
      await peer.setLocalDescription(await peer.createOffer())
      if (this.ended) return
      await gather(peer, signal)
      if (this.ended) return
      mic.onended = null
      const sdp = await this.bridge('voiceDial', {
        id: this.id,
        sdp: peer.localDescription!.sdp,
        voice: prepared.instructions,
      })
      if (this.ended) return
      if (mic.readyState === 'ended') return lostInput()
      mic.onended = lostInput
      await peer.setRemoteDescription({ type: 'answer', sdp })
    } catch (error) {
      this.stop(failure(error))
    }
  }

  mute(value: boolean) {
    if (this.ended || !this.started) return
    this.muted = value
    if (value) this.interrupt('mute')
    if (this.mic) this.mic.enabled = !value
    this.updateTray()
    this.activity()
  }

  silence(value: boolean) {
    this.quietReply = value
    if (this.player) this.player.muted = value
    this.updateTray()
    this.activity()
  }

  sample(frame: Float32Array) {
    if (this.transport === 'websocket') {
      for (let i = 0; i < 16; i++) {
        const targetIn = this.muted ? 0 : this.wsIn[i]
        const targetOut = this.quietReply ? 0 : this.wsOut[i]
        frame[i] += (targetIn - frame[i]) * (targetIn > frame[i] ? 0.65 : 0.22)
        frame[16 + i] += (targetOut - frame[16 + i]) * (targetOut > frame[16 + i] ? 0.65 : 0.22)
      }
      return
    }
    if (this.mic?.enabled) this.listening?.sample(frame, 0)
    else frame.fill(0, 0, 16)
    this.speaking?.sample(frame, 16)
  }

  stop(reason = '') {
    if (this.ended) return
    this.controller.abort()
    this.reports.clear()
    clearInterval(this.trayTimer)
    clearTimeout(this.quiet)
    if (window.voiceAgent === this.fromNative) delete window.voiceAgent
    clearTimeout(this.dialTimeout)
    clearTimeout(this.disconnect)
    if (this.player) {
      this.player.pause()
      this.player.srcObject = null
    }
    if (this.task) this.finishTask(true)
    this.trails.clear()
    this.mic?.stop()
    this.listening?.close()
    this.speaking?.close()
    if (this.audio && this.audio.state !== 'closed') void this.audio.close()
    void this.bridge('voiceEnd', { id: this.id }).catch(() => {})
    if (this.events) {
      this.events.onmessage = this.events.onclose = this.events.onerror = null
      if (this.events.readyState === 'open' && !this.events.bufferedAmount)
        this.events.send('{"type":"session.close"}')
    }
    this.peer?.close()
    this.peer = undefined
    this.events = undefined
    if (reason) this.ui.ended(reason)
  }
}
