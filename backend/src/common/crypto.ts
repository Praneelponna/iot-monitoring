import { createHash, randomBytes, timingSafeEqual } from 'node:crypto';

/** 256-bit random secret, base64url encoded (device keys, refresh tokens). */
export const randomSecret = (bytes = 32): string => randomBytes(bytes).toString('base64url');

/** High-entropy secrets are hashed with SHA-256 (a slow KDF is unnecessary and would throttle ingestion). */
export const sha256 = (value: string): string => createHash('sha256').update(value).digest('hex');

export function safeEqualHex(a: string, b: string): boolean {
  const ab = Buffer.from(a, 'hex');
  const bb = Buffer.from(b, 'hex');
  return ab.length === bb.length && ab.length > 0 && timingSafeEqual(ab, bb);
}

export function safeEqualString(a: string, b: string): boolean {
  return safeEqualHex(sha256(a), sha256(b));
}
