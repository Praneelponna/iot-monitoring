import type { Db } from '../database/db.js';
import { PARAMETER_KEYS, type ParamKey, type ParameterDefinition } from '../common/parameters.js';

interface Row {
  key: ParamKey; label: string; short_label: string; category: 'particulate' | 'fan'; value_type: 'number' | 'boolean';
  unit: string | null; unit_confirmed: boolean; required_by_default: boolean; min_valid: number | null; max_valid: number | null;
  display_order: number; description: string | null;
}

const toDef = (r: Row): ParameterDefinition => ({
  key: r.key, label: r.label, shortLabel: r.short_label, category: r.category, valueType: r.value_type, unit: r.unit,
  unitConfirmed: r.unit_confirmed, requiredByDefault: r.required_by_default, minValid: r.min_valid, maxValid: r.max_valid,
  displayOrder: r.display_order, description: r.description,
});

/** Parameter registry with a short-lived cache (definitions change rarely, read on every ingestion). */
export class ParametersService {
  private cache: { at: number; defs: ParameterDefinition[] } | null = null;
  constructor(private readonly db: Db, private readonly ttlMs = 30_000) {}

  async list(): Promise<ParameterDefinition[]> {
    if (this.cache && Date.now() - this.cache.at < this.ttlMs) return this.cache.defs;
    const rows = await this.db.query<Row>('SELECT * FROM iot.parameter_definitions ORDER BY display_order');
    const defs = rows.map(toDef);
    this.cache = { at: Date.now(), defs };
    return defs;
  }

  async byKey(): Promise<Map<ParamKey, ParameterDefinition>> {
    return new Map((await this.list()).map((d) => [d.key, d]));
  }

  async defaultRequired(): Promise<ParamKey[]> {
    const req = (await this.list()).filter((d) => d.requiredByDefault).map((d) => d.key);
    return req.length ? req : [...PARAMETER_KEYS];
  }

  invalidate(): void { this.cache = null; }
}
