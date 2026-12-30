import { useEffect, useRef, useState } from 'preact/hooks'
import {
  ArrowUpRight,
  Check,
  ChevronDown,
  Globe,
  Layers,
  Monitor,
  ScanLine,
  Shield,
  Spark,
  Stop,
  Wrench,
} from './LineMarks'
import { native } from './bridge'
import type { Activity, ActivityLog, Dict, PromptField, Request } from './types'
import './activity.css'

const kinds = {
  command: [Monitor, '命令'],
  file: [Layers, '改动'],
  read: [ScanLine, '读取'],
  tool: [Wrench, '工具'],
  search: [Globe, '查找'],
  comment: [Spark, '进展'],
  permission: [Shield, '确认'],
  plan: [Layers, '计划'],
} as const

const states = {
  done: '完成',
  denied: '未允许',
  cancelled: '已停止',
  allowed: '已同意',
  failed: '失败',
  unknown: '无结果',
}

function elapsed(ms: number) {
  if (ms < 1) return '<1 ms'
  if (ms < 1000) return Math.round(ms) + ' ms'
  if (ms < 60000) return (ms / 1000).toFixed(1) + ' 秒'
  return `${Math.floor(ms / 60000)} 分 ${Math.floor(ms / 1000) % 60} 秒`
}

function Timer({ start }: { start: number }) {
  const [now, tick] = useState(performance.now())
  useEffect(() => {
    const timer = setInterval(() => tick(performance.now()), 1000)
    return () => clearInterval(timer)
  }, [])
  return <time>{Math.floor((now - start) / 1000)} 秒</time>
}

