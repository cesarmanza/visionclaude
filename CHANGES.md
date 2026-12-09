# VisionClaude 2.0: what changed

## Video that Claude can actually use
- **Live feed**: the phone (iOS app or web app) streams ~1 fps, 640px frames over the WebSocket as binary messages, sending only when the scene changed.
- **Keyframe buffer** on the Mac: 16×16 fingerprints drop near-duplicate frames, keeping a rolling 2-minute window. No tokens are spent until Claude asks.
- New MCP tools:
  - `look`: fresh full-resolution still. On glasses it uses the hardware photo capture. Falls back to the live frame.
  - `recent_video`: last N seconds as **one** labeled storyboard image (up to 16 keyframes, chosen where the scene changed most).
  - `watch_for` / `stop_watching`: server-side change detection wakes Claude only on real changes (5 s cooldown, 20-check cap, 10-minute max).
  - `send_status`: progress line on the phone during slow tool work.
- Messages carry `live_video` and `motion` hints so Claude knows when `recent_video` is worth calling.

## Efficiency
- Stills downscaled to 1024px server-side (1920×1080 → 1024×576), about 60% fewer image tokens.
- Unchanged view is reused (`view_unchanged="true"`) instead of saving or reading a duplicate.
- The iOS app's per-mode system prompt is sent once per mode change, not with every utterance.
- Claude reads the frame only when the question is visual.
- ElevenLabs TTS has a 6 s timeout so a slow voice never blocks the text reply. Long text is capped for speech.

## Meta glasses (Ray-Ban & Oakley)
- Ported the iOS glasses code from the 0.5 SDK API (which no longer builds against current releases) to **Meta Wearables Device Access Toolkit 1.1**: DeviceSession → addCamera → stream.
- Supports **Ray-Ban Meta, Oakley Meta HSTN, Oakley Meta Vanguard, Meta Ray-Ban Display** and shows the connected model.
- 15 fps stream (battery and heat), hardware photo capture for `look`, firmware-update prompt handling.
- Added the Hotspot Configuration entitlement and `_bonjour._tcp`, which the toolkit requires for Wi-Fi video.

## Pictures only when you ask (new, default)

