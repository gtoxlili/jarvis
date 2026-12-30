import assert from 'node:assert/strict'
import test from 'node:test'
import { Mind, TEXT_SESSION_POLICY } from '../src/mind'
import type { AgentTurnPayload, Channel, Client } from '../src/types'

// invariant: prompt-cache prefix stability — policy must be static across turns
// without timestamps, random IDs, or mutable state.
test('Mind keeps policy byte-stable across turns and marks continuing properly', async () => {
  const seen: AgentTurnPayload[] = []
  const followed: Array<{ id: string; text: string }> = []
  let activeResolve: ((value: { text: string; model?: string }) => void) | undefined

  const client: Client = {
    async follow(id, text) {
      followed.push({ id, text })
      return true
    },
    run(turn, channel: Channel) {
      seen.push(turn)
      channel.update({ step: '正在思考', model: 'test-model' })
      channel.update({ delta: '部分回答' })
      return new Promise((resolve) => {
        activeResolve = resolve
      })
    },
    forget() {},
  }

  const mind = new Mind(client)
  const steps: string[] = []
  const partials: string[] = []

  const p1 = mind.ask(
    '分析项目启动耗时',
    (s) => steps.push(s),
    (part) => {
      if (part.text) partials.push(part.text)
    },
  )

  // Mid-turn follow-up while busy succeeds and is recorded.
  assert.equal(mind.busy, true)
  const ok = await mind.follow('重点看数据库初始化')
  assert.equal(ok, true)
  assert.equal(followed.length, 1)
  assert.equal(followed[0].text, '重点看数据库初始化')

  activeResolve!({ text: '数据库初始化耗时 1.2s。', model: 'test-model' })
  const a1 = await p1
  assert.equal(a1.text, '数据库初始化耗时 1.2s。')
  assert.equal(a1.model, 'test-model')
  assert.equal(mind.busy, false)

  // Follow-up when idle must return false.
  assert.equal(await mind.follow('闲置时的消息'), false)

  // Second turn preserves exact room, continuing=true, and byte-identical policy.
  const p2 = mind.ask('怎么优化？', () => {}, () => {})
  activeResolve!({ text: '改为延迟初始化。' })
  await p2

  assert.equal(seen.length, 2)
  assert.equal(seen[0].continuing, false)
  assert.equal(seen[1].continuing, true)
  assert.equal(seen[0].room, seen[1].room)
  assert.equal(seen[0].policy, TEXT_SESSION_POLICY)
  assert.equal(seen[1].policy, seen[0].policy)

  // Cold-restart restore summary carries prior question, addition, and answer.
  const summary = mind.restoreSummary()
  assert.match(summary, /分析项目启动耗时/)
  assert.match(summary, /重点看数据库初始化/)
  assert.match(summary, /数据库初始化耗时 1\.2s/)
})

test('Mind cancel aborts active turn cleanly and preserves partial preview', async () => {
  const client: Client = {
    run(_turn, channel) {
      channel.update({ delta: '已输出的前半段' })
      return new Promise((_resolve, reject) => {
        channel.signal.addEventListener('abort', () => reject(new Error('aborted')))
      })
    },
    forget() {},
  }
  const mind = new Mind(client)
  const pending = mind.ask('长任务', () => {}, () => {})
  mind.cancel()
  const ans = await pending
  assert.equal(ans.interrupted, true)
  assert.equal(ans.text, '已输出的前半段')
})