function clean(text: string) {
  return text
    .replace(/\x1b\[[0-9;?]*[A-Za-z]/g, '')
    .replace(
      /[\u0000-\u0008\u000b-\u001f\u007f\u202a-\u202e\u2066-\u2069]/g,
      (ch) => `\\u${ch.charCodeAt(0).toString(16).padStart(4, '0')}`,
    )
}

function Operation({
  row,
  notify,
  inspect,
}: {
  row: Activity & { start: number }
  notify: (s: string) => void
  inspect: () => void
}) {
  const [expanded, expand] = useState(false)
  const kind = row.kind && row.kind in kinds ? row.kind : 'tool'
  const { title, input, output, file, state, note, duration } = row
  const [Icon, label] = kinds[kind]
  const brief = (kind === 'comment' ? output || title : title || note) ?? label
  const text = clean(kind === 'comment' ? brief.replace(/`([^`\n]+)`/g, '$1') : brief)
  const entry =
    kind === 'command'
      ? text
          .replace(/^\/(?:usr\/)?bin\/(?:ba|z)?sh -l?c /, '')
          .replace(/^'([^']*)'$/, '$1')
          .replaceAll('\n', ' ↵ ')
      : text
  return (
    <div class={`activityItem ${kind}`} data-state={state ?? 'working'}>
      <button
        class="activityLine"
        aria-expanded={expanded}
        onClick={() => {
          inspect()
          expand(!expanded)
        }}
      >
        <i>
          <Icon size={13} />
        </i>
        <span title={text}>{entry}</span>
        {!state && kind !== 'permission' ? (
          <Timer start={row.start} />
        ) : (
          <small>
            {state
              ? state === 'done' && duration != null
                ? elapsed(duration)
                : states[state]
              : '等你确认'}
          </small>
        )}
        <ChevronDown size={11} />
      </button>
      {expanded && (
        <div class="activityBody">
          <div class="between">
            <small>
              {label} · {state ? states[state] : '进行中'}
            </small>
            {file && (
              <button onClick={() => native('agentReveal', { file }).catch((e) => notify(e.message))}>
                在 Finder 中查看 <ArrowUpRight size={11} />
              </button>
            )}
          </div>
          {input && <pre>{clean(input)}</pre>}
          {output && <pre>{clean(output)}</pre>}
          {note && note !== output && <small>{clean(note)}</small>}
        </div>
      )}
    </div>
  )
}

export function ActivityTrail({ log, notify }: { log: ActivityLog; notify: (s: string) => void }) {
  const [expanded, expand] = useState<boolean>()
  const all = Array.from(log.rows.values())
  if (!all.length) return null
  const live = log.duration === undefined
  const calls = all.filter((r) => r.kind !== 'comment' && r.kind !== 'permission' && r.kind !== 'plan')
  const trouble = calls.filter(
    (r) => r.state === 'failed' || r.state === 'denied' || r.state === 'unknown',
  )
  const running = all.findLast((r) => !r.state)
  const compact = live && expanded === undefined
  const recent = compact ? all.filter((r) => r.kind !== 'permission' || r.state) : all
  const visible = expanded ? all : compact ? recent.slice(-3) : []
  const label = !live ? '处理过程' : log.waiting.size ? '等待确认' : running ? '正在处理' : '整理回答'
  const output = running?.kind === 'command' && running.output?.trimEnd().split('\n').at(-1)
  return (
    <section class="activityTrail" aria-label="处理过程" data-live={live}>
      <button
        class="activityHead"
        aria-expanded={!!visible.length}
        title={expanded ? '收起处理过程' : '查看全部过程'}
        onClick={() => expand(!expanded && (!compact || recent.length > 3))}
      >
        <span class="threadStar">
          <Spark size={14} />
        </span>
        <span>
          {label}
          {calls.length ? ` · ${calls.length} 次调用` : ''}
        </span>
        {!!trouble.length && <small class="amber">{trouble.length} 项未完成</small>}
        <span class="threadPath" aria-hidden="true">
          {all.slice(-12).map((r) => (
            <i key={r.id} data-state={r.state ?? 'working'} />
          ))}
        </span>
        {log.duration !== undefined && <time>{elapsed(log.duration)}</time>}
        <ChevronDown size={12} />
      </button>
      {!!visible.length && (
        <div class="activitySteps">
          {log.omitted > 0 && expanded && (
            <small>前 {log.omitted} 条已收起，仅保留最近 120 条</small>
          )}
          {visible.length < recent.length && (
            <button class="faintSteps" onClick={() => expand(true)}>
              展开前 {recent.length - visible.length} 步
            </button>
          )}
          {visible.map((row) => (
            <Operation key={row.id} row={row} inspect={() => expand(true)} notify={notify} />
          ))}
          {(running?.note || output) && (
            <small class="activeNote">{clean(running?.note || output || '')}</small>
          )}
        </div>
      )}
    </section>
  )
}

function AnswerField({ field, index }: { field: PromptField; index: number }) {
  const { label, options, spec, required, other, secret } = field
  const type = spec?.type
  const multiple = field.multiple || type === 'array'
  const choices = multiple && spec ? spec.items : spec
  const items: { text: string; value: string; description?: string }[] =
    options?.map((o) => ({ text: o.label, value: o.label, description: o.description })) ??
    choices?.enum?.map((v: string, i: number) => ({ text: choices.enumNames?.[i] ?? v, value: v })) ??
    (choices?.oneOf ?? choices?.anyOf)?.map((v: Dict) => ({
      text: v.title ?? v.const,
      value: v.const,
    })) ??
    []
  const name = 'field' + index
  const [custom, write] = useState(false)
  return (
    <fieldset>
      <legend>{label}</legend>
      {spec?.description && <small>{spec.description}</small>}
      {type === 'boolean' ? (
        <select name={name} required={required}>
          <option value="">选择</option>
          <option value="true">是</option>
          <option value="false">否</option>
        </select>
      ) : items.length ? (
        <>
          {items.map((o) => (
            <label class="requestOption">
              <input
                type={multiple ? 'checkbox' : 'radio'}
                name={name}
                value={o.value}
                onChange={() => {
                  if (!multiple) write(false)
                }}
              />
              <span>
                {o.text}
                {o.description && <small>{o.description}</small>}
              </span>
            </label>
          ))}
          {other && (
            <label class="requestOption">
              <input
                type={multiple ? 'checkbox' : 'radio'}
                name={name}
                value=""
                onChange={(e) => write(e.currentTarget.checked)}
              />
              其他
            </label>
          )}
          {custom && (
            <input
              aria-label="其他回答"
              type={secret ? 'password' : 'text'}
              name={name + 'custom'}
              autoComplete="off"
              required
            />
          )}
        </>
      ) : (
        <input
          name={name}
          aria-label={label}
          type={secret ? 'password' : type === 'number' || type === 'integer' ? 'number' : 'text'}
          step={type === 'integer' ? 1 : 'any'}
          autoComplete="off"
          required={required}
          min={spec?.minimum}
          max={spec?.maximum}
          minLength={spec?.minLength}
          maxLength={spec?.maxLength}
        />
      )}
    </fieldset>
  )
}

export function AgentQuestion({
  request,
  count,
  stop,
}: {
  request: Request
  count: number
  stop?: () => void
}) {
  const [error, fail] = useState('')
  const [sent, lock] = useState(false)
  const form = useRef<HTMLFormElement>(null)
  const respond = async (allow: boolean) => {
    if (sent || !form.current) return
    const answers: Dict = Object.create(null)
    if (allow && request.fields.length) {
      if (!form.current.reportValidity()) return
      const data = new FormData(form.current)
      for (const [i, field] of request.fields.entries()) {
        const key = 'field' + i
        const values = data.getAll(key).map(String).filter(Boolean)
        const extra = data.get(key + 'custom')
        if (extra) values.push(String(extra))
        const spec = field.spec
        if (
          values.length < (spec?.minItems ?? (field.required ? 1 : 0)) ||
          values.length > (spec?.maxItems ?? Infinity)
        ) {
          fail(`请检查「${field.label}」的选项`)
          return
        }
        if (!values.length) continue
        answers[field.id] =
          field.multiple || spec?.type === 'array'
            ? values
            : spec?.type === 'boolean'
              ? values[0] === 'true'
              : ['integer', 'number'].includes(spec?.type)
                ? Number(values[0])
                : values[0]
      }
    }
    lock(true)
    try {
      await native('agentDecision', { id: request.turn, request: request.key, allow, answers })
    } catch (e) {
      fail((e as Error).message)
      lock(false)
    }
  }
  return (
    <form ref={form} class="agentQuestion" aria-label="等待确认" onSubmit={(e) => e.preventDefault()}>
      <div class="requestHead">
        <Shield size={15} />
        <b>{clean(request.title)}</b>
        {count > 1 && <small>还有 {count - 1} 项</small>}
      </div>
      <div class="requestBody scroll">
        {request.details && <pre>{clean(request.details)}</pre>}
        {request.url && (
          <button
            type="button"
            class="agentLink"
            onClick={() => native('agentURL', { url: request.url }).catch((e) => fail(e.message))}
          >
            {request.url} <ArrowUpRight size={12} />
          </button>
        )}
        {request.fields.map((field, i) => (
          <AnswerField field={field} key={field.id} index={i} />
        ))}
        {error && <p role="alert">{error}</p>}
      </div>
      <div class="requestActions">
        {stop && (
          <button type="button" class="glyph" aria-label="停止回答" title="停止  ⌘." onClick={stop}>
            <Stop size={12} />
          </button>
        )}
        <button type="button" class="chip" disabled={sent} onClick={() => respond(false)}>
          {request.fields.length ? '跳过' : '拒绝'}
        </button>
        <button
          type="button"
          class="primary"
          disabled={sent}
          onClick={(e) => {
            if (e.isTrusted) void respond(true)
          }}
        >
          <Check size={13} />
          {request.confirm}
        </button>
      </div>
    </form>
  )
}
