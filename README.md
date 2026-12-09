<h1 align="center">
<pre>
<span style="color:#FF9500">██╗   ██╗██╗███████╗██╗ ██████╗ ███╗   ██╗</span>
<span style="color:#FF9500">██║   ██║██║██╔════╝██║██╔═══██╗████╗  ██║</span>
<span style="color:#CC7700">██║   ██║██║███████╗██║██║   ██║██╔██╗ ██║</span>
<span style="color:#CC7700">╚██╗ ██╔╝██║╚════██║██║██║   ██║██║╚██╗██║</span>
<span style="color:#FFB74D"> ╚████╔╝ ██║███████║██║╚██████╔╝██║ ╚████║</span>
<span style="color:#FFB74D">  ╚═══╝  ╚═╝╚══════╝╚═╝ ╚═════╝ ╚═╝  ╚═══╝</span>

<span style="color:#FF9500"> ██████╗██╗      █████╗ ██╗   ██╗██████╗ ███████╗</span>
<span style="color:#FF9500">██╔════╝██║     ██╔══██╗██║   ██║██╔══██╗██╔════╝</span>
<span style="color:#CC7700">██║     ██║     ███████║██║   ██║██║  ██║█████╗  </span>
<span style="color:#CC7700">██║     ██║     ██╔══██║██║   ██║██║  ██║██╔══╝  </span>
<span style="color:#FFB74D">╚██████╗███████╗██║  ██║╚██████╔╝██████╔╝███████╗</span>
<span style="color:#FFB74D"> ╚═════╝╚══════╝╚═╝  ╚═╝ ╚═════╝ ╚═════╝ ╚══════╝</span>
</pre>
</h1>

<p align="center">
<b>Let Claude see the world through your eyes</b><br>
<sub>Built by <a href="https://github.com/mrdulasolutions">@mrdulasolutions</a></sub>
</p>

<p align="center">
<img src="https://img.shields.io/badge/Channel_Mode-Claude_Code_Direct-FF9500?style=flat-square&logo=anthropic&logoColor=white" />
<img src="https://img.shields.io/badge/iPhone-1080p_@_30fps-FF9500?style=flat-square&logo=apple&logoColor=white" />
<img src="https://img.shields.io/badge/Ray--Ban_Meta-720p_@_30fps-FF9500?style=flat-square&logo=meta&logoColor=white" />
<img src="https://img.shields.io/badge/TTS-ElevenLabs_Flash-FF9500?style=flat-square" />
</p>

---

**VisionClaude** turns your phone or Meta AI glasses (Ray-Ban Meta, Oakley Meta HSTN, Oakley Meta Vanguard, Meta Ray-Ban Display) into Claude's eyes and ears. Your phone connects to your Claude Code session on your Mac. Speak naturally, and Claude sees what you see, can review the last couple of minutes of video, watches for things you ask about, replies by voice, and can use **all** your MCP tools and skills.

```
Glasses / phone  ──►  Channel server (Mac)                    ──►  Claude Code
 camera + mic         • pairs devices, checks every token          reply · look · recent_video
 speech → text        • keeps ~2 min of *keyframes* only            watch_for · send_status
 low-res live feed    • scene-change detection (no tokens)          + ALL your MCP tools
                      • downscales stills, drops duplicates
```

Two phone apps are included:

| | **Phone web app** (new) | **Native iOS app** |
|---|---|---|
| Install | Scan a QR code → Add to Home Screen | Build in Xcode, USB to iPhone |
| Phones | iPhone or Android | iPhone |
| Glasses camera | — (glasses work as mic + speaker) | ✅ via Meta Device Access Toolkit 1.1 |
| Live video, look, watch | ✅ (needs HTTPS → Tailscale) | ✅ |

## Quick Start

### 1. Start the channel on your Mac

```bash
git clone https://github.com/mrdulasolutions/visionclaude.git
cd visionclaude
cp .claude/settings.example.json .claude/settings.local.json   # safe auto-approvals
claude --dangerously-load-development-channels "server:visionclaude"
```

The repo's `.mcp.json` registers the server. On first run `bun install` pulls in `sharp` (image processing). The dashboard opens at **http://localhost:18790**. It only works on the Mac itself.

### 2. Recommended: HTTPS + away-from-home access with Tailscale

