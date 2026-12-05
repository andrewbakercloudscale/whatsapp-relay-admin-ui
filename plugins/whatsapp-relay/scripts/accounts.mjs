// Linked WhatsApp accounts. The main account is the data dir itself (as before
// multi-account); each extra one is accounts/<id>/ with an account.json label.

import { existsSync } from "node:fs";
import fs from "node:fs/promises";
import path from "node:path";

import { accountPaths, accountsDir, dataDir, removedAccountsDir } from "./paths.mjs";

export const MAIN_ACCOUNT_ID = "main";
const META_FILE = "account.json";

function slugify(label) {
  return (
    label
      .toLowerCase()
      .normalize("NFKD")
      .replace(/[^a-z0-9]+/g, "-")
      .replace(/^-+|-+$/g, "")
      .slice(0, 24) || "account"
  );
}

async function readMeta(dir) {
  try {
    return JSON.parse(await fs.readFile(path.join(dir, META_FILE), "utf8"));
  } catch {
    return {};
  }
}

async function writeMeta(dir, meta) {
  await fs.mkdir(dir, { recursive: true });
  await fs.writeFile(path.join(dir, META_FILE), `${JSON.stringify(meta, null, 2)}\n`);
}

/** Every account, main first, then the extras in the order they were added. */
export async function listAccounts({ root = dataDir, extrasDir = accountsDir } = {}) {
  const mainMeta = await readMeta(root);
  const accounts = [
    {
      id: MAIN_ACCOUNT_ID,
      label: mainMeta.label || "Main",
      main: true,
      createdAt: mainMeta.createdAt ?? null,
      paths: accountPaths(root)
    }
  ];

  const entries = await fs.readdir(extrasDir, { withFileTypes: true }).catch(() => []);
  const extras = [];
  for (const entry of entries) {
    if (!entry.isDirectory() || entry.name.startsWith(".")) continue;
    const dir = path.join(extrasDir, entry.name);
    const meta = await readMeta(dir);
    extras.push({
      id: entry.name,
      label: meta.label || entry.name,
      main: false,
      createdAt: meta.createdAt ?? null,
      paths: accountPaths(dir)
    });
  }
  extras.sort((a, b) => String(a.createdAt ?? "").localeCompare(String(b.createdAt ?? "")));
  return [...accounts, ...extras];
}

/** Add an extra account folder; it has no session until a QR code is scanned. */
export async function createAccount(label, { extrasDir = accountsDir } = {}) {
  const clean = String(label ?? "").trim().slice(0, 40);
  if (!clean) {
    throw Object.assign(new Error("Give the account a name, e.g. Work."), { statusCode: 400 });
  }

  const base = slugify(clean);
  let id = base === MAIN_ACCOUNT_ID ? `${base}-2` : base;
  for (let n = 2; existsSync(path.join(extrasDir, id)); n += 1) {
    id = `${base}-${n}`;
  }

  const dir = path.join(extrasDir, id);
  await writeMeta(dir, { label: clean, createdAt: new Date().toISOString() });
  return { id, label: clean, main: false, paths: accountPaths(dir) };
}

export async function renameAccount(account, label) {
  const clean = String(label ?? "").trim().slice(0, 40);
  if (!clean) {
    throw Object.assign(new Error("The name cannot be empty."), { statusCode: 400 });
  }
  const meta = await readMeta(account.paths.dir);
  await writeMeta(account.paths.dir, { ...meta, label: clean });
  return { ...account, label: clean };
}

/** Move an extra account aside (never deleted); returns where it went. */
export async function removeAccount(account, { removedDir = removedAccountsDir } = {}) {
  if (account.main) {
    throw Object.assign(new Error("The main account can be unlinked but not removed."), {
      statusCode: 400
    });
  }
  const stamp = new Date().toISOString().replace(/[:.]/g, "-");
  const target = path.join(removedDir, `${account.id}-${stamp}`);
  await fs.mkdir(removedDir, { recursive: true });
  await fs.rename(account.paths.dir, target);
  return target;
}

function digits(value) {
  return String(value ?? "").split("@")[0].split(":")[0].replace(/\D/g, "");
}

/** The phone number of a WhatsApp user id ("27821234567:12@s.whatsapp.net"), digits only. */
export function phoneDigits(userId) {
  return digits(userId);
}

/**
 * Find an account by id, name or phone number. users maps account id to its WhatsApp
 * user id, when known. No ref means the main account.
 */
export function resolveAccount(accounts, ref, users = {}) {
  if (ref == null || String(ref).trim() === "") {
    return accounts.find((account) => account.main) ?? accounts[0];
  }

  const wanted = String(ref).trim().toLowerCase();
  const byId = accounts.find((account) => account.id === wanted);
  if (byId) return byId;

  const byLabel = accounts.filter((account) => account.label.toLowerCase() === wanted);
  if (byLabel.length === 1) return byLabel[0];

  const number = digits(wanted);
  if (number.length >= 6) {
    const byNumber = accounts.find((account) => {
      const user = digits(users[account.id]);
      return user && (user === number || user.endsWith(number));
    });
    if (byNumber) return byNumber;
  }

  const names = accounts.map((account) => `${account.label} (${account.id})`).join(", ");
  throw Object.assign(new Error(`No WhatsApp account matches "${ref}". Accounts: ${names}.`), {
    statusCode: 404
  });
}
