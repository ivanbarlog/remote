import { createHash, randomBytes } from "node:crypto";

/** Tokens are stored only as SHA-256 hex. They carry 256 bits of randomness, so no salt or slow hash is needed. */
export function hashToken(token: string): string {
  return createHash("sha256").update(token, "utf8").digest("hex");
}

export function newToken(): string {
  return randomBytes(32).toString("base64url");
}
