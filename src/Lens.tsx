import { useLayoutEffect, useRef, useState } from 'preact/hooks'
import {
  ArrowLeft,
  ArrowUp,
  ArrowUpRight,
  ChevronDown,
  Clock,
  Layers,
  Pin,
  Plus,
  Restore,
  Signature,
  Sliders,
  Stop,
  Stow,
  Unpin,
} from './LineMarks'
import { Mind, type Answer, type PartialAnswer } from './mind'
import { AgentButton, AgentPicker, currentAgent } from './AgentPicker'
import { ActivityTrail, AgentQuestion } from './ActivityTrail'
import { AgentText } from './AgentText'
import { Onboarding } from './Onboarding'
import { VoiceKey } from './live/Live'
import { mindIO, native } from './bridge'
import { ActivityLog, formatTime, messageLimit, type Agents } from './types'

interface Turn {
  id: number
  question: string
  additions?: string[]
  progress?: string
  preview?: string
  log?: ActivityLog
  answer?: Answer
}

interface Room {
  id: number
  owner: string
  turns: Turn[]
  draft: string
  mind?: Mind
  position?: number
  at: number
}

interface Props {
  visible: boolean
  pinned: boolean
  agents?: Agents
  voiceReady: boolean
  updateReady: boolean
  settingsChanged: (value: Agents) => void
  openVoice: () => void
  openSettings: (tab?: 'voice' | 'agent' | 'pacing' | 'general') => void
  notify: (msg: string) => void
}

const defaultPrompts = [
  '帮我整理桌面最近的截图，按日期归档',
  '打开浏览器看看今天有什么值得关注的新闻',
  '查一下当前目录最近的改动并总结重点',
]

export function Lens(props: Props) {
  const { agents } = props
  const profile = currentAgent(agents)
  const [rooms, arrange] = useState<Room[]>([])
  const serial = useRef(0)
  const owner = JSON.stringify([
    profile?.id,
    profile?.model,
    profile?.effort,
    profile?.permissionMode,
    agents?.workspace,
  ])

  const current = rooms[0]

  function selectRoom(room?: Room, draft = '') {
    if (!profile) return
    const selected: Room = room ?? {
      id: ++serial.current,
      owner,
      turns: [],
      draft,
      at: Date.now(),
    }
    const next = [selected, ...rooms.filter((r) => r !== selected && (r.turns.length || r.draft))]
    if (next.length > 10) next.pop()?.mind?.dispose()
    arrange(next)
  }

  useLayoutEffect(() => {
    if (!profile) return
    if (!current || current.owner !== owner) {
      const preservedDraft = current && current.owner !== owner ? current.draft : ''
      selectRoom(undefined, preservedDraft)
    }
  }, [owner, !!profile])

  const store = useRef(rooms)
  store.current = rooms
  useLayoutEffect(
    () => () => {
      for (const r of store.current) r.mind?.dispose()
    },
    [],
  )

  if (!agents) {
    return (
      <section class="lens">
        <div class="chatBar between">
          <div class="row">
            <Signature online={false} />
            <b style="font-size: 14px; font-weight: 560">Jarvis</b>
          </div>
        </div>
        <div class="welcomeHero" style="margin: auto">
          <p>正在唤醒 Jarvis…</p>
        </div>
      </section>
    )
  }

  // First-run onboarding when zero local Coding Agents are detected.
  if (agents.installedCount === 0) {
    return (
      <section class="lens">
        <div class="chatBar between">
          <div class="row">
            <Signature online={false} />
            <b style="font-size: 14px; font-weight: 560">Jarvis</b>
          </div>
          <div class="row">
            <button
              class={`glyph ${props.updateReady ? 'updateDot' : ''}`}
              title="设置与模型"
              aria-label="设置与模型"
              onClick={() => props.openSettings('agent')}
            >
              <Sliders size={16} />
            </button>
            <button
              class="glyph"
              title={props.pinned ? '取消固定' : '固定在桌面'}
              aria-label="固定在桌面"
              aria-pressed={props.pinned}
              onClick={() => native('pin')}
            >
              {props.pinned ? <Unpin size={15} /> : <Pin size={15} />}
            </button>
          </div>
        </div>
        <Onboarding
          agents={agents}
          onUpdated={props.settingsChanged}
          onOpenSettings={() => props.openSettings('agent')}
          notify={props.notify}
        />
      </section>
    )
  }

  if (!current || current.owner !== owner) return null

  return (
    <Dialogue
      {...props}
      agents={agents}
      room={current}
      key={current.id}
      chooseRoom={(room) => selectRoom(room)}
      history={rooms.filter((r) => r.owner === owner && r !== current)}
    />
  )
}

