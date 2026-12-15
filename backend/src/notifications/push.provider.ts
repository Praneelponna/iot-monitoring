import { readFileSync } from 'node:fs';

export interface PushMessage {
  title: string;
  body: string;
  data: Record<string, string>;
  critical: boolean;
}

export interface PushResult { token: string; ok: boolean; invalidToken?: boolean; error?: string }

export interface PushProvider {
  readonly name: string;
  readonly configured: boolean;
  send(tokens: string[], message: PushMessage): Promise<PushResult[]>;
}

/** Used when Firebase credentials are not configured: nothing is sent, deliveries are recorded as skipped. */
export class DisabledPushProvider implements PushProvider {
  readonly name = 'disabled';
  readonly configured = false;
  async send(tokens: string[]): Promise<PushResult[]> {
    return tokens.map((token) => ({ token, ok: false, error: 'push not configured' }));
  }
}

/** Test double that records messages instead of sending them. */
export class RecordingPushProvider implements PushProvider {
  readonly name = 'recording';
  readonly configured = true;
  readonly sent: { tokens: string[]; message: PushMessage }[] = [];
  async send(tokens: string[], message: PushMessage): Promise<PushResult[]> {
    this.sent.push({ tokens, message });
    return tokens.map((token) => ({ token, ok: true }));
  }
}

const INVALID_TOKEN_CODES = new Set([
  'messaging/registration-token-not-registered',
  'messaging/invalid-registration-token',
  'messaging/invalid-argument',
]);

export interface FcmServiceAccount { project_id?: string; client_email: string; private_key: string }

export type PushLog = { warn: (obj: object, msg: string) => void };

/**
 * Chooses the push provider at startup. A missing, unreadable or malformed credentials
 * file disables push with a clear warning instead of failing later (or crashing the API):
 * alerts are still stored, shown in the app and sent over realtime.
 */
export function createPushProvider(credentialsPath: string | undefined, projectId: string | undefined, log: PushLog): PushProvider {
  if (!credentialsPath) return new DisabledPushProvider();
  let account: FcmServiceAccount;
  try {
    const parsed = JSON.parse(readFileSync(credentialsPath, 'utf8')) as Partial<FcmServiceAccount>;
    if (typeof parsed.client_email !== 'string' || typeof parsed.private_key !== 'string') {
      throw new Error('not a Firebase service-account JSON (client_email / private_key missing)');
    }
    account = parsed as FcmServiceAccount;
  } catch (err) {
    log.warn({ credentialsPath, reason: (err as Error).message }, 'FCM credentials unusable — push notifications DISABLED');
    return new DisabledPushProvider();
  }
  return new FcmPushProvider(account, projectId);
}

/**
 * Firebase Cloud Messaging via firebase-admin, from a service-account JSON
 * (FCM_CREDENTIALS_PATH). Not verified against a real Firebase project in this build.
 */
export class FcmPushProvider implements PushProvider {
  readonly name = 'fcm';
  readonly configured = true;
  private messaging: Promise<import('firebase-admin/messaging').Messaging>;

  constructor(account: FcmServiceAccount, projectId?: string) {
    this.messaging = (async () => {
      const { initializeApp, cert, getApps } = await import('firebase-admin/app');
      const { getMessaging } = await import('firebase-admin/messaging');
      const app = getApps()[0] ?? initializeApp({
        credential: cert({ projectId: account.project_id, clientEmail: account.client_email, privateKey: account.private_key }),
        projectId: projectId ?? account.project_id,
      });
      return getMessaging(app);
    })();
    // An initialisation failure (e.g. a malformed private key) surfaces on the first send,
    // where dispatch logs it. Never let it become an unhandled rejection that stops the API.
    this.messaging.catch(() => {});
  }

  async send(tokens: string[], m: PushMessage): Promise<PushResult[]> {
    const messaging = await this.messaging;
    const out: PushResult[] = [];
    for (let i = 0; i < tokens.length; i += 500) {
      const chunk = tokens.slice(i, i + 500);
      const res = await messaging.sendEachForMulticast({
        tokens: chunk,
        notification: { title: m.title, body: m.body },
        data: m.data,
        android: {
          priority: m.critical ? 'high' : 'normal',
          // Uses FCM's default channel; create a dedicated channel in the app before naming one here.
          notification: { tag: m.data.dedupeTag },
        },
        apns: {
          headers: { 'apns-priority': m.critical ? '10' : '5', 'apns-collapse-id': (m.data.dedupeTag ?? '').slice(0, 64) },
          payload: { aps: { sound: m.critical ? 'default' : undefined, threadId: m.data.poleId } },
        },
      });
      res.responses.forEach((r, idx) => {
        const token = chunk[idx]!;
        if (r.success) out.push({ token, ok: true });
        else out.push({ token, ok: false, invalidToken: INVALID_TOKEN_CODES.has(r.error?.code ?? ''), error: r.error?.message });
      });
    }
    return out;
  }
}
