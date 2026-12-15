import { PARAMETER_KEYS, type ParamKey, type PoleStatus } from '../common/parameters.js';

/** Columns shared by every pole query (never selects device_key_hash). */
export const POLE_COLUMNS = `
  p.id, p.pole_code, p.name, p.location_text, p.latitude, p.longitude, p.coordinates_verified, p.site_id,
  p.device_id, p.device_key_rotated_at, p.installation_date, p.installation_notes, p.config,
  p.monitoring_enabled, p.is_demo, p.created_at, p.updated_at,
  st.code AS site_code, st.name AS site_name,
  s.status, s.status_reason, s.status_changed_at, s.missing_parameters, s.required_parameters,
  s.pm10_inlet, s.pm10_outlet, s.pm25_inlet, s.pm25_outlet, s.fan_in, s.fan_out,
  s.param_last_seen, s.last_reading_id, s.last_reading_at, s.last_contact_at, s.last_evaluated_at, s.freshness_seconds`;

export const POLE_FROM = `
  FROM iot.poles p
  JOIN iot.pole_latest_state s ON s.pole_id = p.id
  LEFT JOIN iot.sites st ON st.id = p.site_id`;

export interface PoleRow {
  id: string; pole_code: string; name: string | null; location_text: string; latitude: number | null; longitude: number | null;
  coordinates_verified: boolean; site_id: string | null; device_id: string; device_key_rotated_at: Date;
  installation_date: string | Date | null; installation_notes: string | null; config: PoleConfig;
  monitoring_enabled: boolean; is_demo: boolean; created_at: Date; updated_at: Date;
  site_code: string | null; site_name: string | null;
  status: PoleStatus; status_reason: string; status_changed_at: Date; missing_parameters: string[]; required_parameters: string[];
  pm10_inlet: number | null; pm10_outlet: number | null; pm25_inlet: number | null; pm25_outlet: number | null;
  fan_in: number | null; fan_out: number | null; param_last_seen: Record<string, string>;
  last_reading_id: number | null; last_reading_at: Date | null; last_contact_at: Date | null; last_evaluated_at: Date | null;
  freshness_seconds: number; distance_km?: number;
}

export interface PoleConfig {
  requiredParameters?: ParamKey[];
  freshnessSeconds?: number;
  expectedIntervalSeconds?: number;
}

export interface ReadingValueDto { value: number | null; receivedAt: string | null; fresh: boolean }

export interface PoleStateDto {
  status: PoleStatus;
  statusReason: string;
  statusChangedAt: string;
  missingParameters: string[];
  requiredParameters: string[];
  readings: Record<ParamKey, ReadingValueDto>;
  lastReadingId: number | null;
  lastReadingAt: string | null;
  lastContactAt: string | null;
  lastEvaluatedAt: string | null;
  freshnessSeconds: number;
}

const iso = (d: Date | null | undefined) => (d ? new Date(d).toISOString() : null);

export function toStateDto(r: PoleRow, now: Date): PoleStateDto {
  const readings = {} as Record<ParamKey, ReadingValueDto>;
  for (const k of PARAMETER_KEYS) {
    const seen = r.param_last_seen?.[k] ?? null;
    readings[k] = {
      value: r[k] ?? null,
      receivedAt: seen,
      fresh: seen !== null && now.getTime() - new Date(seen).getTime() <= r.freshness_seconds * 1000,
    };
  }
  return {
    status: r.status,
    statusReason: r.status_reason,
    statusChangedAt: iso(r.status_changed_at)!,
    missingParameters: r.missing_parameters,
    requiredParameters: r.required_parameters,
    readings,
    lastReadingId: r.last_reading_id,
    lastReadingAt: iso(r.last_reading_at),
    lastContactAt: iso(r.last_contact_at),
    lastEvaluatedAt: iso(r.last_evaluated_at),
    freshnessSeconds: r.freshness_seconds,
  };
}

export function toPoleDto(r: PoleRow, now: Date, opts: { admin: boolean }) {
  const installation = r.installation_date instanceof Date ? r.installation_date.toISOString().slice(0, 10) : r.installation_date;
  return {
    id: r.id,
    poleCode: r.pole_code,
    name: r.name,
    locationText: r.location_text,
    latitude: r.latitude,
    longitude: r.longitude,
    coordinatesVerified: r.coordinates_verified,
    site: r.site_id ? { id: r.site_id, code: r.site_code, name: r.site_name } : null,
    installationDate: installation,
    installationNotes: r.installation_notes,
    monitoringEnabled: r.monitoring_enabled,
    isDemo: r.is_demo,
    config: r.config ?? {},
    ...(opts.admin ? { deviceId: r.device_id, deviceKeyRotatedAt: iso(r.device_key_rotated_at) } : {}),
    ...(r.distance_km !== undefined ? { distanceKm: Math.round(r.distance_km * 1000) / 1000 } : {}),
    createdAt: iso(r.created_at),
    updatedAt: iso(r.updated_at),
    state: toStateDto(r, now),
  };
}

export type PoleDto = ReturnType<typeof toPoleDto>;
