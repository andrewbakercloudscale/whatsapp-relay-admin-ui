#!/usr/bin/env bash
# Install the WhatsApp Relay host (always-on launchd agent) and the menu bar
# admin app, and point Codex's whatsapp-relay plugin at this checkout.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: bash scripts/install-macos.sh [--no-codex] [--no-migrate] [--help]

  1. Copies auth + message cache from the old Codex install
     (~/.codex/plugins/whatsapp-relay) into this checkout's data dir, once.
     The originals are left in place.
  2. Installs a LaunchAgent that runs relay-host.mjs at login and restarts it
     if it ever exits (KeepAlive).
  3. Builds "WhatsApp Relay.app" into ~/Applications and starts it.
  4. Points Codex's whatsapp-relay plugin at this checkout (backups: *.bak-<ts>).
     Restart Codex afterwards.

  --no-codex    skip step 4
  --no-migrate  skip step 1
USAGE
}

readonly REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly PLUGIN_DIR="${REPO_ROOT}/plugins/whatsapp-relay"
readonly DATA_DIR="${PLUGIN_DIR}/data"
readonly OLD_PLUGIN_DIR="${HOME}/.codex/plugins/whatsapp-relay/plugins/whatsapp-relay"
readonly LABEL="com.andrewbaker.whatsapp-relay.host"
readonly PLIST="${HOME}/Library/LaunchAgents/${LABEL}.plist"
readonly APP_DIR="${HOME}/Applications/WhatsApp Relay.app"
readonly PORT="47321"
readonly STAMP="$(date +%Y%m%d-%H%M%S)"

log() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

find_node() {
  local candidate
  for candidate in /opt/homebrew/opt/node@20/bin/node /opt/homebrew/bin/node /usr/local/bin/node "$(command -v node || true)"; do
    if [[ -n "${candidate}" && -x "${candidate}" ]]; then
      printf '%s' "${candidate}"
      return 0
    fi
  done
  return 1
}

migrate_data() {
  mkdir -p "${DATA_DIR}"
  if [[ -f "${DATA_DIR}/auth/creds.json" ]]; then
    log "Data dir already has credentials; not migrating."
    return 0
  fi
  if [[ ! -f "${OLD_PLUGIN_DIR}/data/auth/creds.json" ]]; then
    log "No old install credentials found; you will link with a QR code."
    return 0
  fi
  log "Copying auth + cache from ${OLD_PLUGIN_DIR}/data (originals kept)"
  rm -rf "${DATA_DIR}/auth"
  cp -Rp "${OLD_PLUGIN_DIR}/data/auth" "${DATA_DIR}/auth"
  local file
  for file in store.json controller-config.json controller-state.json; do
    if [[ -f "${OLD_PLUGIN_DIR}/data/${file}" ]]; then
      cp -p "${OLD_PLUGIN_DIR}/data/${file}" "${DATA_DIR}/${file}"
    fi
  done
}

install_agent() {
  local node="$1"
  log "Installing LaunchAgent ${LABEL}"
  mkdir -p "$(dirname "${PLIST}")"
  cat > "${PLIST}" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${node}</string>
    <string>${PLUGIN_DIR}/scripts/relay-host.mjs</string>
  </array>
  <key>WorkingDirectory</key><string>${REPO_ROOT}</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>WHATSAPP_RELAY_DATA_DIR</key><string>${DATA_DIR}</string>
    <key>WHATSAPP_LOG_LEVEL</key><string>fatal</string>
    <key>WHATSAPP_RELAY_HOST_PORT</key><string>${PORT}</string>
    <key>PATH</key><string>$(dirname "${node}"):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>ProcessType</key><string>Background</string>
  <key>StandardOutPath</key><string>${DATA_DIR}/relay-host.log</string>
  <key>StandardErrorPath</key><string>${DATA_DIR}/relay-host.log</string>
</dict>
</plist>
PLIST_EOF
  plutil -lint "${PLIST}" >/dev/null
  # Same sensitivity as the auth dir beside it.
  touch "${DATA_DIR}/relay-host.log"
  chmod 600 "${DATA_DIR}/relay-host.log"
  launchctl bootout "gui/$(id -u)/${LABEL}" 2>/dev/null || true
  # bootout returns before the job is gone; bootstrapping too early fails with EIO.
  local attempt
  for attempt in $(seq 1 30); do
    launchctl print "gui/$(id -u)/${LABEL}" >/dev/null 2>&1 || break
    sleep 0.5
  done
  launchctl bootstrap "gui/$(id -u)" "${PLIST}"
}

