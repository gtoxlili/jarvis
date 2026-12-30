// Shared domain types for Jarvis (completely decoupled from Home Assistant).
export type Dict = Record<string, any>

export interface PermissionModeOption {
  id: string
  title: string
  description: string
}

export interface AgentProfile {
  id: string
  title: string
  shortTitle: string
  path?: string
  model: string
  effort: string
  permissionMode: string
  permissionModes: PermissionModeOption[]
  customBinaryPath: string
  loginCommand: string
  installCommand: string
  docsURL: string
  supportsSteer: boolean
  supportsEffort: boolean
  accent: string
  isCustom: boolean
  command?: string
  args?: string[]
}

export interface Agents {
  providers: AgentProfile[]
  current: string
  installedCount: number
  workspace: string
  customWorkspace: boolean
}

export interface AgentCatalog {
  models: { id: string; title: string; efforts: string[] }[]
  preferred: string
  efforts?: string[]
}

export interface AgentDiagnostic {
  ok: boolean
  found?: boolean
  path?: string
  version?: string
  summary: string
  installCommand?: string
  loginCommand?: string
  searched?: string[]
}

export type RealtimeProtocol =
  | 'openai_live_webrtc'
  | 'openai_live_ws'
  | 'openai_realtime_ws'
  | 'gemini_live_ws'

export type RealtimePreset =
  | 'openai-live'
  | 'openrouter'
  | 'dashscope'
  | 'openai-realtime'
  | 'gemini-live'
  | 'custom'

export interface RealtimeProfile {
  id: string
  name: string
  preset: RealtimePreset
  protocol: RealtimeProtocol
  endpoint: string
  model: string
  voice: string
  language: string
  inputSampleRate: number
  outputSampleRate: number
  vadMode: string
  inputTranscription: string
  schemaDialect: string
  delegationMode: string
  hasKey: boolean
}

export interface RealtimeState {
  activeId?: string
  profiles: RealtimeProfile[]
}

export interface DiscoveredRealtimeModel {
  id: string
  title: string
  eventSchema: string
  providerProtocol?: string
  delegationModes?: string[]
  supportsClientDelegation?: boolean
}

export type DecisionPreset = 'typesafe' | 'openrouter' | 'custom'

export interface DecisionProfile {
  id: string
  name: string
  preset: DecisionPreset
  endpoint: string
  modelsEndpoint: string
  model: string
  hasKey: boolean
}

export interface DecisionState {
  enabled: boolean
  activeId?: string
  profiles: DecisionProfile[]
}

export interface DiscoveredDecisionModel {
  id: string
  title: string
  description?: string
}

export interface UpdateState {
  phase: 'idle' | 'checking' | 'upToDate' | 'available' | 'downloading' | 'ready' | 'installing' | 'error'
  currentVersion: string
  currentBuild: string
  latestVersion?: string
  notes: string
  pubDate: string
  progress: number
  error?: string
  autoUpdate: boolean
  lastCheckedAt?: number
  busy: boolean
  busyReason?: string
  ready: boolean
}

export interface ViewState {
  visible: boolean
  opened: boolean
  voice: boolean
  pinned: boolean
  lowPower: boolean
  shortcut: boolean
  voiceShortcut: boolean
  loginItem: boolean
  version: string
  openTarget?: string
}

export const messageLimit = 64000

export interface PromptField {
  id: string
  label: string
  required: boolean
  options?: { label: string; description?: string }[]
  secret?: boolean
  multiple?: boolean
  other?: boolean
  spec?: Dict
}

export interface Request {
  turn: string
  key: string
  title: string
  details: string
  confirm: string
  fields: PromptField[]
  url?: string
}

export interface Activity {
  id: string
  kind?: 'command' | 'file' | 'read' | 'search' | 'tool' | 'comment' | 'permission' | 'plan'
  title?: string
  input?: string
  output?: string
  note?: string
  file?: string
  duration?: number
  state?: 'done' | 'failed' | 'denied' | 'cancelled' | 'allowed' | 'unknown'
}

export interface EventUpdate {
  activity?: Activity & { append?: string }
  request?: Request
  resolved?: string
  decision?: 'allowed' | 'denied' | 'cancelled'
}

export interface Update extends EventUpdate {
  step?: string
  model?: string
  delta?: string
  replace?: boolean
}

export interface Channel {
  restore(): string
  update(packet: Update): void
  signal: AbortSignal
}

export interface AgentTurnPayload {
  id: string
  room: string
  continuing: boolean
  additions?: { text: string }[]
  prompt: string
  policy: string
}

export interface Client {
  follow?: (id: string, text: string) => Promise<boolean>
  run(
    turn: AgentTurnPayload,
    channel: Channel,
  ): Promise<{ text: string; model?: string; recovered?: boolean }>
  forget(room: string): void
}

export class AgentProblem extends Error {}

// One ledger per turn. Tool output can be interleaved, repeated in a final
// snapshot, or arrive after another call starts.
export class ActivityLog {
  readonly rows = new Map<string, Activity & { start: number }>()
  readonly waiting = new Map<string, Request>()
  private start = performance.now()
  duration?: number
  omitted = 0

  receive({ activity, request, resolved, decision }: EventUpdate) {
    if (this.duration !== undefined) return
    if (request) {
      this.waiting.set(request.key, request)
      activity = {
        id: 'gate:' + request.key,
        kind: 'permission',
        title: request.title,
        input: request.details.slice(0, 4096),
      }
    } else if (resolved) {
      if (!this.waiting.delete(resolved)) return
      activity = { id: 'gate:' + resolved, state: decision ?? 'cancelled' }
    }
    if (!activity) return
    const { id, append, ...fields } = activity
    let row = this.rows.get(id)
    if (!row) {
      if (this.rows.size >= 120) {
        const oldest = this.rows.keys().next().value!
        this.rows.delete(oldest)
        this.omitted++
      }
      row = { id, start: performance.now() }
      this.rows.set(id, row)
    }
    Object.assign(row, fields)
    if (append && !row.state) row.output = (row.output ?? '') + append
    if (row.state && row.duration == null) row.duration = performance.now() - row.start
  }

  finish(interrupted: boolean) {
    this.waiting.clear()
    const end = performance.now()
    this.duration = end - this.start
    for (const row of this.rows.values()) {
      if (!row.state) row.state = interrupted || row.kind === 'permission' ? 'cancelled' : 'unknown'
      row.duration ??= end - row.start
    }
  }
}

export function formatTime(ms: number) {
  const d = new Date(ms)
  const h = d.getHours().toString().padStart(2, '0')
  const m = d.getMinutes().toString().padStart(2, '0')
  return `${h}:${m}`
}
