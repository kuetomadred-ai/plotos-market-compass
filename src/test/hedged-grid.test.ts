import { describe, expect, it } from 'vitest';
import { reachedLevel, visitedLevels, gridComment } from '../lib/hedged-grid';

class Simulation {
  anchor = 1000;
  current = 0;
  realized = 0;
  positions = new Map<string, { k: number; side: 'buy' | 'sell'; entry: number; tp: number }>();
  constructor() { this.open(0, 1000); }
  open(k: number, price: number) {
    for (const side of ['buy', 'sell'] as const) {
      const key = gridComment(k, side);
      if (!this.positions.has(key)) this.positions.set(key, { k, side, entry: price, tp: price + (side === 'buy' ? 20 : -20) });
    }
  }
  tick(price: number) {
    for (const [key, p] of this.positions) {
      if (p.side === 'buy' ? price >= p.tp : price <= p.tp) {
        this.realized += 20;
        this.positions.delete(key);
      }
    }
    const next = reachedLevel(this.anchor, this.current, price);
    for (const level of visitedLevels(this.current, next)) this.open(level, price);
    this.current = next;
  }
  net(price: number) {
    return this.realized + [...this.positions.values()].reduce((s, p) => s + (price - p.entry) * (p.side === 'buy' ? 1 : -1), 0);
  }
}

describe('English-spec hedged grid: continuous ticks, zero spread, one fixed lot', () => {
  for (const [move, expected] of [[100, -200], [200, -900], [300, -2100], [400, -3800]]) {
    it(`monotonic ${move} points has net ${expected}`, () => {
      if (move === undefined || expected === undefined) throw new Error('Missing scenario');
      const s = new Simulation();
      for (let x = 1; x <= move; x++) s.tick(1000 + x);
      expect(s.net(1000 + move)).toBe(expected);
    });
  }
  it('does not move at a fractional boundary or backfill a gap by default', () => {
    expect(reachedLevel(1000, 0, 1019.99)).toBe(0);
    expect(reachedLevel(1000, 0, 999)).toBe(0);
    expect(visitedLevels(0, reachedLevel(1000, 0, 1105))).toEqual([5]);
    expect(visitedLevels(0, -3, true)).toEqual([-1, -2, -3]);
  });
  it('keeps at most one position per side per level during repeated +40/-40 cycles', () => {
    const s = new Simulation();
    const counts: number[] = [];
    for (let cycle = 0; cycle < 10; cycle++) {
      for (let x = 1; x <= 40; x++) s.tick(1000 + x);
      for (let x = 39; x >= 0; x--) s.tick(1000 + x);
      const identities = [...s.positions.values()].map(p => gridComment(p.k, p.side));
      expect(new Set(identities).size).toBe(s.positions.size);
      counts.push(s.positions.size);
    }
    expect(new Set(counts).size).toBe(1);
    expect(s.positions.size).toBeLessThanOrEqual(6);
    expect(s.net(1000)).toBeGreaterThan(0);
  });
  it('restart retains the anchor, level and open-position identities without duplicates', () => {
    const old = new Simulation();
    for (let x = 1; x <= 57; x++) old.tick(1000 + x);
    const resumed = new Simulation();
    resumed.anchor = old.anchor; resumed.current = old.current;
    resumed.realized = old.realized; resumed.positions = new Map(old.positions);
    resumed.tick(1057);
    expect([...resumed.positions]).toEqual([...old.positions]);
    for (const price of [1060, 1040, 1020, 1000]) { old.tick(price); resumed.tick(price); }
    expect([...resumed.positions]).toEqual([...old.positions]);
    expect(resumed.net(1000)).toBe(old.net(1000));
  });
});