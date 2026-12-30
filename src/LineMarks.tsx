// A 24-unit geometric reticle for crisp 12–24pt macOS toolbar & control icons.
interface MarkProps {
  size?: number
  class?: string
  fill?: string
}
function mark(outline: string, etching?: string, points?: string) {
  return function Mark({ size = 17, class: tone, fill = 'none' }: MarkProps) {
    return (
      <svg
        aria-hidden="true"
        viewBox="-12 -12 24 24"
        class={tone}
        width={size}
        height={size}
        fill="none"
        stroke="currentColor"
        stroke-width={size < 14 ? 1.95 : size < 17 ? 1.7 : size < 24 ? 1.55 : 1.23}
        stroke-linejoin="round"
        stroke-linecap="round"
      >
        <path d={outline} fill={fill} />
        {etching && <path d={etching} stroke-width={size < 14 ? 1.55 : 1.22} stroke-opacity=".76" />}
        {points && <path d={points} stroke-width="2.7" />}
      </svg>
    )
  }
}

const ring = 'M0-9.5a9.5 9.5 0 1 1 0 19a9.5 9.5 0 1 1 0-19Z'
const iris =
  'M0-8.6C1.42-2.35 2.35-1.42 8.6 0 2.35 1.42 1.42 2.35 0 8.6-1.42 2.35-2.35 1.42-8.6 0-2.35-1.42-1.42-2.35 0-8.6Z'
const finder =
  'M-10-4V-8Q-10-10-8-10H-4M4-10H8Q10-10 10-8V-4M10 4V8Q10 10 8 10H4M-4 10H-8Q-10 10-10 8V4'
const horn = 'M-9.7-3.2H-6L0-8.7V8.7L-6 3.2H-9.7Z'
const guard = 'M0-10.4C3-8.6 5-8 8-7.4V-1.5Q8 6 0 10.1-8 6-8-1.5V-7.4Q-3.5-8.5 0-10.4Z'

export function Signature({ online }: { online: boolean }) {
  return (
    <svg
      aria-hidden="true"
      class="jarvisOwl"
      viewBox="0 0 26 24"
      width="26"
      height="24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.21"
      stroke-linecap="round"
      stroke-linejoin="round"
    >
      <style>{`
        .jarvisOwl .head { transform: rotate(-5.5deg); transition: transform .32s var(--spring) }
        .jarvisOwl:hover .head { transform: rotate(4.5deg) }
      `}</style>
      <g transform="translate(13 13.2) scale(.955)">
        <g class="head" fill="transparent">
          <path d="M-9 0C-8.92-4.64-5.02-7.45 0-7.45S8.92-4.64 9 0L10.56 2.25 8.64 2 9.78 4.62 7.47 4.02C4.5 8.58-4.5 8.58-7.47 4.02L-9.78 4.62-8.64 2-10.56 2.25Z" />
          {online ? (
            <>
              <circle cx="-4" cy="-.24" r="3.13" />
              <circle cx="4" cy="-.24" r="3.13" />
              <path d="M-3.84-.36h.01M3.84-.36h.01" stroke-width="2.85" />
            </>
          ) : (
            <path d="M-6.5-.8Q-4 2.3-1.5-.8M1.5-.8Q4 2.3 6.5-.8" stroke-width="1.64" />
          )}
          <path d="M0 5.4C-1 4-2.15 2.37 0 2.37S1 4 0 5.4Z" fill="currentColor" stroke="none" />
        </g>
      </g>
      <path d="M2.38 18.25C-2 24 7 24 16.7 21.93S27.2 13.75 23.55 11.91" stroke-width="1" />
      <circle
        cx="19.6"
        cy="21.07"
        r="1.24"
        stroke="none"
        fill={online ? 'var(--amber)' : 'currentColor'}
      />
      {online && (
        <path
          d={iris}
          transform="translate(13 2.72) scale(.296)"
          fill="var(--blue)"
          stroke="none"
          style="filter: drop-shadow(0 0 4px var(--blue)); animation: inhale 1.7s ease-in-out infinite alternate"
        />
      )}
    </svg>
  )
}

