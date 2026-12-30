import { useEffect, useState } from 'preact/hooks'
import {
  ArrowLeft,
  ArrowUpRight,
  Check,
  ChevronDown,
  Download,
  Layers,
  Plus,
  Refresh,
  Trash,
} from './LineMarks'
import { native } from './bridge'
import { AgentLight, modelLabel } from './AgentPicker'
import type {
  AgentCatalog,
  AgentDiagnostic,
  AgentProfile,
  Agents,
  DecisionPreset,
  DecisionProfile,
  DecisionState,
  DiscoveredDecisionModel,
  DiscoveredRealtimeModel,
  RealtimePreset,
  RealtimeProfile,
  RealtimeProtocol,
  RealtimeState,
  UpdateState,
  ViewState,
} from './types'

export type SettingsTab = 'voice' | 'agent' | 'pacing' | 'general'

const REALTIME_TEMPLATES: Record<
  RealtimePreset,
  {
    label: string
    name: string
    protocol: RealtimeProtocol
    endpoint: string
    model: string
    voice: string
    inputSampleRate: number
    outputSampleRate: number
    schemaDialect: string
    delegationMode: string
    note: string
  }
> = {
  'openai-live': {
    label: 'OpenAI GPT Live 1.2（原生委派）',
    name: 'OpenAI GPT Live 1.2',
    protocol: 'openai_live_webrtc',
    endpoint: 'https://api.openai.com/v1/live/sessions',
    model: 'gpt-live-1.2',
    voice: '',
    inputSampleRate: 24000,
    outputSampleRate: 24000,
    schemaDialect: 'auto',
    delegationMode: 'native-live',
    note: 'WebRTC 低延迟全双工 + 原生 client delegation。',
  },
  openrouter: {
    label: 'OpenRouter Realtime（Qwen3.8 Omni / GPT / Gemini）',
    name: 'OpenRouter · Qwen3.8 Omni',
    protocol: 'openai_realtime_ws',
    endpoint: 'wss://openrouter.ai/api/alpha/realtime',
    model: 'qwen/qwen3.8-omni-flash-realtime',
    voice: 'Tina',
    inputSampleRate: 16000,
    outputSampleRate: 24000,
    schemaDialect: 'openai-ga',
    delegationMode: 'auto',
    note: '统一接入 Qwen3.8 Omni、GPT Realtime、Gemini Live、Muse 等多模型。',
  },
  dashscope: {
    label: '阿里云百炼 DashScope（Qwen Omni 直连）',
    name: '阿里云百炼 · Qwen3.8 Omni',
    protocol: 'openai_realtime_ws',
    endpoint: 'wss://dashscope.aliyuncs.com/api-ws/v1/realtime',
    model: 'qwen3.8-omni-flash-realtime',
    voice: 'Cherry',
    inputSampleRate: 16000,
    outputSampleRate: 24000,
    schemaDialect: 'dashscope',
    delegationMode: 'function-calling',
    note: '国内/新加坡节点按需修改域名，如 dashscope-intl.aliyuncs.com。',
  },
  'openai-realtime': {
    label: 'OpenAI Realtime（WebSocket 直连）',
    name: 'OpenAI Realtime',
    protocol: 'openai_realtime_ws',
    endpoint: 'wss://api.openai.com/v1/realtime',
    model: 'gpt-realtime',
    voice: 'alloy',
    inputSampleRate: 24000,
    outputSampleRate: 24000,
    schemaDialect: 'openai-ga',
    delegationMode: 'function-calling',
    note: 'OpenAI Realtime GA WebSocket + 非阻塞工具桥接本机 Agent。',
  },
  'gemini-live': {
    label: 'Google Gemini Live（直连）',
    name: 'Google Gemini Live',
    protocol: 'gemini_live_ws',
    endpoint:
      'wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent',
    model: 'gemini-2.5-flash-native-audio-preview-12-2025',
    voice: 'Puck',
    inputSampleRate: 16000,
    outputSampleRate: 24000,
    schemaDialect: 'auto',
    delegationMode: 'function-calling',
    note: 'Google AI Studio BidiGenerateContent 原生双向音频协议。',
  },
  custom: {
    label: '自定义兼容服务',
    name: '自定义实时语音',
    protocol: 'openai_realtime_ws',
    endpoint: '',
    model: '',
    voice: '',
    inputSampleRate: 24000,
    outputSampleRate: 24000,
    schemaDialect: 'auto',
    delegationMode: 'auto',
    note: '支持任何兼容 OpenAI Realtime、GPT Live 或 Gemini Live 协议的自建/第三方服务。',
  },
}

const DECISION_TEMPLATES: Record<
  DecisionPreset,
  { label: string; name: string; endpoint: string; modelsEndpoint: string; model: string }
> = {
  typesafe: {
    label: 'TypeSafe（Jev 直连）',
    name: 'TypeSafe · Jev',
    endpoint: 'https://api.typesafe.ai/v1/systemone',
    modelsEndpoint: 'https://api.typesafe.ai/v1/models',
    model: 'jev-latest',
  },
  openrouter: {
    label: 'OpenRouter System One (Jev)',
    name: 'OpenRouter · Jev',
    endpoint: 'https://openrouter.ai/api/v1/systemone',
    modelsEndpoint: '',
    model: 'typesafe/jev-latest',
  },
  custom: {
    label: '自定义兼容决策服务',
    name: '自定义决策模型',
    endpoint: '',
    modelsEndpoint: '',
    model: '',
  },
}

const effortLabels: Record<string, string> = {
  off: '关闭',
  none: '关闭',
  minimal: '极低',
  low: '低',
  medium: '中',
  high: '高',
  xhigh: '很高',
  max: '最高',
}

