import { AgentProblem, type Channel, type Client, type Dict } from './types'

declare global {
  interface Window {
    receive: (m: Dict) => void
    voiceAgent?: (id: string, packet: Dict) => void
    agentRestore?: (id: string) => Promise<string>
    webkit: { messageHandlers: { island: { postMessage: (request: Dict) => Promise<any> } } }
  }
}

export async function native(op: string, params: Dict = {}) {
  try {
    return await window.webkit.messageHandlers.island.postMessage({ op, ...params })
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error)
    throw new Error(message)
  }
}

const active = new Map<string, Channel>()

window.agentRestore = async (id: string) => {
  const channel = active.get(id)
  if (!channel || channel.signal.aborted) return ''
  return channel.restore()
}

export function relay(m: Dict) {
  active.get(m.id)?.update(m.packet)
}

export function mindIO(provider: string): Client {
  return {
    follow: (id, text) => native('agentFollow', { id, text }),
    async run(turn, channel) {
      channel.signal.throwIfAborted()
      const stop = () => {
        void native('agentStop', { id: turn.id })
      }
      active.set(turn.id, channel)
      channel.signal.addEventListener('abort', stop, { once: true })
      try {
        const result = await native('agentTurn', { ...turn, provider })
        channel.signal.throwIfAborted()
        return result
      } catch (error) {
        throw new AgentProblem(error instanceof Error ? error.message : '本机 Agent 未能完成回答')
      } finally {
        active.delete(turn.id)
        channel.signal.removeEventListener('abort', stop)
      }
    },
    forget: (room) => void native('agentForget', { room }),
  }
}
