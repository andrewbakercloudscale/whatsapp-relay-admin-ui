import assert from "node:assert/strict";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";

import {
  MAIN_ACCOUNT_ID,
  createAccount,
  listAccounts,
  phoneDigits,
  removeAccount,
  renameAccount,
  resolveAccount
} from "./accounts.mjs";

async function tempRoot() {
  const root = await fs.mkdtemp(path.join(os.tmpdir(), "wa-accounts-"));
  return { root, extrasDir: path.join(root, "accounts"), removedDir: path.join(root, "accounts.removed") };
}

test("main account is the data dir and always first", async () => {
  const { root, extrasDir } = await tempRoot();
  const accounts = await listAccounts({ root, extrasDir });
  assert.equal(accounts.length, 1);
  assert.equal(accounts[0].id, MAIN_ACCOUNT_ID);
  assert.equal(accounts[0].label, "Main");
  assert.equal(accounts[0].paths.authDir, path.join(root, "auth"));
  assert.equal(accounts[0].paths.outboxDir, path.join(root, "controller-outbox"));
});

test("create, list, rename and remove extra accounts", async () => {
  const { root, extrasDir, removedDir } = await tempRoot();
  const work = await createAccount("Work Phone", { extrasDir });
  assert.equal(work.id, "work-phone");
  const again = await createAccount("Work phone", { extrasDir });
  assert.equal(again.id, "work-phone-2");
  const main = await createAccount("main", { extrasDir });
  assert.notEqual(main.id, MAIN_ACCOUNT_ID);

  let accounts = await listAccounts({ root, extrasDir });
  assert.deepEqual(accounts.map((a) => a.id), ["main", "work-phone", "work-phone-2", main.id]);
  assert.equal(accounts[1].paths.storeFile, path.join(extrasDir, "work-phone", "store.json"));

  await renameAccount(accounts[1], "Office");
  accounts = await listAccounts({ root, extrasDir });
  assert.equal(accounts[1].label, "Office");

  const movedTo = await removeAccount(accounts[1], { removedDir });
  assert.ok(movedTo.startsWith(removedDir));
  accounts = await listAccounts({ root, extrasDir });
  assert.ok(!accounts.some((a) => a.id === "work-phone"));
  await assert.rejects(removeAccount(accounts[0], { removedDir }), /main account/);
  await assert.rejects(createAccount("   ", { extrasDir }), /name/);
});

test("resolveAccount by default, id, label and phone number", async () => {
  const { root, extrasDir } = await tempRoot();
  await createAccount("Work", { extrasDir });
  const accounts = await listAccounts({ root, extrasDir });
  const users = { main: "27821234567:12@s.whatsapp.net", work: "447700900123:3@s.whatsapp.net" };
  assert.equal(resolveAccount(accounts).id, "main");
  assert.equal(resolveAccount(accounts, "work").id, "work");
  assert.equal(resolveAccount(accounts, "WORK").id, "work");
  assert.equal(resolveAccount(accounts, "+44 7700 900123", users).id, "work");
  assert.equal(resolveAccount(accounts, "27821234567", users).id, "main");
  assert.throws(() => resolveAccount(accounts, "home", users), /No WhatsApp account matches/);
  assert.equal(phoneDigits("27821234567:12@s.whatsapp.net"), "27821234567");
});
