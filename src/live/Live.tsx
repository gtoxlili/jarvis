import { useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import {
  ArrowLeft,
  Check,
  Clock,
  Collapse,
  EndCall,
  Expand,
  Microphone,
  MicOff,
  Mute,
  Pin,
  Pulse,
  Signature,
  Sliders,
  Stow,
  Unpin,
  Volume,
  X,
} from '../LineMarks'
import { native } from '../bridge'
import { AgentButton, AgentPicker, currentAgent, shortName } from '../AgentPicker'
import { ActivityTrail, AgentQuestion } from '../ActivityTrail'
import { AgentText } from '../AgentText'
import type { ActivityLog, AgentProfile, Agents, RealtimeState } from '../types'
import { LiveLink, type Phase } from './link'
import { captionsFor, type Fragment } from './conversation'
import { Resonance } from './Resonance'
import './voice.css'

export function VoiceKey({ open }: { open: () => void }) {
  return (
    <button
      type="button"
      class="voiceKey"
      aria-label="发起同频语音"
      title="同频语音  ⌃⌥V　⌥ 点按只看字幕"
      onClick={(event) => {
        if (event.altKey) subtitlesOnly = true
        open()
      }}
    >
      <Pulse size={21} />
    </button>
  )
}

interface Props {
  visible: boolean
  agents?: Agents
  realtime: RealtimeState
  settingsChanged: (next: Agents) => void
  openVoiceSettings: () => void
  micCommand?: { id: string; muted: boolean }
  lowPower: boolean
  pinned: boolean
  folded: boolean
  fold: (value: boolean) => void
  close: () => void
}

const duration = (ms: number) =>
  `${Math.floor(ms / 60000)
    .toString()
    .padStart(2, '0')}:${(Math.floor(ms / 1000) % 60).toString().padStart(2, '0')}`

function Elapsed({ since }: { since: number }) {
  const [now, tick] = useState(Date.now())
  useLayoutEffect(() => {
    const timer = setInterval(() => tick(Date.now()), 1000)
    return () => clearInterval(timer)
  }, [since])
  return <time>{duration(Math.max(0, now - since))}</time>
}

function OriginalAnswer({
  row,
  agent,
  log,
  notify,
}: {
  row: Fragment
  agent: string
  log?: ActivityLog
  notify: (s: string) => void
}) {
  const [expanded, expand] = useState(false)
  return (
    <section>
      {log && <ActivityTrail log={log} notify={notify} />}
      <details class="agentResult" onToggle={(event) => expand(event.currentTarget.open)}>
        <summary>
          {agent} · {row.steps?.join('、') || '执行结果'}
          <time>{duration(row.start)}</time>
        </summary>
        {expanded && <AgentText text={row.text} notify={notify} />}
      </details>
    </section>
  )
}

let introduced = false
let subtitlesOnly = false

export function Live(props: Props) {
  const { visible, realtime, lowPower, pinned, folded, fold, close } = props
  const [connectedAgent, identify] = useState<AgentProfile>()
  const selected = currentAgent(props.agents)
  const profile = connectedAgent ?? selected
  const activeRealtime =
    realtime.profiles.find((p) => p.id === realtime.activeId) ?? realtime.profiles[0]

  const [choosing, choose] = useState(false)
  const [task, draw] = useState<{ log: ActivityLog }>()
  const request = task?.log.waiting.values().next().value
  const latest = useRef(props)
  latest.current = props
  const sheet = useRef<HTMLDialogElement>(null)
  const scrollback = useRef<HTMLDivElement>(null)
  const following = useRef(true)
  const current = useRef<LiveLink>()

  const [phase, setPhase] = useState<Phase>()
  const [muted, mute] = useState(false)
  const [silent, silence] = useState(subtitlesOnly)
  const [issue, warn] = useState('')
  const [progress, setProgress] = useState('')
  const [ledger, review] = useState(false)
  const [at, connectedAt] = useState(0)
  const [parts, remember] = useState<Fragment[]>([])
  const [recent, showWords] = useState(false)

  const transcript = useMemo(() => captionsFor(parts), [parts])
  const active = phase === 'connected'
  const link = current.current
  const canFold = active && !choosing

  function begin() {
    if (current.current || !visible || !activeRealtime || !profile?.path) return
    identify(selected)
    mute(false)
    warn('')
    setProgress('')
    review(false)
    remember([])
    connectedAt(0)
    const call = new LiveLink(
      {
        state(nextPhase) {
          setPhase(nextPhase)
          if (nextPhase === 'connected') {
            introduced = true
            identify(currentAgent(latest.current.agents))
            connectedAt(Date.now())
          }
        },
        ended(reason) {
          if (current.current !== call) return
          current.current = undefined
          identify(undefined)
          setPhase(undefined)
          warn(reason)
          review(false)
          setProgress('')
          if (!latest.current.visible) latest.current.close()
          else if (latest.current.folded) latest.current.fold(false)
        },
        issue: warn,
        progress: setProgress,
        activity(log) {
          draw(log ? { log } : undefined)
          if (log?.waiting.size && latest.current.folded) latest.current.fold(false)
        },
        caption(part) {
          remember((arr) => [...arr.slice(-719), part])
        },
      },
      native,
    )
    current.current = call
    void call.start(silent)
  }

  function hangup() {
    current.current?.stop()
    current.current = undefined
    close()
  }

  function mic() {
    if (active) {
      link?.mute(!muted)
      mute(!muted)
    }
  }

  function speaker() {
    subtitlesOnly = !silent
    link?.silence(subtitlesOnly)
    silence(subtitlesOnly)
  }

  useLayoutEffect(() => {
    const command = props.micCommand
    if (!command || link?.id !== command.id || !active) return
    link.mute(command.muted)
    mute(command.muted)
  }, [props.micCommand])

  useLayoutEffect(() => {
    if (!visible) return
    const el = sheet.current!
    if (folded) el.show()
    else el.showModal()
    if (!folded) el.focus({ preventScroll: true })
    return () => el.close()
  }, [folded, visible])

  useLayoutEffect(() => {
    const dialog = sheet.current
    if (dialog?.open && !folded && !dialog.contains(document.activeElement))
      dialog.focus({ preventScroll: true })
  }, [active, choosing, folded, ledger, request?.key])

  useLayoutEffect(() => {
    if (introduced && activeRealtime && profile?.path) begin()
    const leave = () => {
      current.current?.stop()
      latest.current.close()
    }
    window.addEventListener('pagehide', leave)
    return () => {
      window.removeEventListener('pagehide', leave)
      current.current?.stop()
      current.current = undefined
    }
  }, [])

  useLayoutEffect(() => {
    if (!active || !parts.length) return
    showWords(true)
    const timer = window.setTimeout(() => showWords(false), 16000)
    return () => clearTimeout(timer)
  }, [parts, active])

  useLayoutEffect(() => {
    if (!issue || !active) return
    const timer = setTimeout(() => warn(''), 5800)
    return () => clearTimeout(timer)
  }, [issue, active])

  useLayoutEffect(() => {
    const el = scrollback.current
    if (!el) following.current = true
    else if (following.current) el.scrollTop = el.scrollHeight
  }, [parts, ledger, folded, visible])

  const mine = transcript.findLast((row) => row.speaker === 'me')
  const theirs = transcript.findLast((row) => row.speaker === 'assistant')
  const input = recent ? mine?.text : undefined
  const output = !recent || (mine && theirs && mine.start > theirs.end) ? undefined : theirs?.text

  const micButton = (
    <button
      class="voiceTool"
      title={muted ? '打开麦克风  M' : '静音麦克风  M'}
      aria-label={muted ? '打开麦克风' : '静音麦克风'}
      aria-pressed={muted}
      onClick={mic}
    >
      {muted ? <MicOff size={20} /> : <Microphone size={20} />}
    </button>
  )

  const endButton = (
    <button class="voiceTool endCall" title="挂断  Esc" aria-label="挂断" onClick={hangup}>
      <EndCall size={22} />
    </button>
  )

  const mode = active
    ? muted
      ? '麦克风已静音'
      : progress || '通话中'
    : phase === 'dialing'
      ? '正在接通'
      : phase === 'permission'
        ? '准备麦克风'
        : activeRealtime?.name ?? '未配置语音'

  const scene = ledger || task ? 'reading' : active ? 'hearing' : 'quiet'
  const operations = task && <ActivityTrail log={task.log} notify={warn} />

  return (
    <dialog
      ref={sheet}
      aria-label="同频实时通话"
      tabIndex={-1}
      class={`voiceSheet ${folded ? 'onPage' : scene}`}
      onCancel={(e) => {
        e.preventDefault()
        if (choosing) choose(false)
        else hangup()
      }}
      onClickCapture={(e) => {
        if (e.isTrusted) link?.activity()
      }}
      onKeyDown={(e) => {
        if (e.isComposing || e.repeat) return
        if (e.key === 'Escape' && choosing) {
          e.preventDefault()
          choose(false)
          sheet.current?.focus({ preventScroll: true })
        } else if (
          active &&
          !e.metaKey &&
          !e.altKey &&
          !e.ctrlKey &&
          e.key.toLowerCase() === 'm' &&
          !(
            e.target instanceof Element &&
            e.target.closest('input,textarea,select,[contenteditable]')
          )
        ) {
          e.preventDefault()
          mic()
        }
      }}
    >
      {folded ? (
        <div class="voiceBar">
          {micButton}
          <button class="returnCall" onClick={() => fold(false)} title="展开通话">
            <Pulse size={18} />
            <span>{issue || progress || (muted ? '麦克风已静音' : output || '同频通话中')}</span>
            <Expand size={14} />
          </button>
          {endButton}
        </div>
      ) : (
        <>
          <header class="voiceHead">
            <div>
              {choosing ? (
                <button
                  class="glyph"
                  aria-label="返回通话"
                  title="返回通话  Esc"
                  onClick={() => choose(false)}
                >
                  <ArrowLeft size={18} />
                </button>
              ) : (
                <>
                  <Signature online={!!activeRealtime && !!profile?.path} />
                  <b>同频</b>
                </>
              )}
              <AgentButton
                profile={choosing ? selected : profile}
                busy={!!progress}
                disabled={!!phase && !active}
                open={choosing}
                toggle={() => choose(!choosing)}
              />
              {active && visible && <Elapsed since={at} />}
            </div>
            <div>
              {!phase && (
                <button
                  class="glyph"
                  aria-pressed={silent}
                  title={silent ? '恢复语音播放' : '只看字幕 · 本次打开期间沿用'}
                  aria-label={silent ? '恢复语音播放' : '只看字幕'}
                  onClick={speaker}
                >
                  {silent ? <Mute size={17} /> : <Volume size={17} />}
                </button>
              )}
              {active && (
                <button
                  class="glyph"
                  aria-label="收起通话"
                  title="收进菜单栏 · 语音继续"
                  onClick={() => native('hide')}
                >
                  <Stow size={17} />
                </button>
              )}
              {canFold && (
                <button
                  class="glyph"
                  title="边看边说"
                  aria-label="边看边说"
                  onClick={() => {
                    review(false)
                    fold(true)
                  }}
                >
                  <Collapse size={16} />
                </button>
              )}
              <button
                class="glyph"
                title={pinned ? '取消固定' : '固定在桌面'}
                aria-label="固定在桌面"
                aria-pressed={pinned}
                onClick={() => native('pin')}
              >
                {pinned ? <Unpin size={16} /> : <Pin size={16} />}
              </button>
              {!phase && !choosing && (
                <button class="glyph" title="返回对话" aria-label="返回对话" onClick={hangup}>
                  <X size={17} />
                </button>
              )}
            </div>
          </header>

          {choosing && props.agents && (
            <AgentPicker
              agents={props.agents}
              changed={props.settingsChanged}
              close={() => choose(false)}
              inCall={active ? profile : undefined}
            />
          )}

          <div class="callStage" hidden={choosing}>
            {visible && !choosing && !request && (
              <div class="voiceSky">
                <Resonance
                  lowPower={lowPower}
                  busy={!!progress || phase === 'dialing'}
                  link={active ? link : undefined}
                />
              </div>
            )}

            {active && (
              <div class="voiceStatus">
                <span class={muted ? 'amber' : undefined}>
                  {activeRealtime?.name ?? '实时语音'}
                </span>
                <button
                  aria-label="字幕与过程"
                  title="字幕与过程 · 挂断后清除"
                  aria-pressed={ledger}
                  onClick={() => review(!ledger)}
                >
                  <span>{ledger ? '回到通话' : request ? '等你确认' : mode}</span>
                  {ledger ? <Check size={13} /> : <Clock size={13} />}
                </button>
              </div>
            )}

            {active && issue && (
              <div class="voiceWarn" role="status">
                {issue}
              </div>
            )}

            {ledger && (
              <div
                class="voiceBody scroll callHistory"
                ref={scrollback}
                onScroll={({ currentTarget: el }) => {
                  following.current = el.scrollHeight - el.scrollTop - el.clientHeight < 24
                }}
              >
                {!parts.length && <p>说话后，字幕与 Agent 执行过程会出现在这里。</p>}
                {transcript.map((row, i) =>
                  row.speaker === 'agent' ? (
                    <OriginalAnswer
                      key={i}
                      row={row}
                      agent={shortName(profile)}
                      log={row.turn ? link?.trails.get(row.turn) : undefined}
                      notify={warn}
                    />
                  ) : (
                    <section key={i} class={row.speaker}>
                      <small>
                        {row.speaker === 'me'
                          ? '你'
                          : row.speaker === 'report'
                            ? '状态'
                            : activeRealtime?.name ?? '语音助手'}
                        <time>{duration(row.start)}</time>
                      </small>
                      <p>{row.text}</p>
                    </section>
                  ),
                )}
                {operations}
              </div>
            )}

            <div class="voiceBody scroll" hidden={ledger}>
              {active ? (
                <>
                  {!ledger && operations}
                  <button class="spoken" title="查看本次通话字幕与过程" onClick={() => review(true)}>
                    {input || output ? (
                      <>
                        {input && (
                          <span class="myWords">
                            <span>{input}</span>
                          </span>
                        )}
                        {output && (
                          <span class="theirWords">
                            <span>{output}</span>
                          </span>
                        )}
                      </>
                    ) : (
                      <span class="voiceTip">
                        {muted
                          ? '麦克风已静音'
                          : parts.length
                            ? '查看字幕与过程'
                            : '直接开口，Jarvis 在听'}
                      </span>
                    )}
                  </button>
                </>
              ) : !activeRealtime ? (
                <div class="waitVoice">
                  <h2>配置实时语音服务</h2>
                  <p>
                    支持 OpenAI GPT Live 1.2、OpenRouter（Qwen3.8 Omni / GPT / Gemini）、阿里云百炼及自定义兼容服务。
                  </p>
                  <button
                    class="primary"
                    onClick={() => {
                      close()
                      props.openVoiceSettings()
                    }}
                  >
                    <Sliders size={14} />
                    前往配置语音模型
                  </button>
                </div>
              ) : (
                <div class="waitVoice">
                  <h2>{phase ? mode : issue ? (at ? '通话已结束' : '未能接通') : '同频'}</h2>
                  <p role="status">
                    {issue ||
                      (phase
                        ? `${activeRealtime.name} · 等接通后再说话`
                        : '随时开口，让 Jarvis 边聊边替你做事。')}
                  </p>
                  {!phase && (
                    <button
                      class="voiceProfilePill"
                      onClick={() => {
                        close()
                        props.openVoiceSettings()
                      }}
                      title="切换或编辑实时语音服务"
                    >
                      <span>{activeRealtime.name}</span>
                      <span class="dim">· {activeRealtime.model}</span>
                      <Sliders size={12} />
                    </button>
                  )}
                </div>
              )}
            </div>

            {request && (
              <div class="voiceGate">
                <AgentQuestion key={request.key} request={request} count={task!.log.waiting.size} />
              </div>
            )}
          </div>

          <footer class="voiceControls" hidden={choosing && !active}>
            {active ? (
              <div class="voiceKeys">
                {micButton}
                <button
                  class="voiceTool"
                  aria-label={silent ? '播放声音' : '关闭播放声音'}
                  title={silent ? '播放声音' : '只看字幕 · 本次打开期间沿用'}
                  aria-pressed={silent}
                  onClick={speaker}
                >
                  {silent ? <Mute size={20} /> : <Volume size={20} />}
                </button>
                {endButton}
              </div>
            ) : activeRealtime ? (
              <>
                <button
                  class={`pickup ${phase ? 'cancel' : ''}`}
                  disabled={!phase && !profile?.path}
                  onClick={phase ? hangup : begin}
                >
                  {phase ? <EndCall size={19} /> : <Pulse size={22} />}
                  {phase
                    ? '取消'
                    : issue
                      ? '重新接通'
                      : silent
                        ? '开始通话 · 只看字幕'
                        : '开始通话'}
                </button>
                <small>
                  {phase ? (
                    '接通后可收进菜单栏，语音继续'
                  ) : (
                    '收起窗口后通话依然在线，随时插话、改口或交办新事。'
                  )}
                </small>
              </>
            ) : (
              <small>配好实时语音后，随时按 ⌃⌥V 直接和 Jarvis 开口聊。</small>
            )}
          </footer>
        </>
      )}
    </dialog>
  )
}
