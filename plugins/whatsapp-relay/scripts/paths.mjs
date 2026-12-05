import { existsSync } from "node:fs";
import fs from "node:fs/promises";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
export const pluginRoot = path.resolve(scriptDir, "..");
export const repoRoot = path.resolve(pluginRoot, "..", "..");
// WHATSAPP_RELAY_DATA_DIR lets the relay host, the MCP server and the admin
// app share one data directory regardless of which checkout launched them.
// Without it, use the installer's data dir when there is one, so the CLI scripts
// see the same session as the service.
const installedDataDir = path.join(
  process.env.HOME ?? "",
  "Library",
  "Application Support",
  "WhatsAppRelayUI"
);
export const dataDir = process.env.WHATSAPP_RELAY_DATA_DIR
  ? path.resolve(process.env.WHATSAPP_RELAY_DATA_DIR)
  : existsSync(path.join(installedDataDir, "auth", "creds.json"))
    ? installedDataDir
    : path.join(pluginRoot, "data");
export const authDir = path.join(dataDir, "auth");
export const storeFile = path.join(dataDir, "store.json");
export const runtimeFile = path.join(dataDir, "runtime.json");
export const credsFile = path.join(authDir, "creds.json");
export const controllerConfigFile = path.join(dataDir, "controller-config.json");
export const controllerStateFile = path.join(dataDir, "controller-state.json");
export const controllerLogFile = path.join(dataDir, "controller.log");
export const controllerOutboxDir = path.join(dataDir, "controller-outbox");
export const controllerOutboxFailedDir = path.join(dataDir, "controller-outbox.failed");
export const hostStateFile = path.join(dataDir, "relay-host.json");
export const hostTokenFile = path.join(dataDir, "relay-host.token");
export const hostLogFile = path.join(dataDir, "relay-host.log");
// Extra WhatsApp accounts live in accounts/<id>/ with the same layout as the main one,
// which keeps the data dir root (so existing installs need no migration).
export const accountsDir = path.join(dataDir, "accounts");
export const removedAccountsDir = path.join(dataDir, "accounts.removed");

/** Files of one account rooted at dir (the data dir for the main account). */
export function accountPaths(dir = dataDir) {
  const auth = path.join(dir, "auth");
  return {
    dir,
    authDir: auth,
    credsFile: path.join(auth, "creds.json"),
    storeFile: path.join(dir, "store.json"),
    runtimeFile: path.join(dir, "runtime.json"),
    outboxDir: path.join(dir, "controller-outbox"),
    outboxFailedDir: path.join(dir, "controller-outbox.failed")
  };
}

export const controllerDaemonScript = path.join(scriptDir, "controller-daemon.mjs");
export const globalControllerOwnerFile = path.join(
  process.env.HOME ?? repoRoot,
  ".codex",
  "plugins",
  "whatsapp-relay",
  "controller-owner.json"
);

export async function ensureRuntimeDirs() {
  await fs.mkdir(authDir, { recursive: true });
  await fs.mkdir(controllerOutboxDir, { recursive: true });
  await fs.mkdir(controllerOutboxFailedDir, { recursive: true });
}
