import { ControllerConfigStore } from "./controller-config.mjs";
import { getControllerProcessStatus } from "./controller-process.mjs";
import { readRelayHost } from "./relay-host-client.mjs";
import { WhatsAppRuntime } from "./runtime.mjs";

const relayHost = await readRelayHost();
if (relayHost) {
  process.stdout.write(`status: ${relayHost.status}\n`);
  process.stdout.write("live_session_owner: relay_host\n");
  if (relayHost.user) process.stdout.write(`user: ${relayHost.user}\n`);
  if (relayHost.lastDisconnect?.label) {
    process.stdout.write(`last_disconnect: ${relayHost.lastDisconnect.label}\n`);
  }
  const accounts = relayHost.accounts ?? [];
  if (accounts.length > 1) {
    process.stdout.write("accounts:\n");
    for (const account of accounts) {
      process.stdout.write(`  - ${account.label} (${account.id}): ${account.status}${account.user ? ` ${account.user}` : ""}\n`);
    }
  }
  const allConnected = accounts.length
    ? accounts.every((account) => account.status === "connected")
    : relayHost.status === "connected";
  process.exit(allConnected ? 0 : 1);
}

const runtime = new WhatsAppRuntime({
  logLevel: process.env.WHATSAPP_LOG_LEVEL ?? "error"
});
const controllerConfigStore = new ControllerConfigStore();

if (!runtime.hasSavedCreds()) {
  process.stdout.write("status: not_authenticated\n");
  process.stdout.write("next: use `whatsapp_start_auth` in Codex or run `npm run whatsapp:auth`\n");
  process.exit(0);
}

const [controllerConfig, controllerProcessStatus] = await Promise.all([
  controllerConfigStore.load(),
  getControllerProcessStatus()
]);

if (controllerConfig.enabled && controllerProcessStatus.running) {
  process.stdout.write(
    `status: ${
      controllerProcessStatus.process.whatsappStatus ?? "connected_via_bridge"
    }\n`
  );
  process.stdout.write("live_session_owner: controller_bridge\n");
  if (controllerProcessStatus.process.whatsappUserId) {
    process.stdout.write(`user: ${controllerProcessStatus.process.whatsappUserId}\n`);
  }
  if (controllerProcessStatus.process.whatsappLastDisconnect?.label) {
    process.stdout.write(
      `last_disconnect: ${controllerProcessStatus.process.whatsappLastDisconnect.label}\n`
    );
  }
  process.exit(0);
}

await runtime.start({ printQrToTerminal: false });

try {
  const socket = await runtime.waitForConnection(20_000);
  process.stdout.write("status: connected\n");
  process.stdout.write(`user: ${socket.user?.id ?? "unknown"}\n`);
  process.exit(0);
} catch (error) {
  const summary = runtime.summary();
  process.stdout.write(`status: ${summary.status}\n`);
  if (summary.lastDisconnect?.label) {
    process.stdout.write(`last_disconnect: ${summary.lastDisconnect.label}\n`);
  }
  process.stdout.write(
    "next: use `whatsapp_start_auth` in Codex or rerun `npm run whatsapp:auth` if the session was logged out\n"
  );
  process.exit(1);
}
