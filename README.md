# WhatsApp Relay UI — always-on host + menu bar admin

Keeps OpenAI Codex connected to your WhatsApp. One always-on background service owns the
WhatsApp session, and a menu bar app shows whether it is up (green / orange / red), the
last message that came in, a QR screen to link, and an alert when it drops.

Fork of [abuiles/codex-whatsapp-relay](https://github.com/abuiles/codex-whatsapp-relay)
(the Codex plugin itself, MIT). Its original README is in
[docs/UPSTREAM-README.md](docs/UPSTREAM-README.md).

## Install or update: one line

```bash
curl -fsSL https://raw.githubusercontent.com/andrewbakercloudscale/whatsapp-relay-ui/main/get.sh | bash
```

Then **restart Codex**. Run the same line again to update.

- Needs macOS 14+, git, Node.js 20+ (`brew install node@20`) and the Xcode command line
  tools (`xcode-select --install`).
- It downloads to `~/.local/share/whatsapp-relay-ui`, installs the service (starts at
  login, restarted if it ever exits), builds `~/Applications/WhatsApp Relay UI.app`, and
  registers Codex's `whatsapp-relay` plugin (adding it to Codex on a new Mac). An existing WhatsApp session (from the original
  plugin or an earlier install) is copied over, so there is no new QR scan.
- Options: `... | bash -s -- --no-codex` (leave Codex alone), `--no-migrate`.
- New Mac, or not linked yet? The app opens its window with a QR code as soon as it starts:
  scan it from WhatsApp → Settings → Linked Devices → Link a Device. (Or menu bar icon →
  **Connect with QR**.)
- **About → Share with a friend** sends this install line by Messages, WhatsApp, Mail or
  AirDrop.

From a clone: `npm ci && bash scripts/install-macos.sh`.

To remove:

```bash
launchctl bootout gui/$(id -u)/com.andrewbaker.whatsapp-relay.host
rm ~/Library/LaunchAgents/com.andrewbaker.whatsapp-relay.host.plist
rm -rf ~/Applications/WhatsApp\ Relay\ UI.app ~/.local/share/whatsapp-relay-ui
```

## Why it kept breaking

Codex starts one `mcp-server.mjs` per session/window, and upstream each of those opened
its own WhatsApp socket on the same credentials. WhatsApp allows one socket per linked
device: the newer one replaces the older, which closes with `connection_replaced` and is
deliberately never reconnected. Each MCP server also loaded `store.json` once at startup
and overwrote the others' copies.

## What changed

| Piece | What it does |
|---|---|
| `scripts/relay-host.mjs` | The only process that holds the socket. Run by launchd at login, restarted if it exits. Publishes `data/relay-host.json`, sends the MCP outbox, archives auth on unlink, reclaims a replaced session after 60s, stops issuing QR codes after 3 min unscanned. |
| Admin API | `127.0.0.1:47321`, bearer token in `data/relay-host.token` (0600), refuses requests with an `Origin` header. `GET /v1/status`, `POST /v1/connect` / `reconnect` / `disconnect`, `GET /v1/health` (no auth). |
| `mcp-server.mjs` | When the host is alive: sends via the outbox, re-reads `store.json` when it changes, gets QR and status from the host. Without a host it behaves as upstream. |
| `runtime.mjs` | Raw QR exposed, `stop()` / `logout()` / `archiveAuth()`, never two sockets in one process, stale-socket events ignored. |
| Baileys 7.0.2 | Upgraded from 7.0.0-rc14, which stopped receiving new messages around 2 Dec 2026 and dropped with `code_500` hourly. 7.0.2 also fixes three security advisories and stops libsignal logging session keys. |
| `macos/` | `WhatsApp Relay UI.app`: menu bar "WA" icon in the status colour, status/QR window, Connect / Reconnect / Disconnect / Restart service / Open log, notifications, login popup when not healthy. |

## Where things are

The installer points `~/.agents/plugins/marketplace.json`, `~/.codex/config.toml` and the
cached plugin's `.mcp.json` at the checkout (backups `*.bak-<timestamp>`).

- Session and cache: `~/Library/Application Support/WhatsAppRelayUI`

- LaunchAgent: `~/Library/LaunchAgents/com.andrewbaker.whatsapp-relay.host.plist`
- Logs: `~/Library/Application Support/WhatsAppRelayUI/relay-host.log`
- CLI: `npm run whatsapp:status`

## Limits

- `whatsapp_sync_history` (older history on demand) is unavailable while the host owns the
  session; reading cached chats and sending work.
- Phone control (`whatsapp_start_controller_bridge`) and the host are mutually exclusive:
  both claim `~/.codex/plugins/whatsapp-relay/controller-owner.json`.
