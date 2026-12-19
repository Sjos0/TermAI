import { setTimeout as delay } from "node:timers/promises";
import { RelayConnector } from "./connector.mjs";
import { createConnectorConfig } from "./bootstrap.mjs";

const config = createConnectorConfig();
const logger = {
  info: (message) => process.stdout.write(`[termai-relay] ${message}\n`),
  warn: (message) => process.stderr.write(`[termai-relay] warning: ${message}\n`),
  error: (message) => process.stderr.write(`[termai-relay] error: ${message}\n`),
};
let stopping = false;
let active;

function stop() {
  stopping = true;
  active?.stop();
}
process.on("SIGTERM", stop);
process.on("SIGINT", stop);

async function run() {
  let attempt = 0;
  while (!stopping) {
    try {
      active = new RelayConnector(config, { logger });
      logger.info("connecting to relay");
      await active.connectOnce();
      attempt = 0;
    } catch (error) {
      if (!stopping) logger.warn(error?.message || "relay_connection_failed");
    } finally {
      active = null;
    }
    if (stopping) break;
    attempt += 1;
    const base = Math.min(60_000, 1_000 * (2 ** Math.min(attempt - 1, 6)));
    const jitter = Math.floor(Math.random() * Math.min(5_000, base / 4));
    await delay(base + jitter);
  }
}

run().catch((error) => {
  logger.error(error?.message || "connector_start_failed");
  process.exitCode = 1;
});
