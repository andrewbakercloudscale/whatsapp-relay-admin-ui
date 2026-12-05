// WhatsApp Relay host: the single long-running owner of the WhatsApp socket.
//
// Codex starts one MCP server per session. Upstream, each of those opened its
// own WhatsApp socket on the same credentials, and WhatsApp allows one: the
// newer socket replaces the older, which closes with connection_replaced and
// (by design) never reconnects. That is the "it periodically breaks" failure.
//
// This host owns the socket instead. MCP servers see it through
// relay-host.json, read the cache it keeps, and send through the outbox. It
// also serves a small admin API on 127.0.0.1 for the menu bar app.

import crypto from "node:crypto";
import { existsSync } from "node:fs";
import fs from "node:fs/promises";
import http from "node:http";
import process from "node:process";

import {
  claimGlobalControllerOwner,
  releaseGlobalControllerOwner
} from "./controller-owner.mjs";
import { drainControllerCommands } from "./controller-outbox.mjs";
import {
  dataDir,
  ensureRuntimeDirs,
  hostStateFile,
  hostTokenFile
} from "./paths.mjs";
import { WhatsAppRuntime } from "./runtime.mjs";
import {
  extractMessageText,
  extractMessageType,
  normalizeTimestamp,
  preferredChatName
} from "./store.mjs";

// libsignal prints whole session records (key material) with console.log.
// Keep that out of the log file; the host logs through log() below.
console.log = () => {};
console.info = () => {};
console.debug = () => {};

const HOST = "127.0.0.1";
const PORT = Number(process.env.WHATSAPP_RELAY_HOST_PORT ?? 47321);
const STATE_WRITE_MS = 5_000;
const OUTBOX_POLL_MS = 1_000;
const OWNER_RETRY_MS = 30_000;
const QR_WINDOW_MS = 3 * 60_000;
const EVENT_LIMIT = 50;

const runtime = new WhatsAppRuntime({
  logLevel: process.env.WHATSAPP_LOG_LEVEL ?? "warn"
});

const host = {
  startedAt: new Date().toISOString(),
  ownsController: false,
  blockedBy: null,
  qrDeadline: null,
  linking: false,
  events: [],
  lastStatus: null,
  processingOutbox: false,
  shuttingDown: false,
  lastMessage: null,
  lastActivityAt: null
};

const PREVIEW_WORDS = 20;

// Not something anyone "sent": skip these when picking the last message.
const SILENT_TYPES = new Set([
  "reactionMessage",
  "protocolMessage",
  "senderKeyDistributionMessage",
  "messageContextInfo",
  "pollUpdateMessage",
  "editedMessage",
  "keepInChatMessage",
  "unknown"
]);

const TYPE_LABELS = {
  imageMessage: "Photo",
  videoMessage: "Video",
  audioMessage: "Voice note",
  pttMessage: "Voice note",
  documentMessage: "Document",
  documentWithCaptionMessage: "Document",
  stickerMessage: "Sticker",
  contactMessage: "Contact",
  contactsArrayMessage: "Contacts",
  locationMessage: "Location",
  liveLocationMessage: "Live location",
  pollCreationMessage: "Poll",
  pollCreationMessageV3: "Poll"
};

function preview(text, type) {
  // The store keeps "[imageMessage]" as the text of media without a caption.
  const placeholder = /^\[(\w+)\]$/.exec(text ?? "");
  if (placeholder) type = placeholder[1];
  if (!text || placeholder) {
    return `[${TYPE_LABELS[type] ?? type ?? "message"}]`;
  }
  const words = text.trim().split(/\s+/);
  return words.slice(0, PREVIEW_WORDS).join(" ") + (words.length > PREVIEW_WORDS ? " …" : "");
}

function chatName(chatId) {
  const chats = runtime.store.data.chats ?? {};
  const contacts = runtime.store.data.contacts ?? {};
  return chats[chatId] ? preferredChatName(chats[chatId], contacts[chatId]) : chatId;
}

function isIncoming(chatId, fromMe) {
  return !fromMe && chatId && chatId !== "status@broadcast" && !chatId.endsWith("@newsletter");
}

function rememberLastMessage(entry) {
  if (!host.lastMessage || (entry.timestamp ?? 0) >= (host.lastMessage.timestamp ?? 0)) {
    host.lastMessage = entry;
  }
}

