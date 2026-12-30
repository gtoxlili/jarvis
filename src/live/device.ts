// Shared WebKit/Metal WebGPU device lease for the Resonance soundfield.
class Channel {
  readonly listeners = new Set<(reason: Error) => void>()
  readonly ready = this.start()
  private async start() {
    const adapter = await navigator.gpu?.requestAdapter({ powerPreference: 'low-power' })
    if (!adapter) throw new Error('这台 Mac 暂时无法使用 WebGPU')
    const device = await adapter.requestDevice({ label: 'Jarvis · 光场' })
    const fail = (reason: string) => {
      if (current === this) current = undefined
      const error = new Error(reason)
      for (const callback of this.listeners) callback(error)
    }
    void device.lost.then((reason) => fail(reason.message || '图形设备已断开'))
    device.addEventListener('uncapturederror', (e) => fail(e.error.message))
    return device
  }
}

let current: Channel | undefined

export const reduced =
  typeof window !== 'undefined' && typeof window.matchMedia === 'function'
    ? window.matchMedia('(prefers-reduced-motion: reduce)')
    : ({ matches: false } as MediaQueryList)

export async function lightDevice(lost: (error: Error) => void) {
  const channel = (current ??= new Channel())
  const onError = (error: Error) => lost(error)
  channel.listeners.add(onError)
  let device: GPUDevice
  try {
    device = await channel.ready
  } catch (error) {
    channel.listeners.delete(onError)
    if (current === channel) current = undefined
    throw error
  }
  return {
    device,
    release() {
      if (!channel.listeners.delete(onError) || channel.listeners.size) return
      if (current === channel) current = undefined
      device.destroy()
    },
  }
}