interface Props {
  initialTab: SettingsTab
  agents: Agents
  realtime: RealtimeState
  decision: DecisionState
  update: UpdateState
  view: ViewState
  onAgentsChange: (next: Agents) => void
  onRealtimeChange: (next: RealtimeState) => void
  onDecisionChange: (next: DecisionState) => void
  onUpdateChange: (next: UpdateState) => void
  notify: (msg: string) => void
  close: () => void
}

export function SettingsSheet(props: Props) {
  const [tab, setTab] = useState<SettingsTab>(props.initialTab)
  useEffect(() => {
    setTab(props.initialTab)
  }, [props.initialTab])

  return (
    <section class="settingsSheet" aria-label="设置与配置">
      <div class="chatBar between">
        <div class="row">
          <button class="glyph" aria-label="返回" title="返回  Esc" onClick={props.close}>
            <ArrowLeft size={18} />
          </button>
          <b style="font-size: 14px; font-weight: 560; padding-left: 2px">设置与服务</b>
        </div>
        <small>v{props.update.currentVersion}</small>
      </div>

      <div class="tabStrip" role="tablist">
        {(
          [
            ['voice', '语音'],
            ['agent', 'Agent'],
            ['pacing', '节奏'],
            ['general', '通用'],
          ] as [SettingsTab, string][]
        ).map(([id, label]) => (
          <button
            key={id}
            role="tab"
            aria-selected={tab === id}
            class={id === 'general' && props.update.ready ? 'updateDot' : undefined}
            onClick={() => setTab(id)}
          >
            {label}
          </button>
        ))}
      </div>

      <div class="settingsBody scroll">
        {tab === 'voice' && (
          <RealtimeTab
            state={props.realtime}
            onChange={props.onRealtimeChange}
            notify={props.notify}
          />
        )}
        {tab === 'agent' && (
          <AgentTab
            agents={props.agents}
            onChange={props.onAgentsChange}
            notify={props.notify}
          />
        )}
        {tab === 'pacing' && (
          <PacingTab
            state={props.decision}
            onChange={props.onDecisionChange}
            notify={props.notify}
          />
        )}
        {tab === 'general' && (
          <GeneralTab
            update={props.update}
            view={props.view}
            onUpdateChange={props.onUpdateChange}
            notify={props.notify}
          />
        )}
      </div>
    </section>
  )
}

// MARK: - 1. Coding Agent Settings Tab