/** Newest incoming message already in the cache, so the UI has one before live traffic. */
function seedLastMessage() {
  for (const [chatId, list] of Object.entries(runtime.store.data.messages ?? {})) {
    for (const message of list ?? []) {
      if (!isIncoming(chatId, message.fromMe) || SILENT_TYPES.has(message.messageType) || SILENT_TYPES.has(/^\[(\w+)\]$/.exec(message.text ?? "")?.[1])) continue;
      rememberLastMessage({
        timestamp: message.timestamp ?? 0,
        chatId,
        chatName: chatName(chatId),
        isGroup: chatId.endsWith("@g.us"),
        from: message.pushName || message.participant || chatName(chatId),
        preview: preview(message.text, message.messageType),
        live: false
      });
    }
  }
}

function onMessagesUpsert({ messages = [] } = {}) {
  host.lastActivityAt = new Date().toISOString();
  for (const message of messages) {
    const chatId = message?.key?.remoteJid;
    if (!isIncoming(chatId, message?.key?.fromMe)) continue;
    const type = extractMessageType(message.message);
    const text = extractMessageText(message.message);
    if (SILENT_TYPES.has(type)) continue;
    rememberLastMessage({
      timestamp: normalizeTimestamp(message.messageTimestamp) ?? Math.floor(Date.now() / 1000),
      chatId,
      chatName: chatName(chatId),
      isGroup: chatId.endsWith("@g.us"),
      from: message.pushName || message.key?.participant || chatName(chatId),
      preview: preview(text, type),
      live: true
    });
  }
}

function log(message) {
  process.stdout.write(`[${new Date().toISOString()}] ${message}\n`);
}

function recordEvent(kind, detail = null) {
  host.events.push({ at: new Date().toISOString(), kind, detail });
  if (host.events.length > EVENT_LIMIT) {
    host.events.splice(0, host.events.length - EVENT_LIMIT);
  }
  log(`${kind}${detail ? `: ${detail}` : ""}`);
}

/**
 * One status word for the UI, ordered by what the user has to do about it.
 * healthy: connected. working: connecting/awaiting QR. broken: needs action.
 */
function hostStatus() {
  const summary = runtime.summary();

  if (host.blockedBy) {
    return { status: "blocked", health: "broken" };
  }

  if (!summary.hasCreds && summary.status !== "awaiting_qr_scan" && summary.status !== "connecting") {
    return { status: "not_linked", health: "broken" };
  }

  switch (summary.status) {
    case "connected":
      return { status: "connected", health: "healthy" };
    case "connecting":
    case "idle":
      return { status: "connecting", health: "working" };
    case "awaiting_qr_scan":
      return { status: "awaiting_qr_scan", health: "working" };
    case "stopped":
      return { status: "stopped", health: "broken" };
    case "logged_out":
    case "not_linked":
      return { status: "not_linked", health: "broken" };
    default:
      return { status: summary.status, health: "broken" };
  }
}

function snapshot() {
  const summary = runtime.summary();
  const { status, health } = hostStatus();
  return {
    pid: process.pid,
    port: PORT,
    status,
    health,
    rawStatus: summary.status,
    user: summary.user?.id ?? null,
    userName: summary.user?.name ?? null,
    hasCreds: summary.hasCreds,
    connectedAt: summary.connectedAt ?? null,
    lastDisconnect: summary.lastDisconnect ?? null,
    qr: summary.currentQr ?? null,
    lastQrAt: summary.lastQrAt ?? null,
    qrExpiresAt: host.qrDeadline ? new Date(host.qrDeadline).toISOString() : null,
    blockedBy: host.blockedBy,
    recentChatCount: summary.recentChatCount,
    lastMessage: host.lastMessage
      ? { ...host.lastMessage, at: new Date(host.lastMessage.timestamp * 1000).toISOString() }
      : null,
    lastActivityAt: host.lastActivityAt,
    dataDir,
    hostStartedAt: host.startedAt,
    updatedAt: new Date().toISOString(),
    events: host.events.slice(-20)
  };
}

async function writeStateFile() {
  const state = snapshot();
  // The QR and message preview are for the admin API only; keep them off disk.
  delete state.qr;
  delete state.lastMessage;
  const temp = `${hostStateFile}.${process.pid}.${crypto.randomUUID()}.tmp`;
  await fs.writeFile(temp, JSON.stringify(state, null, 2));
  await fs.rename(temp, hostStateFile);
}

