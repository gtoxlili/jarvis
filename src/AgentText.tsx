import { Lexer, type MarkedToken, type Token } from 'marked'
import type { ComponentChildren } from 'preact'
import { useMemo } from 'preact/hooks'
import { native } from './bridge'
import { ArrowUpRight, Layers } from './LineMarks'

// The assistant controls text, never HTML, attributes, media fetches or
// bridge messages. A file link reveals the file instead of executing it.
function render(tokens: Token[], notify: (message: string) => void, depth = 0): ComponentChildren {
  if (depth > 24) return tokens.map((t) => t.raw).join('')
  const children = (items: Token[]) => render(items, notify, depth + 1)
  return (tokens as MarkedToken[]).map((t) => {
    switch (t.type) {
      case 'def':
      case 'space':
        return null
      case 'br':
        return <br />
      case 'hr':
        return <hr />
      case 'paragraph':
        return <p>{children(t.tokens)}</p>
      case 'heading':
        return <h4>{children(t.tokens)}</h4>
      case 'strong':
        return <strong>{children(t.tokens)}</strong>
      case 'em':
        return <em>{children(t.tokens)}</em>
      case 'del':
        return <del>{children(t.tokens)}</del>
      case 'codespan':
        return <code>{t.text}</code>
      case 'blockquote':
        return <blockquote>{children(t.tokens)}</blockquote>
      case 'code':
        return (
          <section class="answerCode">
            <button
              title="拷贝代码"
              onClick={() =>
                native('agentCopy', { text: t.text }).then(
                  () => notify('已拷贝代码'),
                  (e) => notify(e.message),
                )
              }
            >
              {t.lang || '代码'} <Layers size={12} />
            </button>
            <pre>{t.text}</pre>
          </section>
        )
      case 'list': {
        const items = t.items.map((i) => <li>{children(i.tokens)}</li>)
        return t.ordered ? <ol start={t.start || 1}>{items}</ol> : <ul>{items}</ul>
      }
      case 'list_item':
        return <li>{children(t.tokens)}</li>
      case 'checkbox':
        return <input type="checkbox" checked={t.checked} disabled />
      case 'table':
        return (
          <div class="answerTable">
            <table>
              <thead>
                <tr>
                  {t.header.map((h) => (
                    <th>{children(h.tokens)}</th>
                  ))}
                </tr>
              </thead>
              <tbody>
                {t.rows.map((r) => (
                  <tr>
                    {r.map((cell) => (
                      <td>{children(cell.tokens)}</td>
                    ))}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )
      case 'text':
        return t.tokens ? children(t.tokens) : t.text
      case 'escape':
        return t.text
      case 'link':
      case 'image': {
        const link = /^https?:\/\//i.test(t.href)
        if (!link && /^(?:[\w+.-]+:|\/\/|#)/.test(t.href) && !t.href.startsWith('file:///'))
          return t.raw
        const target = t.href.replace(/^file:\/\//, '').replace(/#L\d+.*$/, '')
        return (
          <button
            class="agentLink"
            title={t.href}
            onClick={() => {
              if (link) void native('agentURL', { url: t.href }).catch((e) => notify(e.message))
              else {
                try {
                  void native('agentReveal', { file: decodeURIComponent(target) }).catch((e) =>
                    notify(e.message),
                  )
                } catch {
                  notify('文件路径无效')
                }
              }
            }}
          >
            {t.text || t.href}
            <ArrowUpRight size={11} />
          </button>
        )
      }
      default:
        return t.raw
    }
  })
}

export function AgentText({ text, notify }: { text: string; notify: (s: string) => void }) {
  const body = useMemo(() => {
    try {
      return render(Lexer.lex(text), notify)
    } catch {
      return <p>{text}</p>
    }
  }, [text, notify])
  return <div class="response answerText">{body}</div>
}
