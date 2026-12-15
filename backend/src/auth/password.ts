import { hash, verify } from '@node-rs/argon2';

// argon2id with OWASP-recommended baseline parameters (19 MiB, t=2, p=1).
const OPTS = { memoryCost: 19_456, timeCost: 2, parallelism: 1 } as const;

export const hashPassword = (plain: string): Promise<string> => hash(plain, OPTS);

export async function verifyPassword(hashed: string, plain: string): Promise<boolean> {
  try { return await verify(hashed, plain); } catch { return false; }
}

/** Used when the account does not exist so response timing does not reveal valid emails. */
let dummyHash: Promise<string> | null = null;
export async function burnPasswordCheck(plain: string): Promise<void> {
  dummyHash ??= hashPassword('dummy-password-for-timing-equalisation');
  await verifyPassword(await dummyHash, plain);
}

export const PASSWORD_POLICY = { minLength: 10, maxLength: 128 } as const;
