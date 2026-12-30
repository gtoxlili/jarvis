import { useLayoutEffect, useRef, useState } from 'preact/hooks'
import { lightDevice, reduced } from './device'
import { Star, Waves } from '../LineMarks'
import type { LiveLink } from './link'
import code from './resonance.wgsl'

interface Props {
  link?: LiveLink
  busy: boolean
  lowPower: boolean
}

const plates = new WeakMap<GPUDevice, Promise<GPURenderPipeline[]>>()
function instruments(device: GPUDevice) {
  let pending = plates.get(device)
  if (!pending) {
    const module = device.createShaderModule({ label: 'Jarvis · 两弦', code })
    const blend: GPUBlendComponent = { srcFactor: 'one', dstFactor: 'one-minus-src-alpha' }
    pending = Promise.all(
      ['filament', 'spark'].map((entryPoint) =>
        device.createRenderPipelineAsync({
          label: 'Jarvis · 声场',
          layout: 'auto',
          vertex: { module, entryPoint },
          fragment: {
            module,
            entryPoint: 'expose',
            targets: [
              {
                format: navigator.gpu.getPreferredCanvasFormat(),
                blend: { color: blend, alpha: blend },
              },
            ],
          },
          primitive: { topology: 'triangle-strip' },
        }),
      ),
    )
    plates.set(device, pending)
  }
  return pending
}

export function Resonance(props: Props) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const live = useRef(props)
  live.current = props
  const [lost, fail] = useState(false)
  const axis = useRef({ x: 0, y: 0 })

  useLayoutEffect(() => {
    const el = canvas.current!
    let disposed = false,
      tick = 0,
      timer = 0
    let release: (() => void) | undefined,
      frame: GPUBuffer | undefined,
      size: ResizeObserver | undefined
    let context: GPUCanvasContext | null = null
    const dispose = () => {
      disposed = true
      cancelAnimationFrame(tick)
      clearTimeout(timer)
      size?.disconnect()
      context?.unconfigure()
      frame?.destroy()
      release?.()
    }
    const lost = () => {
      if (disposed) return
      dispose()
      fail(true)
    }
    async function start() {
      const lease = await lightDevice(lost)
      if (disposed) return lease.release()
      const device = lease.device
      release = lease.release
      const pipelines = await instruments(device)
      if (disposed) return
      context = el.getContext('webgpu')
      if (!context) return lost()
      context.configure({
        device,
        format: navigator.gpu.getPreferredCanvasFormat(),
        alphaMode: 'premultiplied',
        colorSpace: 'srgb',
      })
      const view = context
      const data = new Float32Array(40)
      const uniform = (frame = device.createBuffer({
        label: 'Jarvis · 声纹',
        size: data.byteLength,
        usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST,
      }))
      const groups = pipelines.map((p) =>
        device.createBindGroup({
          layout: p.getBindGroupLayout(0),
          entries: [{ binding: 0, resource: { buffer: uniform } }],
        }),
      )
      size = new ResizeObserver(([entry]) => {
        const { width, height } = entry.contentRect
        const density = Math.min(devicePixelRatio, 2.5)
        el.width = Math.max(1, Math.round(width * density))
        el.height = Math.max(1, Math.round(height * density))
        data[32] = el.width
        data[33] = el.height
        data[34] = Math.min(el.width / 374, el.height / 228)
      })
      size.observe(el)
      let pending = 0
      const done = () => {
        pending--
      }
      const born = performance.now()
      const animate = (now: number) => {
        if (disposed) return
        const { link, busy, lowPower } = live.current
        const still = reduced.matches
        const elapsed = (now - born) / 1000
        if (pending < 2 && data[34]) {
          if (link) link.sample(data)
          else data.fill(0, 0, 32)
          data[35] = still ? 0 : elapsed
          data[36] += ((still ? 0 : axis.current.x) - data[36]) * 0.12
          data[37] += ((still ? 0 : axis.current.y) - data[37]) * 0.12
          data[38] = still ? 1 : 1 - (1 - Math.min(1, elapsed * 1.42)) ** 3
          data[39] += ((busy ? 1 : 0) - data[39]) * 0.18
          device.queue.writeBuffer(uniform, 0, data)
          const commands = device.createCommandEncoder()
          const pass = commands.beginRenderPass({
            colorAttachments: [
              {
                view: view.getCurrentTexture().createView(),
                loadOp: 'clear',
                storeOp: 'store',
                clearValue: [0, 0, 0, 0],
              },
            ],
          })
          pass.setPipeline(pipelines[0])
          pass.setBindGroup(0, groups[0])
          pass.draw(450, 93)
          pass.setPipeline(pipelines[1])
          pass.setBindGroup(0, groups[1])
          pass.draw(4, 2602)
          pass.end()
          device.queue.submit([commands.finish()])
          pending++
          void device.queue.onSubmittedWorkDone().then(done, done)
        }
        const gap = still ? (link ? 125 : 560) : lowPower ? 60 : !link && elapsed > 1 ? 44 : 16
        timer = window.setTimeout(() => {
          tick = requestAnimationFrame(animate)
        }, gap)
      }
      tick = requestAnimationFrame(animate)
    }
    void start().catch(lost)
    return dispose
  }, [])

  return (
    <div
      class="resonance"
      aria-hidden="true"
      onPointerMove={(e) => {
        const rect = e.currentTarget.getBoundingClientRect()
        axis.current.x = ((e.clientX - rect.x) / rect.width) * 2 - 1
        axis.current.y = ((e.clientY - rect.y) / rect.height) * 2 - 1
      }}
      onPointerLeave={() => {
        axis.current.x = axis.current.y = 0
      }}
    >
      <canvas ref={canvas} />
      {lost ? <Waves size={54} /> : <Star size={24} fill="#c5f8ff6e" />}
    </div>
  )
}