function Dialogue({
  visible,
  pinned,
  agents,
  voiceReady,
  updateReady,
  settingsChanged,
  openVoice,
  openSettings,
  notify,
  room,
  chooseRoom,
  history,
}: Props & {
  agents: Agents
  room: Room
  chooseRoom: (room?: Room) => void
  history: Room[]
}) {
  const [turns, setTurns] = useState(room.turns)
  const [text, write] = useState(room.draft)
  const [busy, wait] = useState(false)
  const [choosing, choose] = useState(false)
  const [shelves, browse] = useState(false)
  const [actualModel, identify] = useState(turns.at(-1)?.answer?.model ?? '')
  const [above, showLatest] = useState(false)

  const area = useRef<HTMLTextAreaElement>(null)
  const scroll = useRef<HTMLDivElement>(null)
  const locked = useRef(false)
  const activeTurn = useRef<Turn>()
  const following = useRef(room.position === undefined)
  const mounted = useRef(true)

  const profile = currentAgent(agents)
  const reading = !choosing && !shelves
  const focusInput = () => area.current?.focus({ preventScroll: true })

  useLayoutEffect(() => {
    room.turns = turns
    room.draft = text
  }, [turns, text])

  useLayoutEffect(() => {
    void native('agentFocus', { reading: reading && visible }).catch(() => {})
  }, [reading, visible])

  useLayoutEffect(
    () => () => {
      mounted.current = false
      room.mind?.cancel()
      const last = room.turns.at(-1)
      if (last?.progress) {
        last.log?.finish(true)
        room.turns[room.turns.length - 1] = {
          id: last.id,
          question: last.question,
          additions: last.additions,
          log: last.log,
          answer: { text: '已停止', interrupted: true },
        }
      }
    },
    [],
  )

  function newest() {
    following.current = true
    room.position = undefined
    showLatest(false)
    const v = scroll.current
    if (v) v.scrollTop = v.scrollHeight
  }

  useLayoutEffect(() => {
    if (!visible) return
    function keys(e: KeyboardEvent) {
      if (
        e.isComposing ||
        e.keyCode === 229 ||
        (e.target instanceof Element && e.target.closest('dialog[open]'))
      )
        return
      if (e.metaKey && e.key.toLowerCase() === 'n' && !busy && !choosing) chooseRoom()
      else if (e.key === 'Escape' && (choosing || shelves)) {
        choose(false)
        browse(false)
      } else if (busy && (e.key === 'Escape' || (e.metaKey && e.key === '.'))) {
        room.mind?.cancel()
      } else return
      e.preventDefault()
      e.stopImmediatePropagation()
    }
    window.addEventListener('keydown', keys, true)
    return () => window.removeEventListener('keydown', keys, true)
  }, [visible, choosing, shelves, busy])

  const submit = async (q: string) => {
    const input = q.trim()
    if (!input || !profile?.path || !reading) return

    if (locked.current) {
      const sent = activeTurn.current
      if (!sent || !room.mind) return
      write('')
      newest()
      if (await room.mind.follow(input)) {
        const additions = (sent.additions ??= [])
        additions.push(input)
        if (mounted.current)
          setTurns((all) => all.map((t) => (t.id === sent.id ? { ...t, additions } : t)))
        return
      }
      if (mounted.current) {
        write((draft) => (draft ? input + '\n' + draft : input))
        notify('这句没能送达，已保留在输入框')
      } else {
        room.draft = room.draft ? input + '\n' + room.draft : input
      }
      return
    }

    if (q === area.current?.value) write('')
    locked.current = true
    wait(true)
    newest()
    focusInput()
    room.at = Date.now()
    const log = new ActivityLog()
    const sent: Turn = {
      id: (turns.at(-1)?.id ?? 0) + 1,
      question: input,
      progress: '正在准备',
      log,
    }
    activeTurn.current = sent
    const list = turns.slice(-23)
    let nextFrame: number | undefined
    const draw = () => {
      if (mounted.current) setTurns([...list, { ...sent }])
    }
    draw()

    function show(part: PartialAnswer) {
      if (!mounted.current) return
      if (part.model) identify(part.model)
      if (part.text !== undefined) sent.preview = part.text
      if (part.request || part.resolved || part.activity) log.receive(part)
      if (part.request || part.resolved) {
        draw()
      } else if (nextFrame === undefined) {
        nextFrame = requestAnimationFrame(() => {
          nextFrame = undefined
          draw()
        })
      }
    }

    room.mind ??= new Mind(mindIO(profile.id))
    try {
      const answer = await room.mind.ask(
        input,
        (progress) => {
          sent.progress = progress
          draw()
        },
        show,
      )
      if (!mounted.current) return
      log.finish(!!answer.interrupted)
      if (answer.model) identify(answer.model)
      setTurns([
        ...list,
        {
          id: sent.id,
          question: sent.question,
          additions: sent.additions,
          answer,
          log,
        },
      ])
    } finally {
      if (nextFrame !== undefined) cancelAnimationFrame(nextFrame)
      locked.current = false
      activeTurn.current = undefined
      if (mounted.current) wait(false)
    }
  }

  const latest = turns.at(-1)
  const request = latest?.log?.waiting.values().next().value

  useLayoutEffect(() => {
    if (reading && visible && !request) focusInput()
  }, [reading, visible, request])

  useLayoutEffect(() => {
    const input = area.current
    if (!input) return
    input.style.height = '0px'
    input.style.height = Math.min(110, input.scrollHeight) + 'px'
  }, [text, reading, request])

  useLayoutEffect(() => {
    const view = scroll.current
    if (!reading || !view) return
    if (room.position !== undefined) view.scrollTop = room.position
    else if (turns.length) newest()
  }, [reading])

  useLayoutEffect(() => {
    const view = scroll.current
    if (!view || !turns.length || !following.current) return
    const block = view.lastElementChild
    if (!block) return
    const y =
      block.getBoundingClientRect().top - view.getBoundingClientRect().top + view.scrollTop - 12
    view.scrollTop = Math.min(Math.max(0, y), view.scrollHeight - view.clientHeight)
  }, [turns])

  const folderLabel = agents.customWorkspace
    ? agents.workspace.split('/').filter(Boolean).at(-1) ?? agents.workspace
    : '~/.jarvis/workspace'

  return (
    <section class="lens" aria-label="对话">
      <div class="chatBar between">
        <div class="row">
          {choosing || shelves ? (
            <button
              class="glyph"
              aria-label="返回对话"
              title="返回  Esc"
              onClick={() => {
                choose(false)
                browse(false)
              }}
            >
              <ArrowLeft size={18} />
            </button>
          ) : (
            <Signature online={!!profile?.path} />
          )}
          <AgentButton
            profile={profile}
            model={actualModel}
            busy={busy}
            open={choosing}
            toggle={() => {
              if (!busy) {
                browse(false)
                choose((v) => !v)
              }
            }}
          />
        </div>
        <div class="row">
          <button
            class="glyph"
            title="收进菜单栏，保留对话"
            aria-label="收起窗口"
            onClick={() => native('hide')}
          >
            <Stow size={16} />
          </button>
          <button
            class="glyph"
            aria-label="最近对话"
            title="最近对话"
            aria-pressed={shelves}
            disabled={busy || choosing}
            onClick={() => browse((v) => !v)}
          >
            <Clock size={16} />
          </button>
          <button
            class="glyph"
            aria-label="新对话"
            title="新对话  ⌘N"
            disabled={busy || choosing}
            onClick={() => {
              if (turns.length || text) chooseRoom()
              else {
                browse(false)
                focusInput()
              }
            }}
          >
            <Plus size={17} />
          </button>
          <button
            class={`glyph ${updateReady ? 'updateDot' : ''}`}
            aria-label="设置与服务"
            title="设置与服务"
            onClick={() => openSettings(updateReady ? 'general' : !voiceReady ? 'voice' : 'agent')}
          >
            <Sliders size={15} />
          </button>
          <button
            class="glyph"
            title={pinned ? '取消固定' : '固定在桌面'}
            aria-label="固定在桌面"
            aria-pressed={pinned}
            onClick={() => native('pin')}
          >
            {pinned ? <Unpin size={15} /> : <Pin size={15} />}
          </button>
        </div>
      </div>

      {choosing ? (
        <AgentPicker
          agents={agents}
          changed={settingsChanged}
          close={() => choose(false)}
          openSettings={() => {
            choose(false)
            openSettings('agent')
          }}
        />
      ) : shelves ? (
        <div class="roomShelf scroll">
          <h3>最近对话</h3>
          {[room, ...history]
            .filter((r) => r.turns.length || r.draft)
            .map((r) => (
              <button
                key={r.id}
                aria-current={r === room ? 'true' : undefined}
                onClick={() => {
                  browse(false)
                  if (r !== room) chooseRoom(r)
                }}
              >
                <span>{r.turns.find((t) => t.question)?.question || r.draft || '新对话'}</span>
                <small>
                  {formatTime(r.at)} ·{' '}
                  {r === room ? '当前' : r.draft ? '有草稿' : `${r.turns.length} 轮`}
                </small>
              </button>
            ))}
          <small>
            {!history.length && !turns.length && !text ? '还没有对话。' : '切换对话会保留草稿。'}
            这里最多保留十段，退出后清空列表。工作目录文件与各 Agent 自身历史不受影响。
          </small>
        </div>
      ) : (
        <>
          <div class="scopeRow">
            <button
              class="scope"
              title={`在 Finder 中打开工作目录：${agents.workspace}`}
              onClick={() => native('agentReveal').catch((e) => notify(e.message))}
            >
              <Layers size={13} />
              <b>{folderLabel}</b>
              <span>在 Finder 打开</span>
            </button>
            {above && !!turns.length && (
              <button class="toLatest" onClick={newest}>
                最新
                <ChevronDown size={13} />
              </button>
            )}
          </div>

          <div class="transcript">
            <div
              ref={scroll}
              class="dialog scroll"
              role="log"
              aria-label="对话记录"
              onScroll={({ currentTarget: v }) => {
                const up = v.scrollHeight - v.scrollTop - v.clientHeight > 30
                following.current = !up
                room.position = up ? v.scrollTop : undefined
                showLatest(up)
              }}
            >
              {!turns.length && (
                <div class="composerContext">
                  <div class="welcomeHero">
                    <h2>有什么要我帮忙的？</h2>
                    <p>
                      直接打字，或点右下角声纹开启「同频」，像聊天一样让 Jarvis 帮你做事。
                    </p>
                  </div>
                  {!voiceReady && (
                    <div class="profileCard active">
                      <div class="between">
                        <b>还差一步：配置实时语音</b>
                        <span class="badge warn">必填</span>
                      </div>
                      <small>
                        接好实时语音后，按 ⌃⌥V 就能随时开口让 Jarvis 帮你操作电脑。
                      </small>
                      <button class="primary" onClick={() => openSettings('voice')}>
                        <Sliders size={13} />
                        配置语音服务
                      </button>
                    </div>
                  )}
                  <div class="suggestions">
                    {defaultPrompts.map((q) => (
                      <button key={q} disabled={!profile?.path} onClick={() => void submit(q)}>
                        {q}
                        <ArrowUpRight size={14} />
                      </button>
                    ))}
                  </div>
                  {!profile?.path && (
                    <div class="profileCard">
                      <small class="amber">
                        上次选择的 {profile?.title ?? 'Agent'} 当前未检测到，可点上方按钮切换其他已安装的 Agent 或指定路径。
                      </small>
                      <button class="chip" onClick={() => choose(true)}>
                        选择可用 Agent
                      </button>
                    </div>
                  )}
                </div>
              )}

              {turns.map((turn) => (
                <div class="exchange" key={turn.id}>
                  <div class="said">{turn.question}</div>
                  {turn.additions?.map((line, idx) => (
                    <div class="said" key={idx}>
                      {line}
                    </div>
                  ))}
                  {turn.log && <ActivityTrail log={turn.log} notify={notify} />}
                  {turn.progress &&
                    (turn.preview ? (
                      <p class="response inFlight">{turn.preview}</p>
                    ) : (
                      !turn.log?.rows.size && (
                        <div class="thinking" role="status">
                          {turn.progress}…
                        </div>
                      )
                    ))}
                  {turn.answer && (
                    <>
                      {turn.answer.recovered && <small class="returnAgent">已接回上次对话</small>}
                      {turn.answer.text && <AgentText text={turn.answer.text} notify={notify} />}
                      {turn.answer.interrupted &&
                        !turn.additions?.length &&
                        turn === latest && (
                          <button
                            class="chip"
                            disabled={busy}
                            onClick={() => void submit(turn.question)}
                          >
                            <Restore size={12} />
                            重新发送
                          </button>
                        )}
                    </>
                  )}
                </div>
              ))}
            </div>
          </div>

          {request && (
            <AgentQuestion
              key={request.key}
              request={request}
              count={latest!.log!.waiting.size}
              stop={() => room.mind?.cancel()}
            />
          )}

          <div class="typing">
            <textarea
              rows={1}
              ref={area}
              aria-label="输入消息"
              autoCapitalize="off"
              autoCorrect="off"
              spellcheck={false}
              placeholder={
                busy
                  ? '补充、改口，或再问一件事…'
                  : !profile?.path
                    ? '点上方选择本机 Agent'
                    : turns.length
                      ? '继续聊…'
                      : '和 Jarvis 说点什么…'
              }
              value={text}
              maxLength={messageLimit}
              onInput={(e) => write(e.currentTarget.value)}
              onKeyDown={(e) => {
                if (
                  e.key !== 'Enter' ||
                  e.isComposing ||
                  e.keyCode === 229 ||
                  e.shiftKey ||
                  e.altKey
                )
                  return
                if (e.repeat) {
                  e.preventDefault()
                  return
                }
                if (!profile?.path) return
                e.preventDefault()
                void submit(e.currentTarget.value)
              }}
            />
            {!busy && <VoiceKey open={openVoice} />}
            {busy && (
              <button
                class="stopAgent"
                title="停止  ⌘."
                aria-label="停止回答"
                onClick={() => {
                  room.mind?.cancel()
                  focusInput()
                }}
              >
                <Stop size={12} fill="currentColor" />
              </button>
            )}
            <button
              class="primary"
              title="发送  ↩ · ⇧↩ 换行"
              aria-label="发送"
              disabled={!text.trim() || !profile?.path}
              onClick={() => void submit(text)}
            >
              <ArrowUp size={17} />
            </button>
          </div>
        </>
      )}
    </section>
  )
}
