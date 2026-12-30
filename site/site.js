const pick = selector => document.querySelector(selector)
const all = selector => [...document.querySelectorAll(selector)]
const film = pick('#film')
const captions = pick('#captions')
const subtitles = pick('.subtitles')
const scrub = pick('#scrub')
const chapters = all('[data-start]')
const motion = matchMedia('(prefers-reduced-motion: reduce)')
const description = pick('meta[name="description"]')
const titleZh = document.title
const descriptionZh = description.content
const header = pick('#header')
let english = false
let captionsOn = true
let userPaused = motion.matches
let inView = true
let failed = false

function label(button, text) {
  button.setAttribute('aria-label', text)
  button.title = text
}

function updateButton() {
  const playing = !film.paused
  const sound = pick('#sound')
  const text = film.muted ? ['听对白', 'Unmute'] : ['静音', 'Mute']
  sound.querySelector('use').setAttribute('href', film.muted ? '#silent' : '#audible')
  sound.querySelector('[lang="zh"]').textContent = text[0]
  sound.querySelector('[lang="en"]').textContent = text[1]
  label(sound, text[english ? 1 : 0])
  pick('#toggle use').setAttribute('href', playing ? '#pause' : '#play')
  label(pick('#toggle'), english ? (playing ? 'Pause' : 'Play') : (playing ? '暂停' : '播放'))
  const large = document.body.classList.contains('cinema')
  label(pick('#expand'), english ? (large ? 'Exit expanded view' : 'Expand demo') : (large ? '退出大图' : '放大演示'))
}

function updateCaptions() {
  const active = captionsOn
  const track = film.textTracks[english ? 1 : 0]
  captions.setAttribute('aria-pressed', String(active))
  subtitles.hidden = failed || !active
  const cue = active && Array.from(track?.cues || []).find(
    item => item.startTime <= film.currentTime && item.endTime > film.currentTime
  )
  if (subtitles.textContent !== (cue?.text || '')) subtitles.textContent = cue?.text || ''
}

function language(en) {
  english = en
  document.documentElement.lang = en ? 'en' : 'zh-CN'
  document.title = en ? 'Jarvis · Your personal assistant in the menu bar' : titleZh
  description.content = en
    ? 'Press ⌃⌥V and ask Jarvis to open apps, browse the web or organize your files. Keep talking from the menu bar.'
    : descriptionZh
  pick('#zh').setAttribute('aria-pressed', String(!en))
  pick('#en').setAttribute('aria-pressed', String(en))
  for (const el of all('[data-en]')) {
    const attribute = el.tagName === 'IMG' ? 'alt' : 'aria-label'
    el.dataset.zh ??= el.getAttribute(attribute)
    el.setAttribute(attribute, en ? el.dataset.en : el.dataset.zh)
    if (el.tagName === 'BUTTON') el.title = el.getAttribute(attribute)
  }
  updateButton()
  updateCaptions()
}

function chooseLanguage(en) {
  const url = new URL(location.href)
  if (en) url.searchParams.set('lang', 'en')
  else url.searchParams.delete('lang')
  history.replaceState(null, '', url)
  language(en)
}

pick('#zh').onclick = () => chooseLanguage(false)
pick('#en').onclick = () => chooseLanguage(true)
language(new URLSearchParams(location.search).get('lang') === 'en')

function menu(open) {
  header.classList.toggle('open', open)
  pick('#menu').setAttribute('aria-expanded', String(open))
}
pick('#menu').onclick = () => menu(!header.classList.contains('open'))
document.addEventListener('click', ev => {
  if (!ev.target.closest('#menu')) menu(false)
})
const sections = all('nav a[href^="#"]').map(link => [link, pick(link.hash)])
function scrollHeader() {
  header.classList.toggle('scrolled', window.scrollY > 15)
  const bottom = window.scrollY + innerHeight >= document.documentElement.scrollHeight - 1
  const active = bottom ? sections.at(-1) : sections.findLast(([, section]) =>
    section.getBoundingClientRect().top < innerHeight * .38
  )
  for (const item of sections) {
    if (active === item) item[0].setAttribute('aria-current', 'location')
    else item[0].removeAttribute('aria-current')
  }
}
addEventListener('scroll', scrollHeader, { passive: true })
scrollHeader()

// Keep the native controls until this script can operate the player.
film.controls = false
film.autoplay = false
film.muted = true
pick('.controls').hidden = false
pick('.chapters').hidden = false
for (const track of film.textTracks) {
  track.mode = 'hidden'
  track.addEventListener('cuechange', updateCaptions)
}
captions.onclick = () => {
  captionsOn = !captionsOn
  updateCaptions()
}

function clock(seconds) {
  return Math.floor(seconds / 60) + ':' + String(seconds % 60).padStart(2, '0')
}

function progress() {
  updateCaptions()
  const elapsed = film.currentTime
  const total = film.duration || Number(scrub.max)
  scrub.max = total
  scrub.value = elapsed
  scrub.style.setProperty('--played', (100 * elapsed / total) + '%')
  pick('#clock').textContent = clock(Math.floor(elapsed)) + ' / ' + clock(Math.round(total))
  const current = chapters.findLast(chapter => Number(chapter.dataset.start) <= elapsed)
  for (const chapter of chapters) {
    if (chapter === current) chapter.setAttribute('aria-current', 'true')
    else chapter.removeAttribute('aria-current')
  }
}