function AgentTab({
  agents,
  onChange,
  notify,
}: {
  agents: Agents
  onChange: (next: Agents) => void
  notify: (msg: string) => void
}) {
  const [selectedId, setSelectedId] = useState(agents.current || agents.providers[0]?.id || 'codex')
  const [catalog, setCatalog] = useState<AgentCatalog>()
  const [diag, setDiag] = useState<AgentDiagnostic>()
  const [scanning, setScanning] = useState(false)
  const [showAll, setShowAll] = useState(agents.installedCount === 0)
  const [addingCustom, setAddingCustom] = useState(false)
  const [customForm, setCustomForm] = useState({
    id: '',
    title: '',
    command: '',
    args: 'acp',
    defaultPermissionMode: 'full-access',
  })

  const selected: AgentProfile | undefined =
    agents.providers.find((p) => p.id === selectedId) ?? agents.providers[0]
  const installed = agents.providers.filter((p) => !!p.path)
  const uninstalled = agents.providers.filter((p) => !p.path)

  useEffect(() => {
    setCatalog(undefined)
    setDiag(undefined)
    if (!selected?.path) return
    let alive = true
    native('agentModels', { id: selected.id, model: selected.id === 'agy' ? selected.model : '' })
      .then((res: AgentCatalog) => {
        if (alive) setCatalog(res)
      })
      .catch(() => {})
    return () => {
      alive = false
    }
  }, [selected?.id, selected?.path])

  const rescan = async () => {
    setScanning(true)
    try {
      const next: Agents = await native('agents', { refresh: true })
      onChange(next)
      notify(`检测完成，发现 ${next.installedCount} 个可用 Agent`)
    } catch (e) {
      notify((e as Error).message)
    } finally {
      setScanning(false)
    }
  }

  const updateSelected = async (patch: Partial<AgentProfile>) => {
    if (!selected) return
    try {
      const next: Agents = await native('agentChoose', {
        id: selected.id,
        model: patch.model ?? selected.model,
        effort: patch.effort ?? selected.effort,
        permissionMode: patch.permissionMode ?? selected.permissionMode,
        customBinaryPath: patch.customBinaryPath ?? selected.customBinaryPath,
        workspace: agents.workspace,
      })
      onChange(next)
      notify(`已保存 ${selected.shortTitle} 设置`)
    } catch (e) {
      notify((e as Error).message)
    }
  }

  const pickBinary = async () => {
    if (!selected) return
    try {
      const picked = await native('agentPickBinary')
      if (!picked?.path) return
      const next: Agents = await native('agentSetBinary', { id: selected.id, path: picked.path })
      onChange(next)
      notify('已更新可执行路径')
    } catch (e) {
      notify((e as Error).message)
    }
  }

  const runDiagnose = async () => {
    if (!selected) return
    try {
      const result: AgentDiagnostic = await native('agentDiagnose', { id: selected.id })
      setDiag(result)
    } catch (e) {
      notify((e as Error).message)
    }
  }

  const changeWorkspace = async (reset: boolean) => {
    try {
      const res = await native('agentWorkspace', { reset })
      if (!res?.workspace) return
      const cur = agents.providers.find((p) => p.id === agents.current)
      if (cur?.path) {
        const next: Agents = await native('agentChoose', {
          id: cur.id,
          model: cur.model,
          effort: cur.effort,
          permissionMode: cur.permissionMode,
          customBinaryPath: cur.customBinaryPath,
          workspace: res.workspace,
        })
        onChange(next)
      }
      notify('工作目录已更新')
    } catch (e) {
      notify((e as Error).message)
    }
  }

  const saveCustom = async () => {
    try {
      const args = customForm.args
        .split(/\s+/)
        .map((s) => s.trim())
        .filter(Boolean)
      const next: Agents = await native('agentCustomSave', {
        id: customForm.id,
        title: customForm.title,
        command: customForm.command,
        args,
        defaultPermissionMode: customForm.defaultPermissionMode,
      })
      onChange(next)
      setAddingCustom(false)
      setCustomForm({ id: '', title: '', command: '', args: 'acp', defaultPermissionMode: 'full-access' })
      notify('已保存自定义 Agent')
    } catch (e) {
      notify((e as Error).message)
    }
  }

  const deleteCustom = async (id: string) => {
    try {
      const next: Agents = await native('agentCustomDelete', { id })
      onChange(next)
      setSelectedId(next.current || next.providers[0]?.id || 'codex')
      notify('已删除自定义 Agent')
    } catch (e) {
      notify((e as Error).message)
    }
  }

  const models = catalog?.models ?? []
  const chosenModel = models.find((m) => m.id === selected?.model)
  const efforts =
    (selected?.model
      ? chosenModel?.efforts
      : (catalog?.efforts ?? models.find((m) => m.id === catalog?.preferred)?.efforts)) ?? []

  return (
    <>
      <div class="sectionHead">
        <h3>已安装（{installed.length}）</h3>
        <div class="row" style="gap: 5px">
          <button class="chip" disabled={scanning} onClick={rescan}>
            <Refresh size={12} />
            {scanning ? '检测中' : '重新检测'}
          </button>
          <button class="chip" onClick={() => setAddingCustom(!addingCustom)}>
            <Plus size={12} />
            自定义
          </button>
        </div>
      </div>

      {addingCustom && (
        <div class="profileCard">
          <b>添加自定义 Agent</b>
          <small>支持任意兼容标准 Agent Client Protocol 的本机命令。</small>
          <div class="formGrid">
            <label class="field">
              名称
              <input
                placeholder="例如：My Agent"
                value={customForm.title}
                onInput={(e) => setCustomForm({ ...customForm, title: e.currentTarget.value })}
              />
            </label>
            <label class="field">
              可执行命令或绝对路径
              <input
                class="mono"
                placeholder="例如：my-agent 或 /usr/local/bin/my-agent"
                value={customForm.command}
                onInput={(e) => setCustomForm({ ...customForm, command: e.currentTarget.value })}
              />
            </label>
            <label class="field">
              启动参数（空格分隔）
              <input
                class="mono"
                placeholder="例如：acp 或 --experimental-acp"
                value={customForm.args}
                onInput={(e) => setCustomForm({ ...customForm, args: e.currentTarget.value })}
              />
            </label>
            <div class="between">
              <button class="chip" onClick={() => setAddingCustom(false)}>
                取消
              </button>
              <button class="primary" onClick={saveCustom}>
                <Check size={13} />
                保存并检测
              </button>
            </div>
          </div>
        </div>
      )}

      {installed.length > 0 && (
        <div class="providers">
          {installed.map((p) => (
            <button
              key={p.id}
              aria-pressed={selected?.id === p.id}
              onClick={() => setSelectedId(p.id)}
            >
              <AgentLight profile={p} />
              <b>{p.shortTitle}</b>
              {p.id === agents.current && <small class="mint">当前</small>}
            </button>
          ))}
        </div>
      )}

      {selected && (
        <div class="profileCard active">
          <div class="between">
            <div class="row" style="gap: 7px">
              <AgentLight profile={selected} />
              <b>{selected.title}</b>
            </div>
            <span class={`badge ${selected.path ? 'ok' : 'warn'}`}>
              {selected.path ? '已就绪' : '未检测到'}
            </span>
          </div>

          {selected.path ? (
            <small class="mono" style="overflow-wrap: anywhere">
              {selected.path}
            </small>
          ) : (
            <small>未在 PATH 与常见包管理器目录中找到此 Agent。</small>
          )}

          {selected.path && (
            <div class="formGrid">
              <div class="fieldRow">
                <label class="field">
                  模型
                  <select
                    value={selected.model}
                    onChange={(e) => void updateSelected({ model: e.currentTarget.value, effort: '' })}
                  >
                    <option value="">默认模型</option>
                    {selected.model && !chosenModel && (
                      <option value={selected.model}>{modelLabel(selected.model)}</option>
                    )}
                    {models.map((m) => (
                      <option key={m.id} value={m.id}>
                        {modelLabel(m.title)}
                      </option>
                    ))}
                  </select>
                </label>
                <label class="field">
                  推理强度
                  <select
                    value={selected.effort}
                    disabled={!efforts.length && !selected.effort}
                    onChange={(e) => void updateSelected({ effort: e.currentTarget.value })}
                  >
                    <option value="">{efforts.length ? '模型默认' : '自动'}</option>
                    {efforts.map((e) => (
                      <option key={e} value={e}>
                        {effortLabels[e] ?? e}
                      </option>
                    ))}
                  </select>
                </label>
              </div>
              {selected.permissionModes.length > 1 && (
                <label class="field">
                  权限模式
                  <select
                    value={selected.permissionMode}
                    onChange={(e) => void updateSelected({ permissionMode: e.currentTarget.value })}
                  >
                    {selected.permissionModes.map((pm) => (
                      <option key={pm.id} value={pm.id}>
                        {pm.title} — {pm.description}
                      </option>
                    ))}
                  </select>
                </label>
              )}
              {selected.id !== agents.current && (
                <button class="primary" onClick={() => void updateSelected({})}>
                  <Check size={13} />
                  设为当前默认 Agent
                </button>
              )}
            </div>
          )}

          {!selected.path && selected.installCommand && (
            <div class="cmdRow">
              <code>{selected.installCommand}</code>
              <button
                class="chip"
                onClick={() =>
                  native('agentCopy', { text: selected.installCommand }).then(() =>
                    notify('已复制安装命令'),
                  )
                }
              >
                复制
              </button>
            </div>
          )}

          <div class="strip">
            <button class="chip" onClick={pickBinary}>
              指定可执行路径…
            </button>
            {selected.customBinaryPath && (
              <button
                class="chip"
                onClick={() =>
                  native('agentSetBinary', { id: selected.id, path: '' }).then(onChange)
                }
              >
                清除自定义路径
              </button>
            )}
            <button class="chip" onClick={runDiagnose}>
              诊断检查
            </button>
            {selected.isCustom && (
              <button class="chip rose" onClick={() => void deleteCustom(selected.id)}>
                <Trash size={11} />
                删除
              </button>
            )}
          </div>

          {diag && (
            <div class="disclosure">
              <div class={diag.ok ? 'mint' : 'amber'}>{diag.summary}</div>
              {diag.loginCommand && <div>登录命令：{diag.loginCommand}</div>}
            </div>
          )}
        </div>
      )}

      <div class="agentWorkspace">
        <div class="between">
          <small>默认工作目录</small>
          {agents.customWorkspace && (
            <button onClick={() => void changeWorkspace(true)}>恢复默认</button>
          )}
          <button onClick={() => void changeWorkspace(false)}>更换目录…</button>
        </div>
        <button
          class="agentFolder"
          title={agents.workspace}
          onClick={() =>
            native('agentReveal', { workspace: agents.workspace }).catch((e) => notify(e.message))
          }
        >
          <Layers size={14} />
          <span>
            <b>{agents.customWorkspace ? agents.workspace : '~/.jarvis/workspace'}</b>
          </span>
          <ArrowUpRight size={13} />
        </button>
      </div>

      {uninstalled.length > 0 && (
        <div>
          <button
            class="collapseToggle"
            aria-expanded={showAll}
            onClick={() => setShowAll(!showAll)}
          >
            <span>未安装的内置 Agent（{uninstalled.length}）</span>
            <ChevronDown size={13} />
          </button>
          {showAll && (
            <div class="providers" style="margin-top: 5px">
              {uninstalled.map((p) => (
                <button
                  key={p.id}
                  class="uninstalled"
                  aria-pressed={selected?.id === p.id}
                  onClick={() => setSelectedId(p.id)}
                >
                  <AgentLight profile={p} />
                  <b>{p.shortTitle}</b>
                  <small>未安装</small>
                </button>
              ))}
            </div>
          )}
        </div>
      )}
    </>
  )
}

