import { pathToFileURL } from "node:url";
import { resolve } from "node:path";
import { RelayConnector } from "./connector.mjs";
import { createConnectorConfig } from "./bootstrap.mjs";

export async function writeInvite(connector, write = (value) => process.stdout.write(value)) {
  const invite = await connector.issueInvite();
  if (typeof invite !== "string" || !invite.startsWith("termai://pair?")) {
    throw new Error("invalid_invite_result");
  }
  write(invite + "\n");
  return invite;
}

export async function runInvite() {
  const config = createConnectorConfig();
  let readyResolve;
  const ready = new Promise((resolveReady) => { readyResolve = resolveReady; });
  const connector = new RelayConnector(config, {
    logger: { info() {}, warn() {}, error() {} },
    onReady: readyResolve,
  });
  const connection = connector.connectOnce();
  const timeout = new Promise((_, reject) => setTimeout(() => reject(new Error("relay_ready_timeout")), 15_000));
  try {
    await Promise.race([ready, timeout]);
    await writeInvite(connector);
  } finally {
    connector.stop();
    await Promise.race([connection, new Promise((resolveDone) => setTimeout(resolveDone, 1_000))]);
  }
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  await runInvite();
}
