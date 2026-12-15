import { PARAMETER_KEYS, isParamKey, type ParamKey, type PoleStatus } from '../common/parameters.js';

/**
 * Pure status evaluation — the single source of truth for Active / Partial / Offline.
 *
 * Rules from the presentation:
 *   ACTIVE  — all required IoT parameters are being received
 *   PARTIAL — only some required parameters are being received
 *   OFFLINE — no required parameters are being received
 *
 * "Being received" is judged per parameter: a parameter counts when a valid value for it
 * arrived within the freshness window. One missing packet therefore never flips a pole
 * to Offline; it takes a full window without data. The window is configuration.
 */
export type StatusReason =
  | 'all_parameters_fresh'
  | 'missing_parameters'
  | 'never_reported'
  | 'no_recent_data'
  | 'connected_no_valid_parameters';

export interface StatusInput {
  requiredParameters: readonly ParamKey[];
  /** ISO timestamps (or Dates) of the newest valid value per parameter. */
  paramLastSeen: Partial<Record<string, string | Date | null>>;
  lastContactAt: Date | null;
  freshnessSeconds: number;
  now: Date;
}

export interface StatusResult {
  status: PoleStatus;
  reason: StatusReason;
  missing: ParamKey[];
  fresh: ParamKey[];
}

export const STATUS_REASON_TEXT: Record<StatusReason, string> = {
  all_parameters_fresh: 'All required parameters received',
  missing_parameters: 'Some required parameters are not being received',
  never_reported: 'Device has never reported',
  no_recent_data: 'No data received within the freshness window',
  connected_no_valid_parameters: 'Device is connecting but sending no valid parameters',
};

export function normaliseRequired(required: readonly string[] | null | undefined): ParamKey[] {
  const valid = (required ?? []).filter(isParamKey);
  // De-duplicate while keeping canonical order; empty/invalid config falls back to all parameters.
  const set = new Set(valid);
  const ordered = PARAMETER_KEYS.filter((k) => set.has(k));
  return ordered.length > 0 ? ordered : [...PARAMETER_KEYS];
}

export function evaluateStatus(input: StatusInput): StatusResult {
  const required = normaliseRequired(input.requiredParameters);
  const windowMs = input.freshnessSeconds * 1000;
  const nowMs = input.now.getTime();

  const fresh: ParamKey[] = [];
  const missing: ParamKey[] = [];
  let everSeen = false;
  for (const key of required) {
    const raw = input.paramLastSeen[key];
    const seen = raw ? new Date(raw).getTime() : NaN;
    if (!Number.isNaN(seen)) everSeen = true;
    if (!Number.isNaN(seen) && nowMs - seen <= windowMs) fresh.push(key);
    else missing.push(key);
  }

  if (missing.length === 0) return { status: 'active', reason: 'all_parameters_fresh', missing, fresh };
  if (fresh.length > 0) return { status: 'partial', reason: 'missing_parameters', missing, fresh };

  // Nothing fresh → OFFLINE; the reason helps investigate connectivity.
  const contactFresh = input.lastContactAt !== null && nowMs - input.lastContactAt.getTime() <= windowMs;
  let reason: StatusReason;
  if (contactFresh) reason = 'connected_no_valid_parameters';
  else if (!everSeen && input.lastContactAt === null) reason = 'never_reported';
  else reason = 'no_recent_data';
  return { status: 'offline', reason, missing, fresh };
}

export function sameMembers(a: readonly string[], b: readonly string[]): boolean {
  if (a.length !== b.length) return false;
  const s = new Set(a);
  return b.every((x) => s.has(x));
}
