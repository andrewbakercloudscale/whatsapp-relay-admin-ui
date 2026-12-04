# WhatsApp Relay — always-on host + menu bar admin

Fork of [abuiles/codex-whatsapp-relay](https://github.com/abuiles/codex-whatsapp-relay) v0.4.3
(remote `upstream`), with one long-running owner of the WhatsApp session and a SwiftUI
menu bar app to watch and administer it.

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
| `macos/` | `WhatsApp Relay.app`: menu bar status icon, status/QR window, Connect / Reconnect / Disconnect / Restart service / Open log, notifications, login popup when not healthy. |

## Install / update

```bash
bash scripts/install-macos.sh            # everything
bash scripts/install-macos.sh --no-codex # don't touch the Codex plugin config
```

Then restart Codex. The installer points `~/.agents/plugins/marketplace.json` and the
cached plugin's `.mcp.json` at this checkout (backups `*.bak-<timestamp>`).

- LaunchAgent: `~/Library/LaunchAgents/com.andrewbaker.whatsapp-relay.host.plist`
- Logs: `plugins/whatsapp-relay/data/relay-host.log`
- CLI: `npm run whatsapp:status`

## Limits

- `whatsapp_sync_history` (older history on demand) is unavailable while the host owns the
  session; reading cached chats and sending work.
- Phone control (`whatsapp_start_controller_bridge`) and the host are mutually exclusive:
  both claim `~/.codex/plugins/whatsapp-relay/controller-owner.json`.