Install [Tailscale](https://tailscale.com) on the Mac and your phone, then:

```bash
tailscale serve --bg 18790
VISIONCLAUDE_BIND=127.0.0.1 claude --dangerously-load-development-channels "server:visionclaude"
```

Your phone now reaches the Mac at `https://<your-mac>.<tailnet>.ts.net` from anywhere: Wi-Fi, cellular, a shoot location. Traffic is encrypted, and nothing on your local network can reach the server. The web app needs HTTPS for the live camera and in-browser voice recognition. Without it, the web app falls back to snapping photos and keyboard dictation.

### 3a. Phone web app

On the dashboard, press **Pair a phone** and scan the QR code. In Safari, tap **Share → Add to Home Screen**. Each phone gets its own key, which you can revoke on the dashboard.

### 3b. Native iOS app (needed for the glasses camera)

Requires Xcode 26.4+ (Meta's toolkit needs Swift 6.3). The Xcode project is generated from `ClaudeVision/ios/project.yml`:

```bash
brew install xcodegen
cd ClaudeVision/ios && xcodegen generate && open ClaudeVision.xcodeproj
```

In Xcode, choose your Team under **Signing & Capabilities** and run on your iPhone. `./setup.sh` does the same steps interactively.

**No glasses yet? No problem.** The app includes **simulated glasses** (Meta's MockDeviceKit). It's on by default in the iOS Simulator; on a phone, turn it on in **Settings → Meta Glasses → Simulated glasses** and pick Oakley Meta Vanguard, HSTN, Ray-Ban Meta or Ray-Ban Display. The full glasses pipeline (session, live stream, photo capture, `look`, `recent_video`) then runs on a test feed.

**CI:** every push that touches `ClaudeVision/ios` builds the app on a GitHub-hosted Mac (`macos-26`), unsigned, and runs the unit tests on the iOS Simulator against simulated Oakley and Ray-Ban glasses (`.github/workflows/ios.yml`). Build summaries are published to the `ci-logs` branch.

In the app, go to **Settings** and set **Host** to your Mac's `.ts.net` name (the app switches to HTTPS automatically) or its Wi-Fi IP, **Port** to `18790`, and **Channel Token** to the token shown on the dashboard. Then see [Meta glasses](#meta-glasses-ray-ban--oakley) below.

### 4. Talk

- *"What am I looking at?"*: Claude reads the frame from the moment you spoke.
- *"Look closer at that label."*: `look` grabs a fresh full-resolution still.
- *"What did that sign say a few seconds ago?"*: `recent_video` builds a storyboard of the last N seconds.
- *"Tell me when the 38 bus shows up."*: `watch_for` wakes Claude only when the scene changes.
- *"Email this to my team."*: any MCP tool you have connected.

---

## How Claude sees video efficiently

Claude reads images, not video streams. VisionClaude turns a stream into the fewest useful images:

| Step | Where | Cost to Claude |
|---|---|---|
| Speech → text (on the phone; glasses mic over Bluetooth) | phone | text only |
| Live feed at ~1 fps, 640px, sent **only when the scene changed** (or every 5 s) | phone → Mac | 0 tokens |
| 16×16 fingerprint per frame → keep only **keyframes**, rolling 2-minute window | Mac | 0 tokens |
| Still attached to each question, downscaled to 1024px; reused if the view didn't change | Mac | read only if the question is visual |
| `recent_video`: up to 16 keyframes packed into **one** labeled storyboard image | Mac | ~1 image for many seconds |
| `look`: fresh full-res still (glasses use the hardware photo capture) | glasses/phone | 1 image, on demand |
| `watch_for`: server watches; Claude is woken only on change (5 s cooldown, max 20 checks) | Mac | 1 image per real change |

The iOS app's long per-mode system prompt is sent once per mode change instead of with every sentence.

Tunables (environment variables): `VISIONCLAUDE_MAX_IMAGE_EDGE` (1024), `VISIONCLAUDE_IMAGE_QUALITY` (72), `VISIONCLAUDE_RETENTION_HOURS` (24), `VISIONCLAUDE_RATE_LIMIT` (30 messages/min), `VISIONCLAUDE_SHARE_DIRS`, `VISIONCLAUDE_BIND`, `VISIONCLAUDE_PORT`.

## Security

See **[SECURITY.md](SECURITY.md)**. In short:

- Each phone pairs with a single-use code that expires in 5 minutes and gets its own revocable key. Admin functions (token, pairing, TTS key, iMessage) only answer to the Mac's own browser.
- Text inside images is treated as data. Claude is told never to act on instructions it reads in the camera view.
- Files Claude sends to your phone must come from Desktop, Documents, Downloads, Pictures or Movies. Hidden folders like `~/.ssh` and `.env` files are refused.
- Camera frames and audio files are deleted after 24 hours. Upload size, message rate and failed logins are all limited.
- **Don't** run with `bypassPermissions`. Use `.claude/settings.example.json`, which auto-approves only VisionClaude's own tools, so email, file and shell actions still ask you first.

---

## Gateway Mode (Alternative)

If you don't use Claude Code, the standalone gateway server works with just an Anthropic API key:

```bash
cd ClaudeVision/server
cp .env.example .env        # Add your ANTHROPIC_API_KEY
npm install && npm run build && npm start
```

Gateway Mode auto-discovers MCP servers from your Claude Desktop config and skills from your local repos. It uses the Claude API directly instead of going through Claude Code.

### Adding MCP Servers (Gateway Mode)

Edit `~/Library/Application Support/Claude/claude_desktop_config.json`:

**Local server:**
```json
{
  "mcpServers": {
    "slack": {
      "command": "npx",
      "args": ["-y", "@anthropic/mcp-slack"],
      "env": { "SLACK_BOT_TOKEN": "xoxb-your-token" }
    }
  }
}
```

**Remote server:**
```json
{
  "mcpServers": {
    "paysponge": {
      "url": "https://api.wallet.paysponge.com/mcp",
      "headers": { "Authorization": "Bearer your-api-key" }
    }
  }
}
```

Restart the gateway after changes: `lsof -ti:18790 | xargs kill -9 && npm start`

---

## Meta glasses (Ray-Ban & Oakley)

The native app uses the **Meta Wearables Device Access Toolkit 1.1**. One integration supports **Ray-Ban Meta (Gen 1 & 2), Oakley Meta HSTN, Oakley Meta Vanguard and Meta Ray-Ban Display**. The app shows which model is connected.

1. Install the **Meta AI** app and pair your glasses.
2. Turn on **Developer Mode**: Meta AI → Devices → your glasses → Settings → Developer Mode. Update the glasses firmware if asked.
3. With Developer Mode on, nothing else is needed: `META_APP_ID` is `0` in `project.yml`, which tells the toolkit to skip attestation. To distribute to other people later, register at [wearables.developer.meta.com](https://wearables.developer.meta.com) and set `META_APP_ID` and `CLIENT_TOKEN` in `project.yml` to your app's values.
4. In Xcode, set your Team. Glasses video goes over **Bluetooth**, which works with a free Apple account (Personal Team). Meta's default Wi-Fi route makes the phone join the glasses' own Wi-Fi network. That needs Apple's Hotspot Configuration entitlement, which free accounts can't have, and without it the stream fails with `deviceNotConnected`. On a paid account you can switch to Wi-Fi for more bandwidth (see the comment in `Info.plist`).
5. In VisionClaude, go to Settings → **Connect Glasses via Meta AI** → Approve, then set Camera Source to **Meta Glasses**.
6. Leave **Live video to Claude** on so `recent_video`, `look` and `watch_for` work.

Settings → Meta Glasses → **Video quality**: *Sharp* (720×1280 at 7 fps, the default) gives Claude the most detail. Bluetooth bandwidth is fixed, so fewer frames per second leaves more detail in each one. *Balanced* (720×1280 at 15 fps) is smoother, and *Light* (504×896 at 15 fps) is the most reliable. **Glasses microphone** (on by default): with glasses video on, the mic audio comes *inside* the video stream through Meta's experimental audio streaming. It needs microphone permission, which Meta AI asks for once. The separate Bluetooth hands-free link stalled the video in testing, so it's used only when the camera source is the iPhone. If no glasses audio arrives, speech recognition falls back to the iPhone mic. **Play replies through glasses** (on by default) sends Claude's voice to the glasses' speakers over regular Bluetooth audio. Turn it off to use the iPhone speaker.

### Pictures only when you ask

By default (Settings → **Only take pictures when asked**), Claude gets a picture only when your words ask for one: "take a picture", "what am I looking at", "read this", "what's this". With the glasses, that's a full-resolution photo from the glasses camera, and you hear a shutter sound when it's taken. Other questions go to Claude as text only, and no live video goes to the Mac. Turn the setting off to send a picture with every question, plus the live feed.

### Hands-free start (phone stays in your pocket)

Once a session is running, VisionClaude keeps working with the phone locked: the mic stays on between turns, so iOS keeps the app running, and the glasses' HEVC video keeps streaming in the background. Two ways to start a session without touching the app:

- **"Hey Siri, start VisionClaude"**, or put it on the **Action Button** (Settings → Action Button → Shortcut → VisionClaude → Start VisionClaude). Works out of the box.
- **"Hey Meta, start VisionClaude"** on the glasses. Meta AI opens the app, which answers the launch, connects to Claude, starts the glasses camera and says "VisionClaude is on". Meta AI only knows the phrase once the app is set up in the [Wearables Developer Center](https://wearables.developer.meta.com):
  1. Create an app with your bundle identifier (`com.cesarmanza.visionclaude` on this fork). Its **app name is the spoken keyword**: name it VisionClaude, and avoid "AI" in it (Meta says that hurts recognition).
  2. Under **Experimental capabilities**, turn on **Voice Invocation** and save.
  3. Create a new version and assign it to a **testing release channel** that includes your Meta account. Experimental capabilities can't go to production channels.
  4. Put the app's ID and client token in `project.yml` (`META_APP_ID`, `CLIENT_TOKEN`), regenerate and rebuild, then connect the glasses again from Settings.

  Settings → Meta Glasses shows whether the app is listening for the phrase. With simulated glasses on, **Simulate "Hey Meta, start VisionClaude"** runs the whole flow without hardware.

By using the Wearables Device Access Toolkit, you agree to the [Meta Wearables Developer Terms](https://wearables.developer.meta.com/terms) and [Acceptable Use Policy](https://wearables.developer.meta.com/acceptable-use-policy).

---

## ElevenLabs Voices

Configure via the web dashboard (http://localhost:18790) or iOS app Settings.

| Voice | Style | Gender |
|---|---|---|
| Rachel | Calm & warm | Female |
| Drew | Well-rounded | Male |
| Clyde | Deep & strong | Male |
| Paul | Ground news | Male |
| Domi | Assertive | Female |
| Dave | British conversational | Male |
| Fin | Irish | Male |
| Sarah | Soft & young | Female |
| Antoni | Well-rounded | Male |
| Elli | Young & emotional | Female |

Uses `eleven_flash_v2_5` model for lowest latency.

---

## Architecture

```
ClaudeVision/
├── channel/                    # Channel Mode (recommended)
│   ├── server.ts               # MCP channel, auth/pairing, video keyframes, tools
│   ├── status.html             # Mac-only dashboard (pairing, devices, TTS)
│   ├── app/                    # Phone web app (PWA) served at /app
│   ├── vendor/qrcode.js        # QR codes for pairing (MIT)
│   └── package.json
├── server/                     # Gateway Mode (standalone alternative)
│   ├── src/
│   │   ├── index.ts            # Express + branded ASCII console
│   │   ├── claude-client.ts    # Claude API + vision + tool loop
│   │   ├── mcp-manager.ts      # MCP server lifecycle (stdio + remote)
│   │   ├── skill-loader.ts     # SKILL.md auto-discovery
│   │   └── routes/             # REST endpoints
│   └── skills/                 # Built-in skills
├── ios/                        # iOS app (Swift/SwiftUI)
│   ├── Models/                 # Config, API types
│   ├── Services/               # Camera, speech, Ray-Ban, bridge
│   ├── ViewModels/             # Session orchestrator
│   └── Views/                  # UI (Apple HIG design)
├── setup.sh                    # Interactive installer
├── LICENSE                     # MIT
├── CONTRIBUTING.md
└── CODE_OF_CONDUCT.md
```

---

## License

MIT

## Disclaimer

This project is not affiliated with, endorsed by, or officially connected to Anthropic, PBC, Meta Platforms, Inc., or ElevenLabs, Inc. Claude is a trademark of Anthropic. Meta, Ray-Ban Meta, Oakley Meta and the Meta Wearables Device Access Toolkit are trademarks of Meta Platforms, Inc. or their respective owners. ElevenLabs is a trademark of ElevenLabs, Inc.

---

<p align="center">
Built by <a href="https://github.com/mrdulasolutions">@mrdulasolutions</a>
</p>
