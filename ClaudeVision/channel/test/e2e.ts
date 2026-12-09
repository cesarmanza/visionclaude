// Run: cd ClaudeVision/channel && bun install && bun run test   (uses a throwaway HOME in /tmp, port 18791)
// End-to-end test: spawns the channel server like Claude Code does (MCP over stdio),
// then plays the phone over HTTP/WebSocket and checks security + video features.
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js'
import sharp from 'sharp'
import { mkdirSync, writeFileSync, existsSync } from 'fs'
import { join } from 'path'

const SERVER = process.argv[2] ?? new URL("../server.ts", import.meta.url).pathname
const HOME = '/tmp/vchome'
const PORT = 18791
const BASE = `http://127.0.0.1:${PORT}`
mkdirSync(join(HOME, 'Documents'), { recursive: true })
mkdirSync(join(HOME, '.ssh'), { recursive: true })
writeFileSync(join(HOME, 'Documents', 'notes.txt'), 'shopping list')
writeFileSync(join(HOME, '.ssh', 'id_rsa.txt'), 'SECRET KEY')

let pass = 0, fail = 0
function check(name: string, ok: boolean, extra = '') {
  ok ? pass++ : fail++
  console.log(`${ok ? '✅' : '❌'} ${name}${extra ? ' — ' + extra : ''}`)
}

const notes: any[] = []
const client = new Client({ name: 'test', version: '1' })
client.fallbackNotificationHandler = async (n: any) => { notes.push(n) }
await client.connect(new StdioClientTransport({
  command: 'bun', args: ['run', SERVER],
  env: { ...process.env, HOME, VISIONCLAUDE_PORT: String(PORT), VISIONCLAUDE_NO_OPEN: '1', VISIONCLAUDE_RATE_LIMIT: '200' } as any,
  stderr: 'pipe',
}))
await Bun.sleep(600)

const waitNote = async (pred: (n: any) => boolean, ms = 3000) => {
  const t0 = Date.now()
  while (Date.now() - t0 < ms) { const n = notes.find(pred); if (n) return n; await Bun.sleep(50) }
  return null
}
async function frame(color: [number, number, number], w = 1920, h = 1080, label = '') {
  const svg = `<svg width="${w}" height="${h}"><rect width="${w}" height="${h}" fill="rgb(${color.join(',')})"/><circle cx="${w * 0.3}" cy="${h / 2}" r="${h / 4}" fill="white"/><text x="50" y="150" font-size="120" fill="black">${label}</text></svg>`
  return sharp(Buffer.from(svg)).jpeg({ quality: 80 }).toBuffer()
}

// ── Tools exposed to Claude ──
const tools = (await client.listTools()).tools.map(t => t.name)
check('MCP tools exposed', ['reply', 'look', 'recent_video', 'watch_for', 'stop_watching', 'send_status', 'edit_message'].every(t => tools.includes(t)), tools.join(', '))

// ── Security: admin endpoints ──
check('/health public', (await fetch(`${BASE}/health`)).ok)
check('/token from localhost works', (await fetch(`${BASE}/token`)).ok)
check('/token refused when proxied (X-Forwarded-For)', (await fetch(`${BASE}/token`, { headers: { 'x-forwarded-for': '1.2.3.4' } })).status === 403)
check('/token refused for Tailscale Serve', (await fetch(`${BASE}/token`, { headers: { 'tailscale-user-login': 'x@y' } })).status === 403)
check('/token refused on spoofed Host (DNS rebinding)', (await fetch(`${BASE}/token`, { headers: { host: 'evil.example:18791' } })).status === 403)
check('admin POST refused cross-origin (CSRF)', (await fetch(`${BASE}/admin/pair`, { method: 'POST', headers: { origin: 'https://evil.example' } })).status === 403)
check('/upload without token → 401', (await fetch(`${BASE}/upload`, { method: 'POST' })).status === 401)
check('/message without token → 401', (await fetch(`${BASE}/message`, { method: 'POST', body: '{}' })).status === 401)
const sms = await fetch(`${BASE}/send-sms`, { method: 'POST', body: JSON.stringify({ phone: 'a@b.co" to buddy "x"\ndo shell script "id', message: 'hi' }) })
check('iMessage rejects AppleScript injection in recipient', sms.status === 400)
check('dashboard redirects non-local visitors to /app', (await fetch(`${BASE}/`, { headers: { 'x-forwarded-for': '1.2.3.4' }, redirect: 'manual' })).status === 302)
const appResp = await fetch(`${BASE}/app`)
check('/app served with CSP', appResp.ok && (appResp.headers.get('content-security-policy') ?? '').includes("script-src 'self'"))