// MARK: - 2. Realtime Voice Settings Tab

function RealtimeTab({
  state,
  onChange,
  notify,
}: {
  state: RealtimeState
  onChange: (next: RealtimeState) => void
  notify: (msg: string) => void
}) {
  const [editing, setEditing] = useState<
    (Omit<RealtimeProfile, 'hasKey'> & { apiKey: string; hasKey: boolean }) | null
  >(null)
  const [discovered, setDiscovered] = useState<DiscoveredRealtimeModel[]>([])
  const [loadingModels, setLoadingModels] = useState(false)
  const [testing, setTesting] = useState(false)
  const [testResult, setTestResult] = useState<{ ok: boolean; text: string }>()
  const [showAdvanced, setShowAdvanced] = useState(false)

  const startNew = (preset: RealtimePreset) => {
    const tpl = REALTIME_TEMPLATES[preset]
    setEditing({
      id: '',
      name: tpl.name,
      preset,
      protocol: tpl.protocol,
      endpoint: tpl.endpoint,
      model: tpl.model,
      voice: tpl.voice,
      language: '',
      inputSampleRate: tpl.inputSampleRate,
      outputSampleRate: tpl.outputSampleRate,
      vadMode: 'server_vad',
      inputTranscription: 'auto',
      schemaDialect: tpl.schemaDialect,
      delegationMode: tpl.delegationMode,
      apiKey: '',
      hasKey: false,
    })
    setDiscovered([])
    setTestResult(undefined)
    setShowAdvanced(preset === 'custom')
  }

  const startEdit = (profile: RealtimeProfile) => {
    setEditing({ ...profile, apiKey: '' })
    setDiscovered([])
    setTestResult(undefined)
    setShowAdvanced(false)
  }

  const fetchModels = async () => {
    if (!editing) return
    setLoadingModels(true)
    try {
      const list: DiscoveredRealtimeModel[] = await native('realtimeModels', {
        id: editing.id,
        preset: editing.preset,
        endpoint: editing.endpoint,
        apiKey: editing.apiKey,
      })
      setDiscovered(list)
      notify(`获取到 ${list.length} 个实时语音模型`)
    } catch (e) {
      notify((e as Error).message)
    } finally {
      setLoadingModels(false)
    }
  }

  const runTest = async () => {
    if (!editing) return
    setTesting(true)
    setTestResult(undefined)
    try {
      const res = await native('realtimeTest', editing)
      setTestResult({
        ok: true,
        text: `${res.detail ?? '连接成功'}（${res.latencyMs ?? 0} ms）`,
      })
    } catch (e) {
      setTestResult({ ok: false, text: (e as Error).message })
    } finally {
      setTesting(false)
    }
  }

  const save = async () => {
    if (!editing) return
    try {
      const next: RealtimeState = await native('realtimeSave', { ...editing, activate: true })
      onChange(next)
      setEditing(null)
      notify('已保存语音服务')
    } catch (e) {
      notify((e as Error).message)
    }
  }

  const activate = async (id: string) => {
    const next: RealtimeState = await native('realtimeSelect', { id })
    onChange(next)
    notify('已切换默认实时语音服务')
  }

  const remove = async (id: string) => {
    const next: RealtimeState = await native('realtimeDelete', { id })
    onChange(next)
    notify('已删除语音服务')
  }

  if (editing) {
    const tpl = REALTIME_TEMPLATES[editing.preset]
    return (
      <div class="profileCard">
        <div class="between">
          <b>{editing.id ? '编辑实时语音服务' : '新增实时语音服务'}</b>
          <button class="chip" onClick={() => setEditing(null)}>
            取消
          </button>
        </div>

        <div class="formGrid">
          <label class="field">
            服务预设
            <select
              value={editing.preset}
              onChange={(e) => {
                const preset = e.currentTarget.value as RealtimePreset
                const next = REALTIME_TEMPLATES[preset]
                setEditing({
                  ...editing,
                  preset,
                  name: editing.id ? editing.name : next.name,
                  protocol: next.protocol,
                  endpoint: next.endpoint,
                  model: next.model,
                  voice: next.voice,
                  inputSampleRate: next.inputSampleRate,
                  outputSampleRate: next.outputSampleRate,
                  schemaDialect: next.schemaDialect,
                  delegationMode: next.delegationMode,
                })
                setDiscovered([])
              }}
            >
              {(Object.keys(REALTIME_TEMPLATES) as RealtimePreset[]).map((k) => (
                <option key={k} value={k}>
                  {REALTIME_TEMPLATES[k].label}
                </option>
              ))}
            </select>
          </label>
          <small>{tpl.note}</small>

          <label class="field">
            显示名称
            <input
              value={editing.name}
              onInput={(e) => setEditing({ ...editing, name: e.currentTarget.value })}
            />
          </label>

          <label class="field">
            API Key
            <input
              type="password"
              autoComplete="off"
              placeholder={editing.hasKey ? '已保存（留空则保持不变）' : '输入 API Key'}
              value={editing.apiKey}
              onInput={(e) => setEditing({ ...editing, apiKey: e.currentTarget.value })}
            />
          </label>

          <label class="field">
            模型 ID
            <div class="fieldInline">
              <input
                class="mono"
                placeholder="例如 qwen/qwen3.8-omni-flash-realtime"
                value={editing.model}
                onInput={(e) => setEditing({ ...editing, model: e.currentTarget.value })}
              />
              <button class="chip" disabled={loadingModels} onClick={fetchModels}>
                {loadingModels ? '拉取中' : '发现模型'}
              </button>
            </div>
          </label>

          {discovered.length > 0 && (
            <label class="field">
              从发现的实时模型选择
              <select
                value={editing.model}
                onChange={(e) => {
                  const m = discovered.find((x) => x.id === e.currentTarget.value)
                  const isQwen = e.currentTarget.value.toLowerCase().includes('qwen')
                  setEditing({
                    ...editing,
                    model: e.currentTarget.value,
                    inputSampleRate: isQwen ? 16000 : editing.inputSampleRate,
                    delegationMode: m?.supportsClientDelegation ? 'native-muse' : 'auto',
                  })
                }}
              >
                <option value="">选择模型…</option>
                {discovered.map((m) => (
                  <option key={m.id} value={m.id}>
                    {m.id}
                    {m.supportsClientDelegation ? ' · 原生委派' : ''}
                  </option>
                ))}
              </select>
            </label>
          )}

          <div class="fieldRow">
            <label class="field">
              音色（可选）
              <input
                placeholder="如 Tina / Cherry / alloy"
                value={editing.voice}
                onInput={(e) => setEditing({ ...editing, voice: e.currentTarget.value })}
              />
            </label>
            <label class="field">
              传输协议
              <select
                value={editing.protocol}
                onChange={(e) =>
                  setEditing({ ...editing, protocol: e.currentTarget.value as RealtimeProtocol })
                }
              >
                <option value="openai_live_webrtc">GPT Live (WebRTC)</option>
                <option value="openai_live_ws">GPT Live (WebSocket)</option>
                <option value="openai_realtime_ws">Realtime 通用 (WebSocket)</option>
                <option value="gemini_live_ws">Gemini Live (WebSocket)</option>
              </select>
            </label>
          </div>

          <button
            class="collapseToggle"
            aria-expanded={showAdvanced}
            onClick={() => setShowAdvanced(!showAdvanced)}
          >
            <span>高级参数（服务地址、采样率、VAD、协议方言）</span>
            <ChevronDown size={13} />
          </button>

          {showAdvanced && (
            <div class="formGrid">
              <label class="field">
                服务地址（留空使用预设默认）
                <input
                  class="mono"
                  placeholder="https://... 或 wss://..."
                  value={editing.endpoint}
                  onInput={(e) => setEditing({ ...editing, endpoint: e.currentTarget.value })}
                />
              </label>
              <div class="fieldRow">
                <label class="field">
                  输入采样率
                  <select
                    value={String(editing.inputSampleRate)}
                    onChange={(e) =>
                      setEditing({ ...editing, inputSampleRate: Number(e.currentTarget.value) })
                    }
                  >
                    <option value="0">自动</option>
                    <option value="16000">16000 Hz（Qwen / Gemini）</option>
                    <option value="24000">24000 Hz（OpenAI）</option>
                  </select>
                </label>
                <label class="field">
                  VAD 检测
                  <select
                    value={editing.vadMode}
                    onChange={(e) => setEditing({ ...editing, vadMode: e.currentTarget.value })}
                  >
                    <option value="server_vad">服务端 VAD</option>
                    <option value="semantic_vad">语义 VAD</option>
                  </select>
                </label>
              </div>
              <div class="fieldRow">
                <label class="field">
                  输入转写
                  <select
                    value={editing.inputTranscription}
                    onChange={(e) =>
                      setEditing({ ...editing, inputTranscription: e.currentTarget.value })
                    }
                  >
                    <option value="auto">自动适配</option>
                    <option value="off">关闭</option>
                    <option value="empty">启用（服务端默认）</option>
                    <option value="gpt-4o-mini-transcribe">gpt-4o-mini-transcribe</option>
                    <option value="qwen3-asr-flash-realtime">qwen3-asr-flash-realtime</option>
                  </select>
                </label>
                <label class="field">
                  任务协作模式
                  <select
                    value={editing.delegationMode}
                    onChange={(e) =>
                      setEditing({ ...editing, delegationMode: e.currentTarget.value })
                    }
                  >
                    <option value="auto">自动识别</option>
                    <option value="native-live">GPT Live 原生委派</option>
                    <option value="native-muse">Muse 原生委派</option>
                    <option value="function-calling">非阻塞函数调用</option>
                  </select>
                </label>
              </div>
            </div>
          )}

          {testResult && (
            <div class={`disclosure ${testResult.ok ? 'mint' : 'amber'}`}>{testResult.text}</div>
          )}

          <div class="between" style="padding-top: 4px">
            <button class="chip" disabled={testing} onClick={runTest}>
              {testing ? '测试中…' : '测试连接'}
            </button>
            <button class="primary" onClick={save}>
              <Check size={14} />
              保存并启用
            </button>
          </div>
        </div>
      </div>
    )
  }

  return (
    <>
      <div class="sectionHead">
        <h3>实时语音服务（同频）</h3>
        <button class="chip" onClick={() => startNew('openrouter')}>
          <Plus size={12} />
          添加服务
        </button>
      </div>

      {!state.profiles.length && (
        <div class="profileCard active">
          <div class="between">
            <b>配置实时语音（同频）</b>
            <span class="badge warn">必填</span>
          </div>
          <small>
            实时语音是 Jarvis 的核心体验。选一个服务填入 Key，随时按 ⌃⌥V 直接开口指挥电脑干活：
          </small>
          <div class="strip">
            <button class="chip" onClick={() => startNew('openai-live')}>
              + GPT Live 1.2
            </button>
            <button class="chip" onClick={() => startNew('openrouter')}>
              + OpenRouter (Qwen3.8 Omni)
            </button>
            <button class="chip" onClick={() => startNew('dashscope')}>
              + 阿里云百炼
            </button>
            <button class="chip" onClick={() => startNew('gemini-live')}>
              + Gemini Live
            </button>
            <button class="chip" onClick={() => startNew('custom')}>
              + 自定义
            </button>
          </div>
        </div>
      )}

      {state.profiles.map((p) => {
        const isActive = p.id === state.activeId
        return (
          <div class={`profileCard ${isActive ? 'active' : ''}`} key={p.id}>
            <div class="between">
              <b>{p.name}</b>
              <div class="row" style="gap: 5px">
                {isActive && <span class="badge ok">使用中</span>}
                {!p.hasKey && <span class="badge warn">缺密钥</span>}
              </div>
            </div>
            <div class="profileMeta">
              <span class="mono">{p.model}</span>
              <span>·</span>
              <span>{p.protocol === 'openai_live_webrtc' ? 'WebRTC' : 'WebSocket'}</span>
              {p.voice && (
                <>
                  <span>·</span>
                  <span>音色 {p.voice}</span>
                </>
              )}
            </div>
            <div class="strip">
              {!isActive && (
                <button class="chip" onClick={() => void activate(p.id)}>
                  设为当前
                </button>
              )}
              <button class="chip" onClick={() => startEdit(p)}>
                编辑
              </button>
              <button class="chip rose" onClick={() => void remove(p.id)}>
                <Trash size={11} />
                删除
              </button>
            </div>
          </div>
        )
      })}

    </>
  )
}