build_app() {
  log "Building menu bar app"
  (cd "${REPO_ROOT}/macos" && swift build -c release >/dev/null)
  local binary="${REPO_ROOT}/macos/.build/release/WhatsAppRelayBar"
  [[ -x "${binary}" ]] || die "Swift build produced no binary at ${binary}"

  pkill -x WhatsAppRelayBar 2>/dev/null || true
  rm -rf "${APP_DIR}"
  mkdir -p "${APP_DIR}/Contents/MacOS"
  cp "${binary}" "${APP_DIR}/Contents/MacOS/WhatsAppRelayBar"
  cat > "${APP_DIR}/Contents/Info.plist" <<INFO_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>WhatsApp Relay</string>
  <key>CFBundleDisplayName</key><string>WhatsApp Relay</string>
  <key>CFBundleIdentifier</key><string>com.andrewbaker.whatsapp-relay.bar</string>
  <key>CFBundleExecutable</key><string>WhatsAppRelayBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>${STAMP}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>WARelayDataDir</key><string>${DATA_DIR}</string>
  <key>WARelayLaunchdLabel</key><string>${LABEL}</string>
  <key>WARelayPort</key><string>${PORT}</string>
</dict>
</plist>
INFO_EOF
  codesign --force --sign - "${APP_DIR}" >/dev/null 2>&1 || log "codesign failed (app still runs unsigned)"
  open "${APP_DIR}"
}

write_mcp_json() {
  local node="$1" target="$2"
  [[ -f "${target}" ]] && cp -p "${target}" "${target}.bak-${STAMP}"
  cat > "${target}" <<MCP_EOF
{
  "mcpServers": {
    "whatsapp-relay": {
      "type": "stdio",
      "command": "${node}",
      "args": [
        "${PLUGIN_DIR}/scripts/mcp-server.mjs"
      ],
      "env": {
        "WHATSAPP_RELAY_DATA_DIR": "${DATA_DIR}"
      }
    }
  }
}
MCP_EOF
}

repoint_codex() {
  local node="$1"
  log "Pointing Codex's whatsapp-relay plugin at ${PLUGIN_DIR}"
  write_mcp_json "${node}" "${PLUGIN_DIR}/.mcp.json"

  local cached
  for cached in "${HOME}"/.codex/plugins/cache/personal/whatsapp-relay/*/.mcp.json; do
    [[ -f "${cached}" ]] && write_mcp_json "${node}" "${cached}"
  done

  local marketplace="${HOME}/.agents/plugins/marketplace.json"
  if [[ -f "${marketplace}" ]]; then
    cp -p "${marketplace}" "${marketplace}.bak-${STAMP}"
    local rel="./${PLUGIN_DIR#"${HOME}/"}"
    "${node}" -e '
      const fs = require("fs");
      const [file, rel] = process.argv.slice(1);
      const data = JSON.parse(fs.readFileSync(file, "utf8"));
      for (const plugin of data.plugins ?? []) {
        if (plugin.name === "whatsapp-relay") plugin.source.path = rel;
      }
      fs.writeFileSync(file, JSON.stringify(data, null, 2) + "\n");
    ' "${marketplace}" "${rel}"
  fi
}

wait_for_host() {
  local attempt
  for attempt in $(seq 1 20); do
    if curl -fsS "http://127.0.0.1:${PORT}/v1/health" >/dev/null 2>&1; then
      log "Relay host is up on 127.0.0.1:${PORT}"
      return 0
    fi
    sleep 1
  done
  die "Relay host did not answer on port ${PORT}; see ${DATA_DIR}/relay-host.log"
}

main() {
  local do_codex=1 do_migrate=1 arg
  for arg in "$@"; do
    case "${arg}" in
      --no-codex) do_codex=0 ;;
      --no-migrate) do_migrate=0 ;;
      -h|--help) usage; exit 0 ;;
      *) usage; die "unknown option ${arg}" ;;
    esac
  done

  local node
  node="$(find_node)" || die "node not found"
  [[ -d "${REPO_ROOT}/node_modules" ]] || (cd "${REPO_ROOT}" && npm ci)

  (( do_migrate )) && migrate_data
  install_agent "${node}"
  wait_for_host
  build_app
  (( do_codex )) && repoint_codex "${node}"

  log "Done. Restart Codex so it loads the plugin from this checkout."
}

main "$@"