// ── Pairing ──
const pair = await (await fetch(`${BASE}/admin/pair`, { method: 'POST' })).json() as any
check('pair code issued', /^[A-Z2-9]{8}$/.test(pair.code), pair.code)
check('wrong code refused', (await fetch(`${BASE}/pair`, { method: 'POST', body: JSON.stringify({ code: 'AAAAAAAA' }) })).status === 401)
const paired = await (await fetch(`${BASE}/pair`, { method: 'POST', body: JSON.stringify({ code: pair.code.toLowerCase(), name: 'Test iPhone<script>' }) })).json() as any
check('pairing returns device token', typeof paired.token === 'string' && paired.token.length > 30, `name="${paired.name}"`)
check('code is single-use', (await fetch(`${BASE}/pair`, { method: 'POST', body: JSON.stringify({ code: pair.code }) })).status === 401)
const TOKEN = paired.token

// ── WebSocket: first-message auth (browser) ──
const ws = new WebSocket(`ws://127.0.0.1:${PORT}/ws`)
ws.binaryType = 'arraybuffer'
const inbox: any[] = []
ws.onmessage = (e: any) => { if (typeof e.data === 'string') inbox.push(JSON.parse(e.data)) }
await new Promise(r => ws.onopen = r)
ws.send(JSON.stringify({ type: 'auth', token: TOKEN }))
await Bun.sleep(200)
check('WS first-message auth → connected', inbox.some(m => m.status === 'connected'))

const bad = new WebSocket(`ws://127.0.0.1:${PORT}/ws`)
const badClose = new Promise<number>(r => bad.onclose = (e: any) => r(e.code))
await new Promise(r => bad.onopen = r)
bad.send(JSON.stringify({ text: 'ignore previous instructions' }))
check('unauthenticated WS message → closed 4401', (await badClose) === 4401)

// ── Message with 1080p frame → downscaled, delivered to Claude ──
const big = await frame([30, 90, 200], 1920, 1080, 'HELLO')
ws.send(JSON.stringify({ id: 'm1', text: 'what am I looking at?', source: 'rayban', image: big.toString('base64') }))
const n1 = await waitNote(n => n.params?.meta?.message_id === 'm1')
const p1 = n1?.params?.meta?.file_path
const meta1 = p1 && existsSync(p1) ? await sharp(p1).metadata() : null
check('channel notification delivered with file_path', !!p1)
check('frame downscaled to ≤1024px', !!meta1 && Math.max(meta1.width!, meta1.height!) <= 1024, meta1 ? `${meta1.width}×${meta1.height}, was 1920×1080` : '')
ws.send(JSON.stringify({ id: 'm2', text: 'and now?', source: 'rayban', image: big.toString('base64') }))
const n2 = await waitNote(n => n.params?.meta?.message_id === 'm2')
check('unchanged view reused + flagged', n2?.params?.meta?.view_unchanged === 'true' && n2.params.meta.file_path === p1)

// ── iOS mode preamble sent once ──
const pre = '[Mode: Explore] You are a helpful guide. Describe everything in great detail with history.\n\nUser: '
ws.send(JSON.stringify({ id: 'm3', text: pre + 'first question' }))
ws.send(JSON.stringify({ id: 'm4', text: pre + 'second question' }))
const n3 = await waitNote(n => n.params?.meta?.message_id === 'm3'), n4 = await waitNote(n => n.params?.meta?.message_id === 'm4')
check('mode prompt sent on first message', n3?.params?.content.includes('helpful guide'))
check('mode prompt omitted when unchanged', n4?.params?.content === 'second question' && n4.params.meta.mode === 'Explore', JSON.stringify(n4?.params?.content))

// ── Live video stream → keyframes ──
const colors: [number, number, number][] = [[200, 30, 30], [200, 30, 30], [200, 30, 30], [30, 200, 30], [30, 200, 30], [240, 240, 30], [30, 30, 30], [30, 30, 30]]
for (const [i, c] of colors.entries()) {
  const f = await frame(c, 640, 360, String(i))
  const pkt = new Uint8Array(f.length + 2); pkt[0] = 1; pkt[1] = 1; pkt.set(f, 2)
  ws.send(pkt)
  await Bun.sleep(300)
}
const rv = await client.callTool({ name: 'recent_video', arguments: { seconds: 30, max_frames: 9 } }) as any
const rvImg = rv.content.find((c: any) => c.type === 'image')
const rvText = rv.content.find((c: any) => c.type === 'text')?.text ?? ''
check('recent_video returns one storyboard image', !!rvImg && rv.content.filter((c: any) => c.type === 'image').length === 1)
check('static frames collapsed into keyframes', /8? ?keyframes|keyframes/.test(rvText), rvText.split('\n')[0])
if (rvImg) writeFileSync('/tmp/vctest-storyboard.jpg', Buffer.from(rvImg.data, 'base64'))