function noteStatusChange() {
  const { status } = hostStatus();
  if (status !== host.lastStatus) {
    const disconnect = runtime.summary().lastDisconnect?.label;
    recordEvent(
      `status:${status}`,
      status !== "connected" && disconnect ? `last_disconnect=${disconnect}` : null
    );
    host.lastStatus = status;
  }
  writeStateFile().catch((error) => log(`failed to write host state: ${error.message}`));
}

async function loadOrCreateToken() {
  try {
    const token = (await fs.readFile(hostTokenFile, "utf8")).trim();
    if (token.length >= 32) {
      return token;
    }
  } catch (error) {
    if (error?.code !== "ENOENT") {
      throw error;
    }
  }

  const token = crypto.randomBytes(32).toString("hex");
  await fs.writeFile(hostTokenFile, `${token}\n`, { mode: 0o600 });
  return token;
}

async function claimOwnership() {
  if (host.ownsController) {
    return true;
  }

  const ownership = await claimGlobalControllerOwner();
  if (ownership.acquired) {
    host.ownsController = true;
    host.blockedBy = null;
    return true;
  }

  const owner = ownership.owner;
  const blockedBy = owner
    ? `pid ${owner.pid} from ${owner.repoRoot ?? "another checkout"}`
    : "another WhatsApp relay process";
  if (host.blockedBy !== blockedBy) {
    host.blockedBy = blockedBy;
    recordEvent("blocked", `the WhatsApp session is held by ${blockedBy}`);
  }
  return false;
}

async function connect({ link = false } = {}) {
  if (!(await claimOwnership())) {
    throw Object.assign(new Error(`Blocked: the session is held by ${host.blockedBy}.`), {
      statusCode: 409
    });
  }

  const summary = runtime.summary();
  if (summary.status === "connected" || summary.status === "connecting") {
    return;
  }

  if (!runtime.hasSavedCreds()) {
    if (!link) {
      return;
    }
    host.linking = true;
    host.qrDeadline = Date.now() + QR_WINDOW_MS;
    recordEvent("link_started", "waiting for QR scan");
  }

  await runtime.start({ printQrToTerminal: false, force: true });
}

async function reconnect() {
  recordEvent("reconnect_requested");
  await runtime.stop();
  await connect({ link: false });
}

async function disconnect() {
  recordEvent("disconnect_requested", "unlinking this device");
  const archived = await runtime.logout();
  host.linking = false;
  host.qrDeadline = null;
  recordEvent("unlinked", archived ? `old auth kept at ${archived}` : null);
}

async function watchdog() {
  const summary = runtime.summary();

  // Retry ownership if another process held it, then bring the socket up.
  if (!host.ownsController) {
    if (await claimOwnership()) {
      recordEvent("ownership_acquired");
      await connect({ link: false }).catch((error) => log(error.message));
    }
    return;
  }

  // Linking window: stop spinning fresh QR codes nobody is scanning.
  if (host.linking && summary.status === "connected") {
    host.linking = false;
    host.qrDeadline = null;
    recordEvent("linked", summary.user?.id ?? null);
  } else if (host.linking && host.qrDeadline && Date.now() > host.qrDeadline && !runtime.hasSavedCreds()) {
    host.linking = false;
    host.qrDeadline = null;
    await runtime.stop();
    recordEvent("link_expired", "QR not scanned in time");
  }

  // The phone removed this linked device: keep the dead auth aside, report it.
  if (summary.status === "logged_out" && runtime.hasSavedCreds()) {
    const archived = await runtime.archiveAuth("logged-out");
    await runtime.stop();
    recordEvent("logged_out_by_phone", archived ? `old auth kept at ${archived}` : null);
  }

  // connection_replaced: someone else opened a socket with our credentials.
  // Upstream gives up here; the host is the only intended owner, so take it back
  // after a pause, but say so in the event log because it means a rogue client.
  if (
    summary.status === "disconnected" &&
    summary.lastDisconnect?.label === "connection_replaced" &&
    Date.now() - Date.parse(summary.lastDisconnect.at) > 60_000
  ) {
    recordEvent("reclaiming", "session was replaced by another client; reconnecting");
    await runtime.start({ printQrToTerminal: false, force: true }).catch((error) => log(error.message));
  }
}