- Questions carry a picture only when they ask for one ("take a picture", "what am I looking at", "read this", "what's this"…). With the glasses that's a full-resolution photo, with a shutter sound when it lands; the app waits up to 8 s for it, then falls back to the latest video frame. Other questions go as text, and the live feed to the Mac is off. A setting switches back to a picture with every question.
- Without a picture, the message tells Claude it can take one with `look`. On a `look` request the phone answers within 2 s (the photo if it's ready, otherwise the latest frame), before the Mac's 2.5 s timeout.

## Hands-free start (new)

- "Hey Meta, start VisionClaude" opens the app and starts a session with no taps, through the toolkit's Voice Invocations. It needs the app set up in the Wearables Developer Center (README → Hands-free start).
- "Hey Siri, start VisionClaude" and an Action Button shortcut do the same without any Meta setup.
- Sessions keep running with the phone locked. The mic stays on between turns so iOS doesn't suspend the app, remote voice replies no longer switch the audio session out of recording, and glasses frames are converted on the CPU, because GPU work isn't allowed in the background.
- Fixed: a cancelled speech recognition could stop the one that replaced it.

## Glasses video on free Apple accounts

- Real glasses video never reached the app: Meta's default Wi-Fi route needs Apple's Hotspot Configuration entitlement, which a Personal Team can't have, so the stream failed with `deviceNotConnected` and the app quietly fell back to the iPhone camera. Video now goes over Bluetooth, which needs no entitlement.
- New **Video quality** setting (Sharp 720×1280 at 7 fps by default, Balanced, Light), applied right away.
- **Glasses microphone** now uses the audio carried in the glasses video stream (16 kHz PCM, Meta's experimental audio streaming) instead of the Bluetooth hands-free link, which stalled the video. Speech recognition converts both glasses and iPhone audio to 16 kHz mono, so it falls back to the iPhone mic within a second if glasses audio stops.
- **Play replies through glasses** setting (on by default). Replies used to come out of the phone because the voice-chat audio mode wouldn't route to the glasses' speakers; it now uses the standard mode with Bluetooth audio allowed.
- Live frames to the Mac are now 768 px at JPEG quality 0.75, up from 640 px at 0.6. The Mac keeps anything up to 800 px without re-encoding.
- Questions asked with the glasses on now carry a full-resolution glasses **photo**, taken the moment you start speaking, so it's usually ready when you finish. If it isn't ready within 1.5 s, the latest video frame goes instead. Bluetooth video tops out around 504×896 (the SDK lowers the resolution on its own), so the photos are much sharper.
- The glasses preview shows the whole frame (aspect fit) instead of cropping its sides, so you see exactly what Claude sees.

## Phone web app (new)
- Served at `/app`; installable to the home screen on iPhone or Android. Live camera, voice in (browser speech recognition), voice out (ElevenLabs or device voice), hands-free mode, file links.
- QR-code pairing from the Mac dashboard. Each phone gets its own revocable key.
- Works without HTTPS in photo-snap mode. With Tailscale Serve it gets full live video and works away from home.

## Security fixes (see SECURITY.md)
- **Critical**: the master token could be read by anyone on the Wi-Fi by sending `Host: localhost` to `/token`. Now requires a real loopback connection, a localhost Host header, no proxy headers and a same-origin check.
- **Critical**: AppleScript injection in `/send-sms` (recipient not escaped → `do shell script`). Arguments are now passed as argv, and the endpoint is Mac-only.
- **High**: `reply` could copy any file on the Mac (e.g., `~/.ssh`) to the phone, so a prompt-injected image could exfiltrate secrets. Shares are now restricted to allowed folders, with no hidden paths, a type allowlist and a size cap.
- **High**: the repo committed the author's `.claude/settings.local.json` (dozens of pre-approved shell commands, auto-enabled MCP servers, a live API key). Removed and gitignored; a safe `settings.example.json` was added.
- `/files/*` was served without auth under guessable timestamp names. Names are now random 128-bit, with strict validation.
- Token in WebSocket URLs removed (iOS now uses the header only). Constant-time token comparison; tokens are 256-bit.
- Size limits, per-device rate limits, auth-failure lockouts (per forwarded client behind Tailscale), image validation, 24 h retention cleanup, owner-only file permissions.
- ElevenLabs key input is validated (no `.env` injection) and stored 0600.
- `/upload` and `/message` no longer accept unauthenticated requests from localhost.
- CSP, nosniff, no-referrer and frame-deny headers. Bonus: the master token is no longer printed to logs.
- Hardcoded `/Users/mrdulasolutions/...` paths and the default host `MR-DULA-SOLUTIONS.local` replaced.

## iOS build (verified on a real Mac build machine)
- **Continuous build on GitHub Actions** (`.github/workflows/ios.yml`, `macos-26` runner, Xcode 26.6): XcodeGen → unsigned iPhone build → unit tests on the iOS Simulator. Summaries go to the `ci-logs` branch. Status: **build succeeded, 6/6 tests passing**.
- **Simulated glasses** via Meta's MockDeviceKit: on by default in the Simulator, a toggle and model picker in Settings on a phone. Tests stream from a simulated Oakley Meta Vanguard and Ray-Ban Meta and take a photo.
- **HEVC glasses stream** with an on-device VideoToolbox decoder. It uses less Wi-Fi than raw frames and keeps streaming while the app is in the background.
- **Fixes found by building for real:** the app crashed if Meta's SDK failed to start (now it shows an error instead); camera permission is now checked after the session starts, in Meta's documented order; the app waits for the glasses to appear before opening a session.
- **Meta's iOS setup, followed exactly:** Bluetooth LE + Wi-Fi keys, `bluetooth-central` and `processing` background modes, Wi-Fi Information and Hotspot entitlements, the legacy Bluetooth Classic accessory entries removed, `META_APP_ID = 0` (Developer Mode, so the original author's Meta app ID is no longer needed), iOS 17.2+.
- `ClaudeVision.xcodeproj` is generated from `project.yml` and no longer committed.

## Not changed
- Gateway Mode (`ClaudeVision/server`) is untouched.
- Installing on your own iPhone still needs Xcode on your Mac and your Apple ID as the signing team (CI builds are unsigned).