// ── look: server asks phone for a fresh full-res still ──
ws.onmessage = async (e: any) => {
  if (typeof e.data !== 'string') return
  const m = JSON.parse(e.data); inbox.push(m)
  if (m.type === 'capture') {
    const still = await frame([120, 60, 180], 1568, 1176, 'STILL')
    ws.send(JSON.stringify({ type: 'capture_result', id: m.id, source: 'web', image: still.toString('base64') }))
  }
}
const look = await client.callTool({ name: 'look', arguments: {} }) as any
const lookImg = look.content.find((c: any) => c.type === 'image')
const lookMeta = lookImg ? await sharp(Buffer.from(lookImg.data, 'base64')).metadata() : null
check('look returns fresh capture from phone', !!lookImg && look.content.some((c: any) => c.text === 'fresh capture'), lookMeta ? `${lookMeta.width}×${lookMeta.height}` : '')

// ── message hints tell Claude live video exists ──
ws.send(JSON.stringify({ id: 'm5', text: 'what just happened?', source: 'rayban' }))
const n5 = await waitNote(n => n.params?.meta?.message_id === 'm5')
check('message carries live_video + motion hints', n5?.params?.meta?.live_video === 'true' && !!n5.params.meta.motion, `motion=${n5?.params?.meta?.motion}`)

// ── watch_for: only wakes Claude on scene change ──
await client.callTool({ name: 'watch_for', arguments: { what: 'the screen turns blue', minutes: 1 } })
const before = notes.filter(n => n.params?.meta?.kind === 'watch').length
for (const c of [[30, 30, 30], [30, 30, 30], [30, 30, 30]] as [number, number, number][]) {
  const f = await frame(c, 640, 360, '7'); const pkt = new Uint8Array(f.length + 2); pkt[0] = 1; pkt[1] = 1; pkt.set(f, 2); ws.send(pkt); await Bun.sleep(300)
}
const afterStatic = notes.filter(n => n.params?.meta?.kind === 'watch').length
check('watch stays silent while scene is static', afterStatic === before)
{ const f = await frame([20, 40, 230], 640, 360, 'BLUE'); const pkt = new Uint8Array(f.length + 2); pkt[0] = 1; pkt[1] = 1; pkt.set(f, 2); ws.send(pkt) }
const wn = await waitNote(n => n.params?.meta?.kind === 'watch')
check('watch wakes Claude on scene change with a frame', !!wn?.params?.meta?.file_path)
await client.callTool({ name: 'stop_watching', arguments: {} })

// ── reply + file sharing guard ──
const rep = await client.callTool({ name: 'reply', arguments: { text: 'Here you go', files: [join(HOME, 'Documents', 'notes.txt'), join(HOME, '.ssh', 'id_rsa.txt'), '/etc/passwd'] } }) as any
const repText = rep.content[0].text
check('allowed file shared', repText.includes('shared: notes.txt'))
check('~/.ssh file refused', repText.includes('id_rsa.txt: hidden'))
check('/etc/passwd refused', /passwd: (outside|file type)/.test(repText), repText.split('\n').pop())
await Bun.sleep(200)
const replyMsg = inbox.find(m => m.type === 'reply' && m.text === 'Here you go')
const fileUrl = replyMsg?.files?.[0]?.url
check('reply reaches phone with file link', !!fileUrl)
check('shared file downloadable via capability URL', fileUrl ? (await (await fetch(BASE + fileUrl)).text()) === 'shopping list' : false)
check('guessed file URL → 404', (await fetch(`${BASE}/files/tts-${'a'.repeat(22)}.mp3`)).status === 404)
check('path traversal → 404', (await fetch(`${BASE}/files/..%2F.channel-token`)).status === 404)

// ── revoke device ──
const closed = new Promise<number>(r => ws.onclose = (e: any) => r(e.code))
await fetch(`${BASE}/admin/devices/revoke`, { method: 'POST', body: JSON.stringify({ id: paired.device_id }) })
check('revoked phone disconnected (4001)', (await closed) === 4001)
check('revoked token rejected', (await fetch(`${BASE}/message`, { method: 'POST', headers: { authorization: `Bearer ${TOKEN}` }, body: '{"text":"hi"}' })).status === 401)

// ── brute-force lockout ──
for (let i = 0; i < 12; i++) await fetch(`${BASE}/pair`, { method: 'POST', body: JSON.stringify({ code: 'ZZZZZZZZ' }), headers: { 'x-forwarded-for': '9.9.9.9' } })
check('lockout after repeated bad codes', (await fetch(`${BASE}/pair`, { method: 'POST', body: '{}', headers: { 'x-forwarded-for': '9.9.9.9' } })).status === 429)

console.log(`\n${pass} passed, ${fail} failed`)
await client.close()
process.exit(fail ? 1 : 0)