async function processOutbox() {
  if (host.processingOutbox || runtime.summary().status !== "connected") {
    return;
  }

  host.processingOutbox = true;
  try {
    await drainControllerCommands(async (command) => {
      if (command.type !== "send_message") {
        throw Object.assign(new Error(`Unknown command type: ${command.type}`), {
          code: "ERR_CONTROLLER_COMMAND_INVALID"
        });
      }
      const { chatId, text } = command.payload ?? {};
      if (!chatId || typeof text !== "string" || !text.trim()) {
        throw Object.assign(new Error("send_message needs chatId and text."), {
          code: "ERR_CONTROLLER_COMMAND_INVALID"
        });
      }
      const socket = await runtime.ensureConnected(10_000);
      await socket.sendMessage(chatId, { text });
      recordEvent("sent", chatId);
    });
  } finally {
    host.processingOutbox = false;
  }
}

function sendJson(res, statusCode, body) {
  const payload = JSON.stringify(body);
  res.writeHead(statusCode, {
    "content-type": "application/json",
    "cache-control": "no-store"
  });
  res.end(payload);
}

function startAdminServer(token) {
  const expected = Buffer.from(`Bearer ${token}`);

  const server = http.createServer(async (req, res) => {
    // Browsers can reach 127.0.0.1; refuse anything that looks like a web page.
    if (req.headers.origin) {
      return sendJson(res, 403, { error: "forbidden" });
    }

    const url = new URL(req.url ?? "/", `http://${HOST}`);

    if (req.method === "GET" && url.pathname === "/v1/health") {
      return sendJson(res, 200, { ok: true, pid: process.pid });
    }

    const given = Buffer.from(req.headers.authorization ?? "");
    if (given.length !== expected.length || !crypto.timingSafeEqual(given, expected)) {
      return sendJson(res, 401, { error: "unauthorized" });
    }

    try {
      if (req.method === "GET" && url.pathname === "/v1/status") {
        return sendJson(res, 200, snapshot());
      }

      if (req.method === "POST" && url.pathname === "/v1/connect") {
        await connect({ link: true });
        noteStatusChange();
        return sendJson(res, 200, snapshot());
      }

      if (req.method === "POST" && url.pathname === "/v1/reconnect") {
        await reconnect();
        noteStatusChange();
        return sendJson(res, 200, snapshot());
      }

      if (req.method === "POST" && url.pathname === "/v1/disconnect") {
        await disconnect();
        noteStatusChange();
        return sendJson(res, 200, snapshot());
      }

      return sendJson(res, 404, { error: "not_found" });
    } catch (error) {
      return sendJson(res, error.statusCode ?? 500, { error: error.message });
    }
  });

  server.on("error", (error) => {
    log(`admin server failed: ${error.message}`);
    process.exit(1);
  });

  server.listen(PORT, HOST, () => log(`admin API listening on http://${HOST}:${PORT}`));
  return server;
}

async function shutdown(code = 0) {
  if (host.shuttingDown) {
    return;
  }
  host.shuttingDown = true;
  recordEvent("host_stopping");

  await runtime.stop().catch(() => {});
  if (host.ownsController) {
    await releaseGlobalControllerOwner().catch(() => {});
  }
  await fs.rm(hostStateFile, { force: true }).catch(() => {});
  process.exit(code);
}

process.on("SIGTERM", () => void shutdown(0));
process.on("SIGINT", () => void shutdown(0));

await ensureRuntimeDirs();
await runtime.initialize();
const token = await loadOrCreateToken();

runtime.on("connection.update", () => noteStatusChange());
runtime.on("messages.upsert", onMessagesUpsert);
seedLastMessage();

recordEvent("host_started", `data=${dataDir}`);
startAdminServer(token);

if (await claimOwnership()) {
  if (existsSync(runtime.summary().authDir) && runtime.hasSavedCreds()) {
    await connect({ link: false }).catch((error) => recordEvent("connect_failed", error.message));
  } else {
    recordEvent("not_linked", "open the menu bar app and choose Connect to scan a QR code");
  }
}

noteStatusChange();

setInterval(() => {
  writeStateFile().catch(() => {});
}, STATE_WRITE_MS);

setInterval(() => {
  watchdog()
    .then(() => noteStatusChange())
    .catch((error) => log(`watchdog failed: ${error.message}`));
}, OWNER_RETRY_MS / 6);

setInterval(() => {
  processOutbox().catch((error) => log(`outbox failed: ${error.message}`));
}, OUTBOX_POLL_MS);
