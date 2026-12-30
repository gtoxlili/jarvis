import assert from 'node:assert/strict'
import test from 'node:test'
import { Conversation, captionsFor } from '../src/live/conversation'
import { VoiceReports, type Delivery } from '../src/live/link'

// contract: GPT Live native client delegation — only current unconsumed speech
// after lastCut may be delegated, and duplicate event IDs or stale offsets are ignored.
test('Conversation delegates fresh speech once and suppresses stale answers on superseding input', () => {
  const sent: any[] = []
  const delivered: Array<{ text: string; live: string | null }> = []
  const conv = new Conversation(
    (msg) => sent.push(msg),
    (text, live) => delivered.push({ text, live }),
  )

  const c1 = conv.receive({
    type: 'session.input_transcript.delta',
    event_id: 'ev-1',
    delta: '帮我检查一下最近三次提交',
    start_ms: 100,
    end_ms: 900,
  })
  assert.equal(c1?.type, 'caption')
  assert.equal(c1.speech, 1)
  assert.equal(c1.serial, 1)

  // Duplicate event_id must be ignored.
  assert.equal(
    conv.receive({
      type: 'session.input_transcript.delta',
      event_id: 'ev-1',
      delta: '帮我检查一下最近三次提交',
      start_ms: 100,
      end_ms: 900,
    }),
    undefined,
  )

  // Stale offset before start_ms must not claim.
  assert.equal(
    conv.receive({
      type: 'session.delegation.created',
      event_id: 'ev-del-stale',
      offset_ms: 50,
      delegation: { id: 'del-stale', target: 'client' },
    }),
    undefined,
  )

  // Valid delegation claims the spoken turn with generalized speaker labels.
  const d1 = conv.receive({
    type: 'session.delegation.created',
    event_id: 'ev-del-1',
    offset_ms: 900,
    delegation: { id: 'del-1', target: 'client' },
  })
  assert.equal(d1?.type, 'delegate')
  assert.equal(d1.delegation, 'del-1')
  assert.equal(d1.input, 1)
  const parsedChanges = JSON.parse(d1.changes)
  assert.equal(parsedChanges[0].说话方, '用户')
  assert.equal(parsedChanges[0].内容, '帮我检查一下最近三次提交')

  // Finishing while still current delivers for speech.
  const f1 = conv.finish('del-1', 1, '最近三次提交修改了数据库初始化逻辑。', 1500)
  assert.equal(f1?.speaker, 'agent')
  assert.equal(delivered.length, 1)
  assert.equal(delivered[0].live, 'del-1')

  // Start turn 2, then user speaks turn 3 before turn 2 finishes -> turn 2 goes silent background.
  const c2 = conv.receive({
    type: 'session.input_transcript.delta',
    event_id: 'ev-2',
    delta: '顺便跑一下测试',
    start_ms: 2000,
    end_ms: 2600,
  })
  assert.equal(c2?.type, 'caption')
  const d2 = conv.recover(c2.speech!, c2.serial!)
  assert.equal(d2?.type, 'delegate')

  const c3 = conv.receive({
    type: 'session.input_transcript.delta',
    event_id: 'ev-3',
    delta: '先别跑测试了，改成只看编译警告',
    start_ms: 3000,
    end_ms: 3800,
  })
  assert.equal(c3?.type, 'caption')

  // Turn 2 finishes without audibleThrough matching c3.serial -> sent as background thinking, not spoken.
  conv.finish(d2!.delegation, 2, '旧任务结果', 4000)
  assert.equal(delivered.length, 1)
  assert.equal(sent.at(-1)?.type, 'session.thinking.append')
  assert.match(sent.at(-1)?.content, /仅作背景/)
})

// contract: VoiceReports delivers cleanly both WITH a Decision model and WITHOUT one (null/error).
test('VoiceReports paces delivery with Decision model and degrades cleanly without one', async () => {
  const spoken: Array<{ text: string; speak: boolean; id: string | null }> = []

  // Case 1: No decision model (judge returns null) -> answers still speak cleanly, never crash.
  const noJudge = new VoiceReports(
    (text, speak, id) => spoken.push({ text, speak, id }),
    async () => null,
  )
  noJudge.add('排查完毕：慢在冷启动扫描。', 'answer', 'del-99')
  await new Promise((r) => setTimeout(r, 260))
  assert.equal(spoken.length, 1)
  assert.equal(spoken[0].speak, true)
  assert.equal(spoken[0].id, 'del-99')

  // Case 2: Decision model chooses 'silent' -> sends as non-spoken background only.
  spoken.length = 0
  const silentJudge = new VoiceReports(
    (text, speak, id) => spoken.push({ text, speak, id }),
    async (): Promise<Delivery[]> => ['silent'],
  )
  silentJudge.add('冗余状态通知', 'status', null)
  await new Promise((r) => setTimeout(r, 260))
  assert.equal(spoken.length, 1)
  assert.equal(spoken[0].speak, false)
})

test('captionsFor merges nearby deltas per speaker and separates speakers', () => {
  const rows = captionsFor([
    { speaker: 'me', text: '帮我', start: 0, end: 300 },
    { speaker: 'me', text: '看看日志', start: 350, end: 800 },
    { speaker: 'assistant', text: '好的，马上让 Agent 查一下。', start: 900, end: 1500 },
  ])
  assert.equal(rows.length, 2)
  assert.equal(rows[0].text, '帮我看看日志')
  assert.equal(rows[1].speaker, 'assistant')
})
