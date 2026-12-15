import type { PoleStatus } from '../common/parameters.js';

/**
 * Events published on the internal bus and relayed to Socket.IO clients.
 * `siteId` scopes delivery: admins receive everything, site workers only their sites.
 */
export type BusEvent =
  | { type: 'pole.reading.updated'; poleId: string; siteId: string | null; data: Record<string, unknown> }
  | { type: 'pole.status.changed'; poleId: string; siteId: string | null; data: StatusChangedPayload }
  | { type: 'alert.created' | 'alert.updated' | 'alert.resolved'; poleId: string; siteId: string | null; data: Record<string, unknown> }
  | { type: 'pole.metadata.updated'; poleId: string; siteId: string | null; data: Record<string, unknown> }
  | { type: 'user.sessions.revoked'; userId: string };

export interface StatusChangedPayload {
  poleId: string;
  poleCode: string;
  siteId: string | null;
  previousStatus: PoleStatus | null;
  status: PoleStatus;
  reason: string;
  missingParameters: string[];
  changedAt: string;
}

/** Client-facing event names (pole.<status> is emitted alongside pole.status.changed). */
export const CLIENT_EVENTS = [
  'pole.reading.updated',
  'pole.status.changed',
  'pole.offline',
  'pole.partial',
  'pole.active',
  'pole.metadata.updated',
  'alert.created',
  'alert.updated',
  'alert.resolved',
] as const;