export const Star = mark(iris)
export const Spark = mark(
  'M-2-6C-1 0 0 1 6 2 0 3-1 4-2 10-3 4-4 3-10 2-4 1-3 0-2-6ZM6-10V-3M2.5-6.5h7',
)
export const Pulse = mark('M-10-1v2m3.3-5v8m3.3-12v16M0-4v8m3.4-10v12m3.3-9v6M10-1v2')
export const Waves = mark(
  'M-10 4C-5 5-4-4 1-4S5 4 10 1',
  'M-10 .2C-4-6-3 5 3 5Q7 5 10-2',
  'M1-4h.1',
)
export const Microphone = mark(
  'M-3.7-6A3.7 3.7 0 0 1 3.7-6V-.6A3.7 3.7 0 0 1-3.7-.6ZM-7.3-.8a7.3 7.3 0 0 0 14.6 0M0 6.6V10M-3.3 10H3.3',
  'M1-5H3.1M1-2H3.1',
)
export const MicOff = mark(
  'M-9-9 9 9M-3.4-7.8a3.7 3.7 0 0 1 7.1 1.7v5.8M-3.7-.9a3.7 3.7 0 0 0 3.8 4M-7.3-.8A7.3 7.3 0 0 0 4 5.2M7.3-.8q0 2-.9 3.4M0 6.6V10M-3.3 10H3.3',
)
export const EndCall = mark(
  'M-9.8-1.1Q0-7 9.8-1.1Q11 .1 10.4 3.1Q10 4.4 8.4 4L5 2.6Q3.8 2 4 .7L4-1Q0-2-4-1V.7Q-3.8 2-5 2.6L-8.4 4Q-10 4.4-10.4 3.1Q-11 .1-9.8-1.1Z',
)
export const Layers = mark(
  'M0-9.6 10.2-4.4 0 .8-10.2-4.4ZM-10.2 4 0 9.3 10.2 4',
  'M-10.2-.1 0 5.1 10.2-.1',
)
export const Pin = mark(
  'M.5-6.6 6.5-.6M.5-6.6 3-9 9-3 6.5-.6 3.6 4.9 1.5 6.1-6.1-1.5-4.9-3.6.5-6.6ZM-2.3 2.3-9 9',
)
export const Unpin = mark(
  'M-9-9 9 9M-4.8-3.6-6.1-1.5 1.5 6.1 3.5 5M-2.3 2.3-9 9M-.3-6.3 3-9 9-3 5.3 1.9',
)
export const Expand = mark('M-3 3-9 9M-9 2V9H-2M3-3 9-9M9-2V-9H2')
export const Collapse = mark('M-9 9-2 2M-9 2H-2V9M9-9 2-2M2-9V-2H9')
export const Stow = mark('M-8-7.5H8M-5.5 2.2 0-3.3 5.5 2.2M0-3V9')
export const Monitor = mark('M-10-7.6H10V4H-10ZM0 4V9M-5 9H5')
export const ScanLine = mark(finder + 'M-8 0H8', 'M-3-4H3M-3 4H3')
export const Wrench = mark(
  'M9-5A5.9 5.9 0 0 1 1.6 1.6L-6.1 9.2Q-9.6 10.8-9.2 6.2L-1.6-1.6A5.9 5.9 0 0 1 5-9L1.5-5.5 5.5-1.5Z',
)
export const Globe = mark(ring + 'M-9 0H9', 'M0-9Q-7.8 0 0 9 7.8 0 0-9Z')
export const Shield = mark(guard)
export const ShieldCheck = mark(guard + 'M-4-.5-1 2.5 4-3')
export const Clock = mark(ring + 'M0-5V.5L4 3')
export const Refresh = mark(
  'M8.6-2A9 9 0 0 0-7-5M8.6-7V-2H3.6M-8.6 2A9 9 0 0 0 7 5M-8.6 7V2H-3.6',
)
export const Restore = mark('M-8-2A8.7 8.7 0 1 1-5.8 6.3M-8-7.4V-2H-2.6')
export const Volume = mark(horn + 'M4-4C6-1 6 1 4 4', 'M7-7C11-3 11 3 7 7')
export const Mute = mark(horn + 'M4-3 10 3M10-3 4 3')
export const Stop = mark('M-8-8H8V8H-8Z')
export const Sliders = mark(
  'M-9-6H9M-9 0H9M-9 6H9',
  'M-3-8.5v5M4-2.5v5M-5 3.5v5',
)
export const Trash = mark('M-9-6H9M-7-6-5.5 9H5.5L7-6M-3-9.3H3', 'M-2-2V5M2-2V5')
export const Download = mark('M0-9V4M-5.5-1 0 4.5 5.5-1M-9 8.5H9')
export const Alert = mark(ring + 'M0-5V1', undefined, 'M0 5h.1')
export const ArrowUpRight = mark('M-7 7 7-7M-4-7H7V4')
export const ArrowUp = mark('M0 9V-9M-7-2 0-9 7-2')
export const ArrowLeft = mark('M9 0H-9M-2-7-9 0-2 7')
export const ChevronDown = mark('M-7-3.3 0 3.7 7-3.3')
export const Check = mark('M-8.6 0-3.1 5.7 8.6-6')
export const X = mark('M-6.5-6.5 6.5 6.5M-6.5 6.5 6.5-6.5')
export const Plus = mark('M-8 0H8M0-8V8')
