/** The six IoT parameters defined in the presentation (snake_case = DB column names). */
export const PARAMETER_KEYS = ['pm10_inlet', 'pm10_outlet', 'pm25_inlet', 'pm25_outlet', 'fan_in', 'fan_out'] as const;
export type ParamKey = (typeof PARAMETER_KEYS)[number];
export const isParamKey = (k: string): k is ParamKey => (PARAMETER_KEYS as readonly string[]).includes(k);

export const POLE_STATUSES = ['active', 'partial', 'offline'] as const;
export type PoleStatus = (typeof POLE_STATUSES)[number];

export type ParamValues = Record<ParamKey, number | null>;
export const emptyValues = (): ParamValues => ({
  pm10_inlet: null, pm10_outlet: null, pm25_inlet: null, pm25_outlet: null, fan_in: null, fan_out: null,
});

export interface ParameterDefinition {
  key: ParamKey;
  label: string;
  shortLabel: string;
  category: 'particulate' | 'fan';
  valueType: 'number' | 'boolean';
  unit: string | null;
  unitConfirmed: boolean;
  requiredByDefault: boolean;
  minValid: number | null;
  maxValid: number | null;
  displayOrder: number;
  description: string | null;
}
