import { mkdirSync, readFileSync, writeFileSync, chmodSync, lstatSync, existsSync } from "node:fs";
import {
  createCipheriv,
  createDecipheriv,
  createHash,
  createPrivateKey,
  createPublicKey,
  diffieHellman,
  generateKeyPairSync,
  hkdfSync,
  randomBytes,
  sign,
  verify,
} from "node:crypto";

const X25519_SPKI_PREFIX = Buffer.from("302a300506032b656e032100", "hex");
const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");
const FRAME_HANDSHAKE = 0x01;
const FRAME_ENCRYPTED = 0x02;
const TAG_BYTES = 16;

function decodeKey(value, expectedBytes, label) {
  if (typeof value !== "string" || !/^[A-Za-z0-9_-]+$/.test(value)) {
    throw new Error("invalid_" + label);
  }
  const decoded = Buffer.from(value, "base64url");
  if (decoded.length !== expectedBytes) throw new Error("invalid_" + label);
  return decoded;
}

function transcriptBytes(gatewayId, clientNonce, serverNonce, clientKey, serverKey) {
  return Buffer.from(JSON.stringify({
    version: 1,
    gatewayId,
    clientNonce: clientNonce.toString("base64url"),
    serverNonce: serverNonce.toString("base64url"),
    clientKey: clientKey.toString("base64url"),
    serverKey: serverKey.toString("base64url"),
  }), "utf8");
}

function deriveMaterial(sharedSecret, transcript) {
  const salt = createHash("sha256").update(transcript).digest();
  return Buffer.from(hkdfSync(
    "sha256",
    sharedSecret,
    salt,
    Buffer.from("termai-relay-v1/session", "utf8"),
    72,
  ));
}

function makeNonce(prefix, sequence) {
  const nonce = Buffer.alloc(12);
  prefix.copy(nonce, 0);
  nonce.writeBigUInt64BE(sequence, 4);
  return nonce;
}

function makeAad(gatewayId, direction, sequence) {
  return Buffer.from("termai-relay-v1\0" + gatewayId + "\0" + direction + "\0" + sequence.toString(), "utf8");
}

export class CryptoSession {
  constructor({ gatewayId, sendKey, receiveKey, sendPrefix, receivePrefix, sendDirection, receiveDirection }) {
    this.gatewayId = gatewayId;
    this.sendKey = sendKey;
    this.receiveKey = receiveKey;
    this.sendPrefix = sendPrefix;
    this.receivePrefix = receivePrefix;
    this.sendDirection = sendDirection;
    this.receiveDirection = receiveDirection;
    this.sendSequence = 0n;
    this.receiveSequence = 0n;
  }

  encrypt(value) {
    if (this.sendSequence > 0xffffffffffffffffn) throw new Error("send_sequence_exhausted");
    const sequence = this.sendSequence++;
    const nonce = makeNonce(this.sendPrefix, sequence);
    const cipher = createCipheriv("aes-256-gcm", this.sendKey, nonce, { authTagLength: TAG_BYTES });
    cipher.setAAD(makeAad(this.gatewayId, this.sendDirection, sequence));
    const plaintext = Buffer.isBuffer(value) ? value : Buffer.from(value);
    const ciphertext = Buffer.concat([cipher.update(plaintext), cipher.final()]);
    const tag = cipher.getAuthTag();
    const header = Buffer.alloc(9);
    header[0] = FRAME_ENCRYPTED;
    header.writeBigUInt64BE(sequence, 1);
    return Buffer.concat([header, ciphertext, tag]);
  }

  decrypt(frame) {
    const data = Buffer.from(frame);
    if (data.length < 9 + TAG_BYTES || data[0] !== FRAME_ENCRYPTED) {
      throw new Error("invalid_encrypted_frame");
    }
    const sequence = data.readBigUInt64BE(1);
    if (sequence !== this.receiveSequence) throw new Error("replay_or_out_of_order_frame");
    const nonce = makeNonce(this.receivePrefix, sequence);
    const ciphertext = data.subarray(9, -TAG_BYTES);
    const tag = data.subarray(-TAG_BYTES);
    const decipher = createDecipheriv("aes-256-gcm", this.receiveKey, nonce, { authTagLength: TAG_BYTES });
    decipher.setAAD(makeAad(this.gatewayId, this.receiveDirection, sequence));
    decipher.setAuthTag(tag);
    const plaintext = Buffer.concat([decipher.update(ciphertext), decipher.final()]);
    this.receiveSequence += 1n;
    return plaintext;
  }
}

function sessionFromMaterial(gatewayId, material, role) {
  const clientToServerKey = material.subarray(0, 32);
  const serverToClientKey = material.subarray(32, 64);
  const clientToServerPrefix = material.subarray(64, 68);
  const serverToClientPrefix = material.subarray(68, 72);
  if (role === "server") {
    return new CryptoSession({
      gatewayId,
      sendKey: serverToClientKey,
      receiveKey: clientToServerKey,
      sendPrefix: serverToClientPrefix,
      receivePrefix: clientToServerPrefix,
      sendDirection: "s2c",
      receiveDirection: "c2s",
    });
  }
  return new CryptoSession({
    gatewayId,
    sendKey: clientToServerKey,
    receiveKey: serverToClientKey,
    sendPrefix: clientToServerPrefix,
    receivePrefix: serverToClientPrefix,
    sendDirection: "c2s",
    receiveDirection: "s2c",
  });
}

export function generateGatewayIdentity() {
  const pair = generateKeyPairSync("ed25519");
  const privateKeyPem = pair.privateKey.export({ format: "pem", type: "pkcs8" }).toString();
  const publicKeyDer = pair.publicKey.export({ format: "der", type: "spki" });
  const publicKeyRaw = publicKeyDer.subarray(-32);
  const fingerprint = createHash("sha256").update(publicKeyRaw).digest("hex");
  return { privateKeyPem, publicKeyRaw, fingerprint };
}

