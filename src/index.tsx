import { render } from 'preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import { native, relay } from './bridge'
import { Lens } from './Lens'
import { Live } from './live/Live'
import { SettingsSheet, type SettingsTab } from './SettingsSheet'
import type {
  Agents,
  DecisionState,
  Dict,
  RealtimeState,
  UpdateState,
  ViewState,
} from './types'
import './theme.css'
import './style.css'

const defaultView: ViewState = {
  visible: true,
  opened: true,
  voice: false,
  pinned: false,
  lowPower: false,
  shortcut: true,
  voiceShortcut: true,
  loginItem: false,
  version: '0.1.0',
}

const defaultUpdate: UpdateState = {
  phase: 'idle',
  currentVersion: '0.1.0',
  currentBuild: '1',
  notes: '',
  pubDate: '',
  progress: 0,
  autoUpdate: true,
  busy: false,
  ready: false,
}

function App() {
  const [view, setView] = useState<ViewState>(defaultView)
  const [agents, setAgents] = useState<Agents>()
  const [realtime, setRealtime] = useState<RealtimeState>({ profiles: [] })
  const [decision, setDecision] = useState<DecisionState>({ enabled: false, profiles: [] })
  const [update, setUpdate] = useState<UpdateState>(defaultUpdate)
  const [settingsTab, setSettingsTab] = useState<SettingsTab | null>(null)
  const [voiceOpen, setVoiceOpen] = useState(false)
  const [voiceFolded, setVoiceFolded] = useState(false)
  const [micCommand, setMicCommand] = useState<{ id: string; muted: boolean }>()
  const [toast, setToast] = useState('')
  const toastTimer = useRef<number>()

  const notify = (msg: string) => {
    if (!msg) return
    setToast(msg)
    clearTimeout(toastTimer.current)
    toastTimer.current = window.setTimeout(() => setToast(''), 3400)
  }

  useEffect(() => {
    window.receive = (m: Dict) => {
      switch (m.type) {
        case 'view':
          setView(m as ViewState)
          if (m.openTarget === 'voice') {
            setSettingsTab(null)
            setVoiceFolded(false)
            setVoiceOpen(true)
          } else if (m.openTarget === 'settings') {
            setVoiceOpen(false)
            setSettingsTab('agent')
          } else if (m.openTarget === 'settings:general') {
            setVoiceOpen(false)
            setSettingsTab('general')
          }
          break
        case 'agent':
          relay(m)
          break
        case 'update':
          if (m.data) setUpdate(m.data as UpdateState)
          break
        case 'voiceMute':
          setMicCommand({ id: m.id, muted: !!m.muted })
          break
        case 'endVoice':
          setVoiceOpen(false)
          setVoiceFolded(false)
          if (m.reason) notify(m.reason)
          break
        case 'toast':
          notify(m.message)
          break
      }
    }

    void native('ready')
      .then((initial: Dict) => {
        if (initial?.agents) setAgents(initial.agents)
        if (initial?.realtime) setRealtime(initial.realtime)
        if (initial?.decision) setDecision(initial.decision)
        if (initial?.update) setUpdate(initial.update)
      })
      .catch((e) => notify((e as Error).message))
  }, [])

  useEffect(() => {
    function onKey(e: KeyboardEvent) {
      if (e.key === 'Escape' && settingsTab) {
        e.preventDefault()
        setSettingsTab(null)
      }
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [settingsTab])

  const talkingFullScreen = voiceOpen && !voiceFolded

  return (
    <main class={`${view.visible ? 'open' : ''} ${talkingFullScreen ? 'talking' : ''}`}>
      <div class="reflections" aria-hidden="true" />

      {settingsTab && agents ? (
        <section class="lens">
          <SettingsSheet
            initialTab={settingsTab}
            agents={agents}
            realtime={realtime}
            decision={decision}
            update={update}
            view={view}
            onAgentsChange={setAgents}
            onRealtimeChange={setRealtime}
            onDecisionChange={setDecision}
            onUpdateChange={setUpdate}
            notify={notify}
            close={() => setSettingsTab(null)}
          />
        </section>
      ) : (
        <Lens
          visible={view.visible}
          pinned={view.pinned}
          agents={agents}
          voiceReady={realtime.profiles.some((p) => p.hasKey)}
          updateReady={update.ready}
          settingsChanged={setAgents}
          openVoice={() => {
            setVoiceFolded(false)
            setVoiceOpen(true)
          }}
          openSettings={(tab = 'voice') => setSettingsTab(tab)}
          notify={notify}
        />
      )}

      {voiceOpen && (
        <Live
          visible={view.visible}
          agents={agents}
          realtime={realtime}
          settingsChanged={setAgents}
          openVoiceSettings={() => {
            setVoiceOpen(false)
            setSettingsTab('voice')
          }}
          micCommand={micCommand}
          lowPower={view.lowPower}
          pinned={view.pinned}
          folded={voiceFolded}
          fold={setVoiceFolded}
          close={() => {
            setVoiceOpen(false)
            setVoiceFolded(false)
          }}
        />
      )}

      {toast && (
        <div class="toast" role="status">
          {toast}
        </div>
      )}
    </main>
  )
}

render(<App />, document.getElementById('app')!)
