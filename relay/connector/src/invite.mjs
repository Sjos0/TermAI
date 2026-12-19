import { RelayConnector } from "./connector.mjs";
import { createConnectorConfig } from "./bootstrap.mjs";

const config = createConnectorConfig();
let readyResolve;
const ready = new Promise((resolve) => { readyResolve = resolve; });
const connector = new RelayConnector(config, {
  logger: { info() {}, warn: () => {}, error: () => {} },
  onReady: readyResolve,
});
const connection = connector.connectOnce();
const timeout = new Promise((_, reject) => setTimeout(() => reject(new Error("relay_ready_timeout")), 15_000));
try {
  await Promise.race([ready, timeout]);
  process.stdout.write(connector.issueInvite() + "\n");
} finally {
  connector.stop();
  await Promise.race([connection, new Promise((resolve) => setTimeout(resolve, 1_000))]);
}