function play() {
  if (failed || userPaused || !inView || document.hidden) return
  film.play().catch(error => {
    // Browser autoplay restrictions leave the explicit play button available.
    if (error.name === 'NotAllowedError' && !film.currentTime) {
      userPaused = true
      position(14.6)
    }
    updateButton()
  })
}

function toggle() {
  userPaused = !film.paused
  if (userPaused) film.pause()
  else play()
}

// Some basic file servers ignore byte ranges. Only load a local copy when a
// visitor actually seeks on one of those servers.
let localVideo
let positionRequest = 0
async function position(time) {
  const id = ++positionRequest
  const target = Number(time)
  if (!film.readyState) {
    await new Promise(resolve => film.addEventListener('loadedmetadata', resolve, { once: true }))
  }
  const ranges = film.seekable
  if (localVideo || (target && (!ranges.length || !ranges.end(ranges.length - 1)))) {
    localVideo ??= fetch(film.src, { cache: 'no-store' }).then(async response => {
      if (!response.ok) throw new Error(response.statusText)
      const blob = await response.blob()
      const ready = new Promise(resolve => film.addEventListener('loadedmetadata', resolve, { once: true }))
      film.src = URL.createObjectURL(blob)
      return ready
    })
    try {
      await localVideo
    } catch {
      localVideo = null
    }
  }
  if (id !== positionRequest) return
  film.currentTime = target
  progress()
  play()
}

function seek(time) {
  userPaused = false
  position(time)
}

function unavailable() {
  failed = true
  film.hidden = true
  pick('.controls').hidden = true
  pick('.chapters').hidden = true
  pick('.fallback').hidden = false
  subtitles.hidden = true
}

film.addEventListener('error', unavailable)
if (film.error) unavailable()
film.addEventListener('timeupdate', progress)
film.addEventListener('seeked', progress)
film.addEventListener('play', updateButton)
film.addEventListener('pause', updateButton)
film.onclick = toggle
pick('#toggle').onclick = toggle
pick('#sound').onclick = () => {
  film.muted = !film.muted
  if (!film.muted && film.paused) {
    userPaused = false
    play()
  }
  updateButton()
}
scrub.oninput = () => position(scrub.value)
for (const chapter of chapters) chapter.onclick = () => seek(chapter.dataset.start)
for (const replay of all('.replay')) {
  replay.onclick = event => {
    event.preventDefault()
    pick('.stage').scrollIntoView({ block: 'center' })
    seek(replay.dataset.seek)
  }
}

function visibility() {
  if (document.hidden || !inView) film.pause()
  else play()
}
new IntersectionObserver(([entry]) => {
  inView = entry.isIntersecting
  visibility()
}).observe(pick('.player'))
document.addEventListener('visibilitychange', visibility)

if (motion.matches) {
  film.pause()
  position(14.6)
} else {
  play()
}
motion.onchange = event => {
  if (event.matches) {
    userPaused = true
    film.pause()
  }
}

function cinema(active) {
  document.body.classList.toggle('cinema', active)
  for (const el of all('header, .pitch, main > section:not(.hero), footer')) el.inert = active
  updateButton()
  pick('#expand').focus({ preventScroll: true })
}
pick('#expand').onclick = () => cinema(!document.body.classList.contains('cinema'))
pick('.stage').addEventListener('click', event => {
  if (event.target === event.currentTarget && document.body.classList.contains('cinema')) cinema(false)
})
document.addEventListener('keydown', event => {
  if (event.key !== 'Escape') return
  if (document.body.classList.contains('cinema')) cinema(false)
  if (header.classList.contains('open')) {
    menu(false)
    pick('#menu').focus()
  }
})

// A second click zooms to a readable desktop scale on a narrow display.
const zoom = pick('#zoom')
const largeImage = pick('#zoom img')
for (const photo of all('.photo')) {
  photo.onclick = () => {
    const original = photo.querySelector('img')
    largeImage.src = original.src
    largeImage.alt = original.alt
    zoom.showModal()
  }
}
largeImage.onclick = event => {
  const rect = largeImage.getBoundingClientRect()
  const x = (event.clientX - rect.left) / rect.width
  const y = (event.clientY - rect.top) / rect.height
  const active = zoom.classList.toggle('large')
  if (!active) return
  largeImage.style.setProperty('--size', Math.max(largeImage.naturalWidth * .67, rect.width * 1.45) + 'px')
  zoom.scrollTo(largeImage.width * x - zoom.clientWidth / 2, largeImage.height * y - zoom.clientHeight / 2)
}
zoom.onclick = event => {
  if (event.target !== largeImage) zoom.close()
}
zoom.onclose = () => {
  zoom.classList.remove('large')
  largeImage.removeAttribute('src')
}

const copy = pick('#copy')
let reset
copy.onclick = async () => {
  const code = pick('pre code')
  let copied = false
  try {
    await navigator.clipboard.writeText(code.textContent)
    copied = true
  } catch {
    const range = document.createRange()
    range.selectNodeContents(code)
    getSelection().removeAllRanges()
    getSelection().addRange(range)
  }
  copy.querySelector('use').setAttribute('href', copied ? '#check' : '#copy-icon')
  copy.querySelector('[lang="zh"]').textContent = copied ? '已复制' : '已选中'
  copy.querySelector('[lang="en"]').textContent = copied ? 'Copied' : 'Selected'
  clearTimeout(reset)
  reset = setTimeout(() => {
    copy.querySelector('use').setAttribute('href', '#copy-icon')
    copy.querySelector('[lang="zh"]').textContent = '复制'
    copy.querySelector('[lang="en"]').textContent = 'Copy'
  }, 2000)
}
