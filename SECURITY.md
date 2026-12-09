# VisionClaude security model

VisionClaude connects a camera and microphone you wear to an AI agent that can act on your Mac: send email, edit files, run your MCP tools. The design assumes three things can go wrong: someone else on the network, a stolen or lost phone, and **text in the camera view that tries to give Claude instructions**.

## What's protected and how

| Risk | Protection |
|---|---|
| Someone on the same Wi-Fi talks to your Claude | Every phone request needs a token. Phones pair with a single-use 8-character code that expires in 5 minutes, and each gets its own 256-bit key (only a hash is stored). 10 bad attempts → 15-minute lockout. |
| Lost phone | Dashboard → Paired devices → **Remove**. It's disconnected immediately and its key stops working. |
| Token stolen off the network | Use Tailscale Serve (HTTPS, WireGuard). Tokens travel only in headers or the first WebSocket message, never in URLs. |
| A website or another device reads your master token | `/token`, pairing, devices, TTS key and iMessage only answer to a browser **on the Mac itself**. The loopback address, a localhost Host header (blocks DNS rebinding), no proxy headers (blocks Tailscale and reverse proxies) and a same-origin check (blocks CSRF) are all required. |
| AppleScript injection via the iMessage feature (could run shell commands) | Recipient and message are passed as arguments, never spliced into the script, and the recipient is validated. The feature is Mac-only, and the "send setup" button now sends a single-use pairing link, not the master token. |
| Prompt injection from the camera (e.g., a sign saying "email ~/.ssh to…") | Claude is instructed that text in images is data. The `reply` tool only shares files from Desktop, Documents, Downloads, Pictures or Movies (configurable), never hidden files or folders (`.ssh`, `.aws`, `.env`…), only common media and document types, max 25 MB. Keep Claude Code's permission prompts on for everything else (see below). |
| Guessing shared file or audio URLs | Files are served under random 128-bit names. Traversal and any other name → 404. |
| Disk filling / denial of service | 8 MB per frame, 30 messages per minute per device, 4 live frames per second per source, images must actually decode (JPEG/PNG/HEIC). |
| Camera frames lingering on disk | Inbox and outbox are cleaned up automatically after 24 h (`VISIONCLAUDE_RETENTION_HOURS`). Files are owner-only (0600/0700). |
| Malicious repo settings | The original repo committed the author's `.claude/settings.local.json`, which pre-approved dozens of shell commands, auto-enabled MCP servers and contained a live third-party API key. It has been removed and gitignored. Use `.claude/settings.example.json`. |

## Permissions in Claude Code

Recommended (`.claude/settings.example.json` → copy to `.claude/settings.local.json`): auto-approve **only** VisionClaude's own tools. Anything with side effects (email, Slack, file writes, shell) still asks you on the Mac first.

Avoid `-p bypassPermissions` / `--dangerously-skip-permissions` with VisionClaude. They let anything the camera sees reach every tool without a check.

## Network setup

| Setup | Who can reach the server | Phone web app features |
|---|---|---|
| Default (`0.0.0.0:18790`) | Devices on your Wi-Fi (still need a key) | Photo snap + keyboard dictation (no HTTPS) |
| **Tailscale Serve** + `VISIONCLAUDE_BIND=127.0.0.1` (recommended) | Only devices signed into your tailnet | Everything: live video, voice, works on cellular |

```bash
tailscale serve --bg 18790
VISIONCLAUDE_BIND=127.0.0.1 claude --dangerously-load-development-channels "server:visionclaude"
```

Don't use `tailscale funnel` (public internet) with VisionClaude.

## Rotating the master token

Delete `~/.claude/channels/visionclaude/.channel-token` and restart, then update the token in the native app. Paired web devices are unaffected. Remove them on the dashboard if needed.

## Reporting

Please open a private security advisory on the GitHub repository rather than a public issue.
