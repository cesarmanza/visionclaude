// VisionClaude phone web app — served by the channel server at /app.
// Works in Safari/Chrome on any phone; "Add to Home Screen" installs it.
// Live camera + speech recognition need HTTPS (use Tailscale Serve); over plain
// http on your Wi-Fi it falls back to snapping photos and keyboard dictation.
(() => {
  'use strict'
  const $ = id => document.getElementById(id)
  const store = {
    get(k, d) { try { const v = localStorage.getItem('vc.' + k); return v === null ? d : JSON.parse(v) } catch { return d } },
    set(k, v) { try { localStorage.setItem('vc.' + k, JSON.stringify(v)) } catch {} },
  }

  let token = store.get('token', null)
  const opts = {
    live: store.get('live', true),
    attach: store.get('attach', true),
    voice: store.get('voice', true),
    handsFree: store.get('handsFree', false),
    cam: store.get('cam', 'environment'),
    fps: Number(store.get('fps', 1000)),
  }

  const video = $('video'), textIn = $('text'), mic = $('mic'), player = $('player')
  const secure = window.isSecureContext && !!(navigator.mediaDevices && navigator.mediaDevices.getUserMedia)
  const SR = window.SpeechRecognition || window.webkitSpeechRecognition

  // ── UI helpers ────────────────────────────────────────────────────────────
  function addMsg(kind, text, files) {
    const el = document.createElement('div')
    el.className = 'msg ' + kind
    el.textContent = text
    for (const f of files || []) {
      const a = document.createElement('a')
      a.className = 'att'; a.href = f.url; a.target = '_blank'; a.rel = 'noopener'
      a.textContent = '📎 ' + f.name
      el.appendChild(a)
    }
    $('log').appendChild(el)
    el.scrollIntoView({ block: 'end', behavior: 'smooth' })
  }
  let statusTimer
  function setStatus(text, ms) {
    const s = $('status')
    clearTimeout(statusTimer)
    if (!text) { s.classList.add('hidden'); return }
    s.textContent = text; s.classList.remove('hidden')
    if (ms) statusTimer = setTimeout(() => s.classList.add('hidden'), ms)
  }
  function setConn(state) { $('conn').className = 'dot' + (state === 'ok' ? ' ok' : state === 'wait' ? ' wait' : '') }

  // ── Pairing ───────────────────────────────────────────────────────────────
  function deviceName() {
    const ua = navigator.userAgent
    if (/iPhone/.test(ua)) return 'iPhone (web)'
    if (/iPad/.test(ua)) return 'iPad (web)'
    if (/Android/.test(ua)) return 'Android (web)'
    return 'Phone (web)'
  }
  function showPair(msg) {
    $('pair').classList.remove('hidden')
    $('pairErr').textContent = msg || ''
  }
  async function pairWith(code) {
    $('pairErr').textContent = ''
    try {
      const r = await fetch('/pair', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ code, name: deviceName() }) })
      const j = await r.json().catch(() => ({}))
      if (!r.ok || !j.token) { showPair(j.error || 'Pairing failed'); return }
      token = j.token
      store.set('token', token); store.set('deviceName', j.name)
      $('pair').classList.add('hidden')
      addMsg('sys', 'Paired as “' + j.name + '”')
      connect()
    } catch (e) { showPair('Could not reach your Mac: ' + e.message) }
  }
  $('pairBtn').onclick = () => pairWith($('pairCode').value.trim())
  $('pairCode').onkeydown = e => { if (e.key === 'Enter') pairWith($('pairCode').value.trim()) }

  // ── WebSocket ─────────────────────────────────────────────────────────────
  let ws = null, wsReady = false, backoff = 1000, greeted = false
  function connect() {
    if (!token) return
    try { ws && ws.close() } catch {}
    setConn('wait')
    ws = new WebSocket((location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + '/ws')
    ws.binaryType = 'arraybuffer'
    ws.onopen = () => ws.send(JSON.stringify({ type: 'auth', token }))
    ws.onmessage = e => { if (typeof e.data === 'string') { try { handle(JSON.parse(e.data)) } catch {} } }
    ws.onclose = e => {
      wsReady = false; setConn('bad')
      if (e.code === 4401 || e.code === 4001) {
        token = null; store.set('token', null)
        showPair(e.code === 4001 ? 'This phone was removed on the Mac. Pair again.' : 'Pairing expired. Pair again.')
        return
      }
      setTimeout(() => { if (document.visibilityState === 'visible') connect() }, backoff)
      backoff = Math.min(backoff * 2, 15000)
    }
  }
  setInterval(() => { if (wsReady) ws.send('{"type":"ping"}') }, 25000)

  function handle(m) {
    switch (m.type) {
      case 'status':
        if (m.status === 'connected') {
          wsReady = true; backoff = 1000; setConn('ok')
          if (!greeted) { addMsg('sys', 'Connected to Claude'); greeted = true }
        } else if (m.status === 'delivered') setStatus('Claude is on it…')
        else if (m.status === 'error') { setStatus(null); addMsg('sys', 'Not sent: ' + (m.detail || 'error')) }
        break
      case 'thinking': setStatus(m.text); break
      case 'reply':
        setStatus(null)
        addMsg('claude', m.text, m.files)
        speak(m.text, m.audio_url)
        break
      case 'capture':
        captureFull().then(image => {
          if (wsReady) ws.send(JSON.stringify({ type: 'capture_result', id: m.id, source: 'web', ...(image ? { image } : {}) }))
        })
        break
    }
  }

  // ── Camera ────────────────────────────────────────────────────────────────
  let camStream = null, wakeLock = null
  const videoReady = () => !!camStream && video.readyState >= 2 && video.videoWidth > 0
  async function startCamera() {
    stopCamera()
    if (!secure) {
      $('stageMsg').innerHTML = 'Live camera needs HTTPS.<br>Tap 📷 to snap a photo for Claude.'
      return
    }
    try {
      camStream = await navigator.mediaDevices.getUserMedia({
        video: { facingMode: { ideal: opts.cam }, width: { ideal: 1280 }, height: { ideal: 1280 } }, audio: false,
      })
      video.srcObject = camStream
      video.classList.remove('hidden'); $('stageEmpty').classList.add('hidden'); $('snapPreview').classList.add('hidden')
      try { wakeLock = await navigator.wakeLock?.request('screen') } catch {}
    } catch (e) {
      $('stageMsg').textContent = 'Camera unavailable: ' + (e.name === 'NotAllowedError' ? 'permission denied' : e.message) + '. Tap 📷 to snap instead.'
    }
    updateLiveChip()
  }
  function stopCamera() {
    if (camStream) camStream.getTracks().forEach(t => t.stop())
    camStream = null
    video.classList.add('hidden')
    try { wakeLock && wakeLock.release() } catch {}
    updateLiveChip()
  }

  const canvas = document.createElement('canvas'), ctx = canvas.getContext('2d')
  const sigCanvas = document.createElement('canvas'); sigCanvas.width = sigCanvas.height = 16
  const sigCtx = sigCanvas.getContext('2d', { willReadFrequently: true })

  function grab(maxEdge, quality, source) {
    const src = source || video
    const w = src.videoWidth || src.width, h = src.videoHeight || src.height
    if (!w || !h) return Promise.resolve(null)
    const s = Math.min(1, maxEdge / Math.max(w, h))
    canvas.width = Math.round(w * s); canvas.height = Math.round(h * s)
    ctx.drawImage(src, 0, 0, canvas.width, canvas.height)
    return new Promise(res => canvas.toBlob(b => res(b), 'image/jpeg', quality))
  }
  // 16×16 grayscale fingerprint — same idea the Mac uses for scene-change detection.
  function signature() {
    if (!videoReady()) return null
    sigCtx.drawImage(video, 0, 0, 16, 16)
    const d = sigCtx.getImageData(0, 0, 16, 16).data, out = new Uint8Array(256)
    for (let i = 0; i < 256; i++) out[i] = (d[i * 4] * 0.299 + d[i * 4 + 1] * 0.587 + d[i * 4 + 2] * 0.114) | 0
    return out
  }
  function sigDiff(a, b) {
    if (!a || !b) return 255
    let t = 0
    for (let i = 0; i < 256; i++) t += Math.abs(a[i] - b[i])
    return t / 256
  }
  function blobToBase64(blob) {
    return new Promise(res => { const r = new FileReader(); r.onload = () => res(String(r.result).split(',')[1] || null); r.onerror = () => res(null); r.readAsDataURL(blob) })
  }
  async function captureFull() {
    let blob = null
    if (videoReady()) blob = await grab(1568, 0.85)
    else if (pendingSnap) blob = pendingSnap.blob
    return blob ? blobToBase64(blob) : null
  }

  // ── Live video: send a small frame only when the scene changed (or every 5 s) ──
  let lastSig = null, lastSentAt = 0, streaming = false
  function updateLiveChip() {
    streaming = opts.live && videoReady() && wsReady
    $('liveChip').classList.toggle('hidden', !(opts.live && camStream))
    $('liveText').textContent = streaming ? 'LIVE TO CLAUDE' : 'CAMERA'
  }
  async function liveTick() {
    try {
      updateLiveChip()
      if (streaming && document.visibilityState === 'visible' && ws.bufferedAmount < 512 * 1024) {
        const sig = signature(), now = Date.now()
        if (sigDiff(sig, lastSig) >= 4 || now - lastSentAt >= 5000) {
          const blob = await grab(640, 0.6)
          if (blob) {
            const body = new Uint8Array(await blob.arrayBuffer())
            const packet = new Uint8Array(body.length + 2)
            packet[0] = 0x01; packet[1] = 0x02 // live frame, source = web
            packet.set(body, 2)
            ws.send(packet)
            lastSig = sig; lastSentAt = now
          }
        }
      }
    } catch {}
    setTimeout(liveTick, opts.fps)
  }

  // ── Snap fallback (works over plain http) ────────────────────────────────
  let pendingSnap = null
  $('snap').onclick = () => {
    unlockAudio()
    if (videoReady()) {
      opts.attach = !opts.attach; store.set('attach', opts.attach); syncSettings()
      setStatus(opts.attach ? 'Camera view will be attached when you speak' : 'Camera view will NOT be attached', 1800)
    } else $('fileSnap').click()
  }
  $('fileSnap').onchange = async e => {
    const f = e.target.files && e.target.files[0]
    e.target.value = ''
    if (!f) return
    try {
      const bmp = await createImageBitmap(f)
      const blob = await grab(1024, 0.8, bmp)
      if (!blob) return
      if (pendingSnap) URL.revokeObjectURL(pendingSnap.url)
      pendingSnap = { blob, url: URL.createObjectURL(blob) }
      const img = $('snapPreview'); img.src = pendingSnap.url; img.classList.remove('hidden')
      $('stageEmpty').classList.add('hidden')
      $('snap').classList.add('armed')
      setStatus('Photo attached — now ask your question', 2500)
    } catch (err) { addMsg('sys', 'Could not read photo: ' + err.message) }
  }

  // ── Sending ───────────────────────────────────────────────────────────────
  let lastAttachedSig = null
  async function send(text) {
    text = (text || '').trim()
    if (!text && !pendingSnap) return
    if (!token) { showPair(); return }
    addMsg('me', text || '📷')
    const id = 'web-' + Date.now()
    let blob = null, same = false
    if (pendingSnap) {
      blob = pendingSnap.blob; pendingSnap = null
      $('snap').classList.remove('armed')
    } else if (opts.attach && videoReady()) {
      const sig = signature()
      if (lastAttachedSig && sigDiff(sig, lastAttachedSig) < 4) same = true
      else { blob = await grab(1024, 0.8); lastAttachedSig = sig }
    }
    try {
      if (blob) {
        const fd = new FormData()
        fd.append('id', id); fd.append('text', text); fd.append('source', 'web'); fd.append('image', blob, 'frame.jpg')
        const r = await fetch('/upload', { method: 'POST', headers: { Authorization: 'Bearer ' + token }, body: fd })
        if (!r.ok) {
          const j = await r.json().catch(() => ({}))
          addMsg('sys', 'Not sent: ' + (j.error || r.status))
          if (r.status === 401) { token = null; store.set('token', null); showPair('Pair again.') }
          return
        }
      } else if (wsReady) {
        ws.send(JSON.stringify({ id, text, source: 'web', same_view: same }))
      } else { addMsg('sys', 'Not connected to your Mac — not sent'); return }
      setStatus('Sent…')
    } catch (e) { addMsg('sys', 'Not sent: ' + e.message) }
  }
  textIn.addEventListener('input', () => $('send').classList.toggle('hidden', !textIn.value.trim()))
  textIn.addEventListener('keydown', e => { if (e.key === 'Enter') { unlockAudio(); send(textIn.value); textIn.value = ''; $('send').classList.add('hidden') } })
  $('send').onclick = () => { unlockAudio(); send(textIn.value); textIn.value = ''; $('send').classList.add('hidden') }

  // ── Voice in (on-device / browser speech recognition → text only) ─────────
  let rec = null, listening = false
  function startListening() {
    unlockAudio(); stopSpeaking()
    if (!SR) {
      textIn.focus()
      setStatus('Tap the mic on your keyboard to dictate', 3000)
      return
    }
    try {
      rec = new SR()
      rec.lang = navigator.language || 'en-US'
      rec.interimResults = true
      rec.continuous = false
      let finalText = ''
      rec.onresult = e => {
        let interim = ''
        for (let i = e.resultIndex; i < e.results.length; i++) {
          const r = e.results[i]
          if (r.isFinal) finalText += r[0].transcript; else interim += r[0].transcript
        }
        textIn.value = finalText + interim
      }
      rec.onerror = e => {
        if (e.error === 'not-allowed' || e.error === 'service-not-allowed') addMsg('sys', 'Speech recognition isn’t allowed here — use the keyboard mic.')
      }
      rec.onend = () => {
        listening = false; mic.classList.remove('listening')
        const t = textIn.value.trim(); textIn.value = ''; $('send').classList.add('hidden')
        if (t) send(t)
      }
      rec.start()
      listening = true; mic.classList.add('listening')
    } catch (e) { listening = false; mic.classList.remove('listening') }
  }
  mic.onclick = () => { if (listening && rec) rec.stop(); else startListening() }

  // ── Voice out ─────────────────────────────────────────────────────────────
  let audioUnlocked = false
  function unlockAudio() {
    if (audioUnlocked) return
    audioUnlocked = true
    try { player.src = 'data:audio/wav;base64,UklGRiQAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQAAAAA='; player.play().catch(() => {}) } catch {}
    try { window.speechSynthesis && speechSynthesis.speak(new SpeechSynthesisUtterance('')) } catch {}
  }
  function stopSpeaking() {
    try { player.pause() } catch {}
    try { window.speechSynthesis && speechSynthesis.cancel() } catch {}
  }
  function afterSpeak() {
    if (opts.handsFree && !listening && SR) setTimeout(startListening, 350)
  }
  function deviceVoice(text) {
    if (!window.speechSynthesis) return afterSpeak()
    const u = new SpeechSynthesisUtterance(text.slice(0, 1000))
    u.onend = afterSpeak
    speechSynthesis.cancel(); speechSynthesis.speak(u)
  }
  function speak(text, url) {
    if (!opts.voice) return afterSpeak()
    stopSpeaking()
    if (url) {
      player.src = url
      player.onended = afterSpeak
      player.play().catch(() => deviceVoice(text))
    } else deviceVoice(text)
  }

  // ── Settings ──────────────────────────────────────────────────────────────
  function syncSettings() {
    $('optLive').checked = opts.live; $('optAttach').checked = opts.attach; $('optVoice').checked = opts.voice
    $('optHandsFree').checked = opts.handsFree; $('optCam').value = opts.cam; $('optFps').value = String(opts.fps)
    $('snap').classList.toggle('armed', !!pendingSnap || (videoReady() && opts.attach))
    $('envNote').textContent = secure
      ? '🔒 Secure connection — live camera and voice are available.'
      : '⚠️ Not HTTPS: live camera and in-app voice recognition are off. Snap photos with 📷 and dictate with the keyboard mic, or open this app through Tailscale for the full experience (see SECURITY.md).'
    $('deviceNote').textContent = token ? 'Paired as “' + store.get('deviceName', 'this phone') + '”.' : ''
  }
  for (const [id, key] of [['optLive', 'live'], ['optAttach', 'attach'], ['optVoice', 'voice'], ['optHandsFree', 'handsFree']]) {
    $(id).onchange = e => { opts[key] = e.target.checked; store.set(key, opts[key]); syncSettings(); updateLiveChip() }
  }
  $('optCam').onchange = e => { opts.cam = e.target.value; store.set('cam', opts.cam); startCamera() }
  $('optFps').onchange = e => { opts.fps = Number(e.target.value); store.set('fps', opts.fps) }
  $('openSettings').onclick = () => { syncSettings(); $('settings').classList.remove('hidden') }
  $('closeSettings').onclick = () => $('settings').classList.add('hidden')
  $('settings').onclick = e => { if (e.target.id === 'settings') $('settings').classList.add('hidden') }
  $('unpair').onclick = () => {
    store.set('token', null); token = null
    try { ws && ws.close() } catch {}
    $('settings').classList.add('hidden')
    showPair('Unpaired. To revoke it fully, remove this phone on the Mac dashboard.')
  }

  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'visible') {
      if (token && (!ws || ws.readyState > 1)) connect()
      if (secure && !camStream) startCamera()
    }
  })

  // ── Boot ──────────────────────────────────────────────────────────────────
  const hash = new URLSearchParams(location.hash.slice(1))
  const code = hash.get('code')
  if (code) history.replaceState(null, '', location.pathname) // keep the code out of history
  if (code) { $('pairCode').value = code; pairWith(code) }
  else if (!token) showPair()
  else connect()
  syncSettings()
  startCamera()
  liveTick()
})()