// MARK: - 3. Conversation Pacing Tab (Recommended)

function PacingTab({
  state,
  onChange,
  notify,
}: {
  state: DecisionState
  onChange: (next: DecisionState) => void
  notify: (msg: string) => void
}) {
  const [editing, setEditing] = useState<
    (Omit<DecisionProfile, 'hasKey'> & { apiKey: string; hasKey: boolean }) | null
  >(null)
  const [models, setModels] = useState<DiscoveredDecisionModel[]>([])
  const [loadingModels, setLoadingModels] = useState(false)
  const [testing, setTesting] = useState(false)
  const [testResult, setTestResult] = useState<{ ok: boolean; text: string }>()

  const startNew = (preset: DecisionPreset) => {
    const tpl = DECISION_TEMPLATES[preset]
    setEditing({
      id: '',
      name: tpl.name,
      preset,
      endpoint: tpl.endpoint,
      modelsEndpoint: tpl.modelsEndpoint,
      model: tpl.model,
      apiKey: '',
      hasKey: false,
    })
    setModels([])
    setTestResult(undefined)
  }

  const toggleEnabled = async (enabled: boolean) => {
    const next: DecisionState = await native('decisionToggle', { enabled })
    onChange(next)
  }

  const discover = async () => {
    if (!editing) return
    setLoadingModels(true)
    try {
      const list: DiscoveredDecisionModel[] = await native('decisionModels', editing)
      setModels(list)
      notify(`获取到 ${list.length} 个兼容决策模型`)
    } catch (e) {
      notify((e as Error).message)
    } finally {
      setLoadingModels(false)
    }
  }

  const runTest = async () => {
    if (!editing) return
    setTesting(true)
    setTestResult(undefined)
    try {
      const res = await native('decisionTest', editing)
      setTestResult({
        ok: true,
        text: `验证通过 · 实际响应模型 ${res.resolvedModel}（${res.latencyMs} ms，置信度 ${(Number(res.probability) * 100).toFixed(1)}%）`,
      })
    } catch (e) {
      setTestResult({ ok: false, text: (e as Error).message })
    } finally {
      setTesting(false)
    }
  }

  const save = async () => {
    if (!editing) return
    try {
      const next: DecisionState = await native('decisionSave', {
        ...editing,
        activate: true,
        enable: true,
      })
      onChange(next)
      setEditing(null)
      notify('已保存并启用决策服务')
    } catch (e) {
      notify((e as Error).message)
    }
  }

  if (editing) {
    return (
      <div class="profileCard">
        <div class="between">
          <b>{editing.id ? '编辑决策服务' : '新增决策服务'}</b>
          <button class="chip" onClick={() => setEditing(null)}>
            取消
          </button>
        </div>
        <div class="formGrid">
          <label class="field">
            服务预设
            <select
              value={editing.preset}
              onChange={(e) => {
                const preset = e.currentTarget.value as DecisionPreset
                const tpl = DECISION_TEMPLATES[preset]
                setEditing({
                  ...editing,
                  preset,
                  name: editing.id ? editing.name : tpl.name,
                  endpoint: tpl.endpoint,
                  modelsEndpoint: tpl.modelsEndpoint,
                  model: tpl.model,
                })
                setModels([])
              }}
            >
              {(Object.keys(DECISION_TEMPLATES) as DecisionPreset[]).map((k) => (
                <option key={k} value={k}>
                  {DECISION_TEMPLATES[k].label}
                </option>
              ))}
            </select>
          </label>
          <label class="field">
            显示名称
            <input
              value={editing.name}
              onInput={(e) => setEditing({ ...editing, name: e.currentTarget.value })}
            />
          </label>
          <label class="field">
            API Key
            <input
              type="password"
              autoComplete="off"
              placeholder={editing.hasKey ? '已保存（留空则保持不变）' : '输入 API Key'}
              value={editing.apiKey}
              onInput={(e) => setEditing({ ...editing, apiKey: e.currentTarget.value })}
            />
          </label>
          <label class="field">
            模型 ID
            <div class="fieldInline">
              <input
                class="mono"
                placeholder="例如 jev-latest 或 typesafe/jev-router"
                value={editing.model}
                onInput={(e) => setEditing({ ...editing, model: e.currentTarget.value })}
              />
              <button class="chip" disabled={loadingModels} onClick={discover}>
                {loadingModels ? '拉取中' : '发现模型'}
              </button>
            </div>
          </label>
          {models.length > 0 && (
            <label class="field">
              选择发现的模型
              <select
                value={editing.model}
                onChange={(e) => setEditing({ ...editing, model: e.currentTarget.value })}
              >
                <option value="">选择模型…</option>
                {models.map((m) => (
                  <option key={m.id} value={m.id}>
                    {m.id}
                  </option>
                ))}
              </select>
            </label>
          )}
          <label class="field">
            决策接口地址
            <input
              class="mono"
              placeholder="https://api.typesafe.ai/v1/systemone"
              value={editing.endpoint}
              onInput={(e) => setEditing({ ...editing, endpoint: e.currentTarget.value })}
            />
          </label>

          {testResult && (
            <div class={`disclosure ${testResult.ok ? 'mint' : 'amber'}`}>{testResult.text}</div>
          )}

          <div class="between" style="padding-top: 4px">
            <button class="chip" disabled={testing} onClick={runTest}>
              {testing ? '测试中…' : '测试连接'}
            </button>
            <button class="primary" onClick={save}>
              <Check size={14} />
              保存并启用
            </button>
          </div>
        </div>
      </div>
    )
  }

  return (
    <>
      <label class="toggleRow">
        <div>
          <div class="row" style="gap: 6px; margin-bottom: 2px">
            <b>对话节奏与插话判断</b>
            <span class="badge ok">推荐</span>
          </div>
          <small>
            强烈建议配置。配好后，通话中随时插话、改口、顺手派新活和开口汇报的时机都会自然得多；暂未配置也可先体验。
          </small>
        </div>
        <input
          type="checkbox"
          checked={state.enabled}
          disabled={!state.profiles.length && !state.enabled}
          onChange={(e) => void toggleEnabled(e.currentTarget.checked)}
        />
      </label>

      <div class="sectionHead">
        <h3>节奏模型服务</h3>
        <button class="chip" onClick={() => startNew('typesafe')}>
          <Plus size={12} />
          添加服务
        </button>
      </div>

      {!state.profiles.length && (
        <div class="profileCard">
          <div class="between">
            <b>接入 Jev 或兼容服务</b>
            <span class="badge ok">强烈推荐</span>
          </div>
          <small>不填时语音也能用，但复杂插话与多任务衔接效果会打折扣。推荐直接接入：</small>
          <div class="strip">
            <button class="chip" onClick={() => startNew('typesafe')}>
              + TypeSafe (Jev)
            </button>
            <button class="chip" onClick={() => startNew('openrouter')}>
              + OpenRouter System One
            </button>
            <button class="chip" onClick={() => startNew('custom')}>
              + 自定义
            </button>
          </div>
        </div>
      )}

      {state.profiles.map((p) => {
        const isActive = state.enabled && p.id === state.activeId
        return (
          <div class={`profileCard ${isActive ? 'active' : ''}`} key={p.id}>
            <div class="between">
              <b>{p.name}</b>
              <div class="row" style="gap: 5px">
                {isActive && <span class="badge ok">已启用</span>}
                {!p.hasKey && p.preset !== 'custom' && <span class="badge warn">缺密钥</span>}
              </div>
            </div>
            <div class="profileMeta">
              <span class="mono">{p.model}</span>
              <span>·</span>
              <span class="mono">{p.endpoint}</span>
            </div>
            <div class="strip">
              {(!isActive || !state.enabled) && (
                <button
                  class="chip"
                  onClick={async () => {
                    await native('decisionSelect', { id: p.id })
                    const next: DecisionState = await native('decisionToggle', { enabled: true })
                    onChange(next)
                    notify('已切换决策服务')
                  }}
                >
                  启用此项
                </button>
              )}
              <button class="chip" onClick={() => setEditing({ ...p, apiKey: '' })}>
                编辑
              </button>
              <button
                class="chip rose"
                onClick={async () => {
                  const next: DecisionState = await native('decisionDelete', { id: p.id })
                  onChange(next)
                  notify('已删除决策服务')
                }}
              >
                <Trash size={11} />
                删除
              </button>
            </div>
          </div>
        )
      })}
    </>
  )
}

