import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import { parse } from '../common/errors.js';
import { principalOf } from '../auth/guards.js';
import type { AppContext } from '../app.js';

const ALERT_TYPES = ['pole_offline', 'pole_partial', 'pole_recovered', 'missing_sensor_data', 'device_communication_failure', 'pm_threshold'] as const;

export async function notificationRoutes(app: FastifyInstance, ctx: AppContext) {
  const auth = { preHandler: ctx.guards.authenticate };

  /** Registers (or re-assigns) an FCM device token for the signed-in user. */
  app.post('/notifications/tokens', auth, async (req, reply) => {
    const b = parse(z.object({
      token: z.string().min(10).max(4096),
      platform: z.enum(['android', 'ios', 'web']),
      deviceLabel: z.string().max(120).optional(),
    }).strict(), req.body);
    await ctx.db.query(
      `INSERT INTO iot.notification_tokens (user_id, token, platform, device_label)
       VALUES ($1, $2, $3, $4)
       ON CONFLICT (token) DO UPDATE SET user_id = EXCLUDED.user_id, platform = EXCLUDED.platform,
              device_label = EXCLUDED.device_label, last_seen_at = now()`,
      [principalOf(req).id, b.token, b.platform, b.deviceLabel ?? null],
    );
    return reply.status(204).send();
  });

  app.delete('/notifications/tokens', auth, async (req, reply) => {
    const b = parse(z.object({ token: z.string().min(10).max(4096) }).strict(), req.body);
    await ctx.db.query('DELETE FROM iot.notification_tokens WHERE token = $1 AND user_id = $2', [b.token, principalOf(req).id]);
    return reply.status(204).send();
  });

  app.get('/notifications/preferences', auth, async (req) => {
    const row = await ctx.db.one<{ push_enabled: boolean; min_severity: string; muted_types: string[] }>(
      'SELECT push_enabled, min_severity, muted_types FROM iot.notification_preferences WHERE user_id = $1',
      [principalOf(req).id],
    );
    return {
      preferences: {
        pushEnabled: row?.push_enabled ?? true,
        minSeverity: row?.min_severity ?? 'info',
        mutedTypes: row?.muted_types ?? [],
      },
      pushProvider: ctx.notifier.providerName,
    };
  });

  app.put('/notifications/preferences', auth, async (req) => {
    const b = parse(z.object({
      pushEnabled: z.boolean(),
      minSeverity: z.enum(['critical', 'warning', 'info']),
      mutedTypes: z.array(z.enum(ALERT_TYPES)).max(ALERT_TYPES.length),
    }).strict(), req.body);
    await ctx.db.query(
      `INSERT INTO iot.notification_preferences (user_id, push_enabled, min_severity, muted_types)
       VALUES ($1, $2, $3, $4)
       ON CONFLICT (user_id) DO UPDATE SET push_enabled = EXCLUDED.push_enabled, min_severity = EXCLUDED.min_severity,
              muted_types = EXCLUDED.muted_types`,
      [principalOf(req).id, b.pushEnabled, b.minSeverity, b.mutedTypes],
    );
    return { preferences: b };
  });
}
