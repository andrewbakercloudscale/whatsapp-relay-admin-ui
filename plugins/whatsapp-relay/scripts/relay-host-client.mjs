// Read-side helpers for processes that are not the relay host (MCP servers,
// the CLI status script): is the host alive, and talk to its admin API.

import fs from "node:fs/promises";
import http from "node:http";
import process from "node:process";

import { hostStateFile, hostTokenFile } from "./paths.mjs";
import { renderCompactQr } from "./runtime.mjs";

// The host rewrites its state file every 5s; older than this means it is gone.
const STALE_AFTER_MS = 30_000;

function isPidRunning(pid) {
  if (!pid) {
    return false;
  }
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

/** The relay host's last published state, or null when no live host owns the session. */
export async function readRelayHost(filePath = hostStateFile) {
  let state;
  try {
    state = JSON.parse(await fs.readFile(filePath, "utf8"));
  } catch {
    return null;
  }

  const age = Date.now() - Date.parse(state.updatedAt ?? 0);
  if (!isPidRunning(state.pid) || !(age < STALE_AFTER_MS)) {
    return null;
  }
  return state;
}

export async function relayHostRequest(method, path, { timeoutMs = 25_000, body } = {}) {
  const state = await readRelayHost();
  if (!state) {
    throw new Error("The WhatsApp Relay host is not running.");
  }
  const token = (await fs.readFile(hostTokenFile, "utf8")).trim();

  const payload = body === undefined ? null : JSON.stringify(body);
  return new Promise((resolve, reject) => {
    const req = http.request(
      {
        host: "127.0.0.1",
        port: state.port,
        method,
        path,
        timeout: timeoutMs,
        headers: {
          authorization: `Bearer ${token}`,
          ...(payload ? { "content-type": "application/json" } : {})
        }
      },
      (res) => {
        let body = "";
        res.setEncoding("utf8");
        res.on("data", (chunk) => (body += chunk));
        res.on("end", () => {
          let parsed;
          try {
            parsed = JSON.parse(body);
          } catch {
            return reject(new Error(`Relay host returned non-JSON (HTTP ${res.statusCode}).`));
          }
          if (res.statusCode >= 400) {
            return reject(new Error(parsed.error ?? `Relay host HTTP ${res.statusCode}`));
          }
          resolve(parsed);
        });
      }
    );
    req.on("timeout", () => req.destroy(new Error("Relay host request timed out.")));
    req.on("error", reject);
    req.end(payload ?? undefined);
  });
}

export function renderQrText(qr) {
  return renderCompactQr(qr);
}
