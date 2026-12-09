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

## Not changed
- Gateway Mode (`ClaudeVision/server`) is untouched.
- The iOS Swift changes were written against the SDK 1.1 interface files and Meta's official guides, but **have not been compiled here** (no Xcode in this environment). Build in Xcode and expect possibly a small fix or two.
