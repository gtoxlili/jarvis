import { useEffect, useRef, useState } from 'preact/hooks'
import { ArrowUpRight, Check, ChevronDown, Layers, Refresh, Sliders } from './LineMarks'
import { native } from './bridge'
import type { AgentCatalog, AgentProfile, Agents } from './types'

export function modelLabel(value: string) {
  const name = value.replace(/^other\//, '')
  return /^gpt[- _]/i.test(name) ? name.replace(/[- _]+/g, ' ').toUpperCase() : name
}

const effortLevels: Record<string, string> = {
  off: '关闭',
  none: '关闭',
  minimal: '极低',
  low: '低',
  medium: '中',
  high: '高',
  xhigh: '很高',
  max: '最高',
}

export function currentAgent(agents?: Agents) {
  return agents?.providers.find((p) => p.id === agents.current)
}

export function shortName(profile?: AgentProfile) {
  return profile ? profile.shortTitle || profile.title : 'Agent'
}

export function AgentLight({ profile, busy }: { profile?: AgentProfile; busy?: boolean }) {
  return (
    <i
      aria-hidden="true"
      class={`agentLight ${busy ? 'running' : ''}`}
      style={profile?.accent ? ({ '--light': profile.accent } as any) : undefined}
    />
  )
}

export function AgentButton({
  profile,
  model,
  busy,
  disabled = busy,
  open,
  toggle,
}: {
  profile?: AgentProfile
  model?: string
  busy: boolean
  disabled?: boolean
  open: boolean
  toggle: () => void
}) {
  const selection = model || profile?.model
  return (
    <button
      class="agentButton"
      aria-label="选择本机 Agent"
      aria-expanded={open}
      disabled={disabled || !profile}
      onClick={toggle}
      title={`${profile?.title ?? '本机 Agent'}${selection ? ' · ' + modelLabel(selection) : ''}　切换 Agent 或模型`}
    >
      <AgentLight profile={profile} busy={busy} />
      <b>{shortName(profile)}</b>
      {profile && !profile.path && <small class="amber">未找到</small>}
      {profile?.path && selection && <small>{modelLabel(selection)}</small>}
      <ChevronDown size={13} />
    </button>
  )
}

export function AgentPicker({
  agents,
  changed,
  close,
  openSettings,
  inCall,
}: {
  agents: Agents
  inCall?: AgentProfile
  changed: (value: Agents) => void
  close: () => void
  openSettings?: () => void
}) {
  const [available, list] = useState(agents)
  const [selected, pick] = useState(currentAgent(agents) ?? agents.providers[0])
  const [directory, pending] = useState<Pick<Agents, 'workspace' | 'customWorkspace'>>(agents)
  const [catalog, loaded] = useState<AgentCatalog>()
  const [showMore, setShowMore] = useState(false)
  const [issue, failed] = useState('')
  const [scanning, scan] = useState(false)
  const [saving, save] = useState(false)
  const [epoch, refresh] = useState(0)
  const attempts = useRef(0)

  const { id, path, model, effort, permissionMode } = selected
  const catalogModel = id === 'agy' ? model : ''
  const active = currentAgent(agents)
  const folderName = directory.customWorkspace ? directory.workspace : '~/.jarvis/workspace'
  const split = folderName.lastIndexOf('/') + 1
  const replaces =
    !active ||
    active.id !== id ||
    active.model !== model ||
    active.effort !== effort ||
    active.permissionMode !== permissionMode

  const installed = available.providers.filter((p) => !!p.path)
  const uninstalled = available.providers.filter((p) => !p.path)

  useEffect(() => {
    const attempt = ++attempts.current
    loaded(undefined)
    failed('')
    if (!path) return
    native('agentModels', { id, model: catalogModel }).then(
      (result: AgentCatalog) => {
        if (attempt === attempts.current) loaded(result)
      },
      (error) => {
        if (attempt === attempts.current) failed(error.message)
      },
    )
    return () => {
      attempts.current++
    }
  }, [id, epoch, path, catalogModel])

  const choices = catalog?.models ?? []
  const option = choices.find((m) => m.id === model)
  const efforts =
    (model
      ? option?.efforts
      : (catalog?.efforts ?? choices.find((m) => m.id === catalog?.preferred)?.efforts)) ?? []

  const folder = async (reset: boolean) => {
    save(true)
    try {
      const next = await native('agentWorkspace', { reset })
      if (next) pending(next)
    } catch (error) {
      failed((error as Error).message)
    } finally {
      save(false)
    }
  }

  const pickCustomBinary = async () => {
    try {
      const chosen = await native('agentPickBinary')
      if (!chosen?.path) return
      const next: Agents = await native('agentSetBinary', { id, path: chosen.path })
      list(next)
      changed(next)
      const updated = next.providers.find((p) => p.id === id)
      if (updated) pick(updated)
      refresh((n) => n + 1)
    } catch (error) {
      failed((error as Error).message)
    }
  }

  const apply = async () => {
    save(true)
    try {
      const next: Agents = await native('agentChoose', {
        id,
        model,
        effort,
        permissionMode,
        customBinaryPath: selected.customBinaryPath,
        workspace: directory.workspace,
      })
      changed(next)
      close()
    } catch (error) {
      failed((error as Error).message)
    } finally {
      save(false)
    }
  }

  const discover = async () => {
    scan(true)
    try {
      const found: Agents = await native('agents', { refresh: true })
      list(found)
      changed(found)
      const nextSel = found.providers.find((p) => p.id === id) ?? found.providers[0]
      if (nextSel) pick(nextSel)
      refresh((n) => n + 1)
    } catch (error) {
      failed((error as Error).message)
    } finally {
      scan(false)
    }
  }

  return (
    <div class="agentPicker scroll" aria-label="本机 Agent 设置">
      <div class="between">
        <span>已检测到 {installed.length} 个本机 Agent</span>
        <div class="row" style="gap: 5px">
          <button class="chip" disabled={scanning} onClick={discover}>
            <Refresh size={12} />
            {scanning ? '检测中' : '重新检测'}
          </button>
          {openSettings && (
            <button
              class="chip"
              title="设置与服务"
              onClick={openSettings}
            >
              <Sliders size={12} />
              更多
            </button>
          )}
        </div>
      </div>

      {installed.length > 0 && (
        <div class="providers">
          {installed.map((p) => (
            <button key={p.id} aria-pressed={id === p.id} onClick={() => pick(p)}>
              <AgentLight profile={p} />
              <b>{p.shortTitle}</b>
            </button>
          ))}
        </div>
      )}

      {!path && (
        <div class="profileCard">
          <div class="between">
            <b>{selected.title}</b>
            <span class="badge warn">未检测到</span>
          </div>
          <small>如果已经安装但未在默认 PATH 中找到，可手动指定可执行文件路径。</small>
          {selected.installCommand && (
            <div class="cmdRow">
              <code>{selected.installCommand}</code>
              <button
                class="chip"
                onClick={() => void native('agentCopy', { text: selected.installCommand })}
              >
                复制
              </button>
            </div>
          )}
          <div class="row">
            <button class="chip" onClick={pickCustomBinary}>
              手动指定路径…
            </button>
            {selected.docsURL && (
              <button
                class="chip"
                onClick={() => void native('agentURL', { url: selected.docsURL })}
              >
                安装文档 <ArrowUpRight size={11} />
              </button>
            )}
          </div>
        </div>
      )}

      {path && (
        <>
          <div class={`agentChoices ${selected.supportsEffort || efforts.length ? '' : 'single'}`}>
            <label>
              模型{' '}
              <select
                aria-label="模型"
                value={model}
                onChange={(e) => pick({ ...selected, model: e.currentTarget.value, effort: '' })}
              >
                <option value="">{!catalog && !issue ? '读取模型…' : '默认模型'}</option>
                {model && !option && <option value={model}>{modelLabel(model)}</option>}
                {choices.map((m) => (
                  <option key={m.id} value={m.id}>
                    {modelLabel(m.title)}
                  </option>
                ))}
              </select>
            </label>
            {(selected.supportsEffort || efforts.length > 0 || effort) && (
              <label>
                推理{' '}
                <select
                  aria-label="推理强度"
                  value={effort}
                  disabled={!efforts.length && !effort}
                  onChange={(e) => pick({ ...selected, effort: e.currentTarget.value })}
                >
                  <option value="">
                    {!catalog && !issue ? '读取中…' : !efforts.length && !effort ? '自动' : '默认'}
                  </option>
                  {effort && !efforts.includes(effort) && (
                    <option value={effort}>{effortLevels[effort] ?? effort}</option>
                  )}
                  {efforts
                    .filter((e) => Object.hasOwn(effortLevels, e))
                    .map((e) => (
                      <option key={e} value={e}>
                        {effortLevels[e]}
                      </option>
                    ))}
                </select>
              </label>
            )}
          </div>

          {selected.permissionModes.length > 1 && (
            <div class="agentChoices single">
              <label>
                权限模式{' '}
                <select
                  aria-label="权限模式"
                  value={permissionMode}
                  onChange={(e) => pick({ ...selected, permissionMode: e.currentTarget.value })}
                >
                  {selected.permissionModes.map((pm) => (
                    <option key={pm.id} value={pm.id}>
                      {pm.title}
                    </option>
                  ))}
                </select>
              </label>
            </div>
          )}
        </>
      )}

      <div class="agentWorkspace">
        <div class="between">
          <small>默认工作目录</small>
          {directory.customWorkspace && (
            <button disabled={saving} onClick={() => folder(true)}>
              恢复默认
            </button>
          )}
          <button disabled={saving} onClick={() => folder(false)}>
            更换目录…
          </button>
        </div>
        <button
          class="agentFolder"
          title={directory.workspace}
          aria-label="在 Finder 中打开工作目录"
          onClick={() =>
            native('agentReveal', { workspace: directory.workspace }).catch((e) => failed(e.message))
          }
        >
          <Layers size={14} />
          <span>
            <span>{folderName.slice(0, split)}</span>
            <b>{folderName.slice(split)}</b>
          </span>
          <ArrowUpRight size={13} />
        </button>
      </div>

      {uninstalled.length > 0 && (
        <div>
          <button
            class="collapseToggle"
            aria-expanded={showMore}
            onClick={() => setShowMore(!showMore)}
          >
            <span>更多支持的 Agent（{uninstalled.length} 个未安装）</span>
            <ChevronDown size={13} />
          </button>
          {showMore && (
            <div class="providers" style="margin-top: 4px">
              {uninstalled.map((p) => (
                <button
                  key={p.id}
                  class="uninstalled"
                  aria-pressed={id === p.id}
                  onClick={() => pick(p)}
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

      {issue && <span class="agentIssue">{issue}</span>}

      <div class="between agentApply">
        <span class="sub">
          {inCall ? (
            <>
              本次仍用 {shortName(inCall)}
              <br />
              下次通话生效
            </>
          ) : replaces || directory.workspace !== agents.workspace ? (
            '切换后开始新对话，各 Agent 独立保存偏好。'
          ) : (
            '文字与同频通话共用此设置。'
          )}
        </span>
        <button class="primary" disabled={!path || scanning || saving} onClick={apply}>
          <Check size={15} />
          {replaces ? '使用 ' + shortName(selected) : '完成'}
        </button>
      </div>
    </div>
  )
}
