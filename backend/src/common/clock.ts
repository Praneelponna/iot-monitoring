/** Injectable clock so status freshness can be tested without waiting. */
export interface Clock { now(): Date }
export const systemClock: Clock = { now: () => new Date() };

export class FakeClock implements Clock {
  constructor(private t = new Date()) {}
  now(): Date { return new Date(this.t); }
  set(d: Date): void { this.t = new Date(d); }
  advance(ms: number): void { this.t = new Date(this.t.getTime() + ms); }
}