export function createServerHandshake({ gatewayId, clientHello, identityPrivateKeyPem }) {
  if (!clientHello || clientHello.version !== 1) throw new Error("unsupported_protocol_version");
  const clientPublicRaw = decodeKey(clientHello.ephemeralKey, 32, "client_ephemeral_key");
  const clientNonce = decodeKey(clientHello.nonce, 32, "client_nonce");
  const ephemeral = generateKeyPairSync("x25519");
  const serverPublicRaw = ephemeral.publicKey.export({ format: "der", type: "spki" }).subarray(-32);
  const serverNonce = randomBytes(32);
  const peerKey = createPublicKey({
    key: Buffer.concat([X25519_SPKI_PREFIX, clientPublicRaw]),
    format: "der",
    type: "spki",
  });
  const sharedSecret = diffieHellman({ privateKey: ephemeral.privateKey, publicKey: peerKey });
  const transcript = transcriptBytes(gatewayId, clientNonce, serverNonce, clientPublicRaw, serverPublicRaw);
  const privateKey = createPrivateKey(identityPrivateKeyPem);
  const signature = sign(null, transcript, privateKey);
  const material = deriveMaterial(sharedSecret, transcript);
  return {
    hello: {
      type: "server_hello",
      version: 1,
      ephemeralKey: serverPublicRaw.toString("base64url"),
      nonce: serverNonce.toString("base64url"),
      signature: signature.toString("base64url"),
    },
    session: sessionFromMaterial(gatewayId, material, "server"),
  };
}

export function createClientHandshake({ gatewayId }) {
  const ephemeral = generateKeyPairSync("x25519");
  const privateKey = ephemeral.privateKey;
  const publicKeyRaw = ephemeral.publicKey.export({ format: "der", type: "spki" }).subarray(-32);
  const nonce = randomBytes(32);
  return {
    hello: {
      type: "client_hello",
      version: 1,
      ephemeralKey: publicKeyRaw.toString("base64url"),
      nonce: nonce.toString("base64url"),
    },
    complete(serverHello, gatewayPublicKeyRaw) {
      if (!serverHello || serverHello.type !== "server_hello" || serverHello.version !== 1) {
        throw new Error("invalid_server_hello");
      }
      const serverPublicRaw = decodeKey(serverHello.ephemeralKey, 32, "server_ephemeral_key");
      const serverNonce = decodeKey(serverHello.nonce, 32, "server_nonce");
      const signature = decodeKey(serverHello.signature, 64, "server_signature");
      const pinnedRaw = Buffer.from(gatewayPublicKeyRaw);
      if (pinnedRaw.length !== 32) throw new Error("invalid_pinned_gateway_key");
      const pinnedKey = createPublicKey({
        key: Buffer.concat([ED25519_SPKI_PREFIX, pinnedRaw]),
        format: "der",
        type: "spki",
      });
      const transcript = transcriptBytes(gatewayId, nonce, serverNonce, publicKeyRaw, serverPublicRaw);
      if (!verify(null, transcript, pinnedKey, signature)) throw new Error("gateway_identity_mismatch");
      const peerKey = createPublicKey({
        key: Buffer.concat([X25519_SPKI_PREFIX, serverPublicRaw]),
        format: "der",
        type: "spki",
      });
      const sharedSecret = diffieHellman({ privateKey, publicKey: peerKey });
      return sessionFromMaterial(gatewayId, deriveMaterial(sharedSecret, transcript), "client");
    },
  };
}

export function handshakeFrame(value) {
  return Buffer.concat([Buffer.from([FRAME_HANDSHAKE]), Buffer.from(JSON.stringify(value), "utf8")]);
}

export function parseHandshakeFrame(frame) {
  const data = Buffer.from(frame);
  if (data.length < 2 || data[0] !== FRAME_HANDSHAKE || data.length > 8192) {
    throw new Error("invalid_handshake_frame");
  }
  const value = JSON.parse(data.subarray(1).toString("utf8"));
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error("invalid_handshake_payload");
  return value;
}

export function loadOrCreateGatewayIdentity(directory) {
  mkdirSync(directory, { recursive: true, mode: 0o700 });
  chmodSync(directory, 0o700);
  const privatePath = directory + "/gateway-identity-ed25519.pem";
  let privateKeyPem;
  if (existsSync(privatePath)) {
    const stat = lstatSync(privatePath);
    if (!stat.isFile() || stat.isSymbolicLink()) throw new Error("unsafe_identity_key_path");
    if ((stat.mode & 0o077) !== 0) throw new Error("identity_key_permissions_too_open");
    privateKeyPem = readFileSync(privatePath, "utf8");
  } else {
    const generated = generateKeyPairSync("ed25519");
    privateKeyPem = generated.privateKey.export({ format: "pem", type: "pkcs8" }).toString();
    writeFileSync(privatePath, privateKeyPem, { mode: 0o600, flag: "wx" });
    chmodSync(privatePath, 0o600);
  }
  const privateKey = createPrivateKey(privateKeyPem);
  if (privateKey.asymmetricKeyType !== "ed25519") throw new Error("invalid_gateway_identity_key_type");
  const publicKey = createPublicKey(privateKey);
  const publicKeyRaw = publicKey.export({ format: "der", type: "spki" }).subarray(-32);
  const fingerprint = createHash("sha256").update(publicKeyRaw).digest("hex");
  return { privateKeyPem, publicKeyRaw, fingerprint };
}