// MARK: - 4. General & Auto-Update Tab

function GeneralTab({
  update,
  view,
  onUpdateChange,
  notify,
}: {
  update: UpdateState
  view: ViewState
  onUpdateChange: (next: UpdateState) => void
  notify: (msg: string) => void
}) {
  const [confirmForce, setConfirmForce] = useState(false)

  const checkNow = async () => {
    try {
      const next: UpdateState = await native('updateCheck')
      onUpdateChange(next)
      if (next.phase === 'upToDate') notify('当前已是最新版本')
    } catch (e) {
      notify((e as Error).message)
    }
  }

  const applyNow = async (force = false) => {
    try {
      await native('updateApply', { force })
    } catch (e) {
      if (!force && update.busy) {
        setConfirmForce(true)
      }
      notify((e as Error).message)
    }
  }

  const toggleAuto = async (enabled: boolean) => {
    try {
      const next: UpdateState = await native('updateToggleAuto', { enabled })
      onUpdateChange(next)
    } catch (e) {
      notify((e as Error).message)
    }
  }

  return (
    <>
      <div class="profileCard">
        <div class="between">
          <div>
            <b>应用更新</b>
            <div class="small">
              当前版本 v{update.currentVersion}（Build {update.currentBuild}）
            </div>
          </div>
          <span class={`badge ${update.ready ? 'ok' : ''}`}>
            {update.phase === 'checking'
              ? '检查中…'
              : update.phase === 'downloading'
                ? '下载验证中'
                : update.phase === 'ready'
                  ? `v${update.latestVersion} 已就绪`
                  : update.phase === 'installing'
                    ? '安装中…'
                    : update.phase === 'upToDate'
                      ? '已是最新'
                      : '就绪'}
          </span>
        </div>

        {update.phase === 'downloading' && (
          <div class="progressTrack">
            <div class="progressFill" style={{ width: `${Math.round(update.progress * 100)}%` }} />
          </div>
        )}

        {update.error && <div class="agentIssue">{update.error}</div>}

        {update.notes && (
          <div class="notesBox">
            <div class="small" style="margin-bottom: 4px">
              v{update.latestVersion} 更新说明
            </div>
            {update.notes}
          </div>
        )}

        {confirmForce && update.busy && (
          <div class="disclosure amber">
            当前{update.busyReason}。立即重启将中止进行中的工作，确定要强制重启更新吗？
            <div class="row" style="margin-top: 6px">
              <button class="chip" onClick={() => setConfirmForce(false)}>
                稍后再更
              </button>
              <button class="primary" onClick={() => void applyNow(true)}>
                强制重启并更新
              </button>
            </div>
          </div>
        )}

        <div class="between">
          <button
            class="chip"
            disabled={update.phase === 'checking' || update.phase === 'downloading'}
            onClick={checkNow}
          >
            <Refresh size={12} />
            检查更新
          </button>
          {update.ready && (
            <button class="primary" onClick={() => void applyNow(false)}>
              <Download size={13} />
              立即更新并重启
            </button>
          )}
        </div>
      </div>

      <label class="toggleRow">
        <div>
          <b style="display: block">自动更新</b>
          <small>
            后台静默准备新版本，空闲时自动重启更新，不打断正在进行的通话或任务。
          </small>
        </div>
        <input
          type="checkbox"
          checked={update.autoUpdate}
          onChange={(e) => void toggleAuto(e.currentTarget.checked)}
        />
      </label>

      <label class="toggleRow">
        <div>
          <b style="display: block">登录时自动打开</b>
          <small>随 macOS 启动常驻菜单栏。</small>
        </div>
        <input
          type="checkbox"
          checked={view.loginItem}
          onChange={() => void native('loginItemToggle')}
        />
      </label>

      <div class="profileCard">
        <b>快捷键</b>
        <div class="line">
          <span class="sub">打开 / 收起 Jarvis</span>
          <kbd>⌃ ⌥ J</kbd>
        </div>
        <div class="line">
          <span class="sub">开始 / 结束同频语音</span>
          <kbd>⌃ ⌥ V</kbd>
        </div>
        <div class="line">
          <span class="sub">新建对话</span>
          <kbd>⌘ N</kbd>
        </div>
        <div class="line">
          <span class="sub">停止当前任务</span>
          <kbd>⌘ .</kbd>
        </div>
      </div>

      <div class="profileCard">
        <div class="between">
          <b>配置与数据目录</b>
          <small class="mono">~/.jarvis</small>
        </div>
        <small>配置、凭据与默认工作区均保存在本地目录中。</small>
      </div>
    </>
  )
}
