import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterAll, describe, expect, it, vi } from 'vitest';
import { createPushProvider } from '../src/notifications/push.provider.js';

const dir = mkdtempSync(join(tmpdir(), 'push-provider-'));
afterAll(() => rmSync(dir, { recursive: true, force: true }));

describe('createPushProvider', () => {
  it('is disabled when no credentials path is configured', () => {
    const log = { warn: vi.fn() };
    expect(createPushProvider(undefined, undefined, log).name).toBe('disabled');
    expect(log.warn).not.toHaveBeenCalled();
  });

  it('disables push (instead of crashing the API) when the credentials file is missing', () => {
    const log = { warn: vi.fn() };
    const p = createPushProvider(join(dir, 'does-not-exist.json'), 'proj', log);
    expect(p.name).toBe('disabled');
    expect(p.configured).toBe(false);
    expect(log.warn).toHaveBeenCalledOnce();
  });

  it('disables push when the file is not a service-account JSON', () => {
    const log = { warn: vi.fn() };
    const notJson = join(dir, 'broken.json');
    writeFileSync(notJson, '{ this is not json');
    expect(createPushProvider(notJson, 'proj', log).name).toBe('disabled');
    const wrongShape = join(dir, 'wrong.json');
    writeFileSync(wrongShape, JSON.stringify({ type: 'service_account', project_id: 'proj' }));
    expect(createPushProvider(wrongShape, 'proj', log).name).toBe('disabled');
    expect(log.warn).toHaveBeenCalledTimes(2);
  });

  it('an FCM init failure surfaces on send, never as an unhandled rejection', async () => {
    const unhandled = vi.fn();
    process.on('unhandledRejection', unhandled);
    try {
      const file = join(dir, 'bad-key.json');
      // Right shape, unusable key: firebase-admin rejects it during initialisation.
      writeFileSync(file, JSON.stringify({ project_id: 'proj', client_email: 'x@proj.iam.gserviceaccount.com', private_key: 'not-a-key' }));
      const p = createPushProvider(file, 'proj', { warn: vi.fn() });
      expect(p.name).toBe('fcm');
      await new Promise((r) => setTimeout(r, 1500)); // let the async initialisation settle
      await expect(p.send(['t'], { title: 'a', body: 'b', data: {}, critical: false })).rejects.toThrow();
      expect(unhandled).not.toHaveBeenCalled();
    } finally {
      process.off('unhandledRejection', unhandled);
    }
  });
});
