/** Pure grid math: price units, never symbol _Point units. */
export function reachedLevel(anchor: number, current: number, bid: number, step = 20): number {
  if (!(step > 0)) throw new Error('Positive step required');
  if (bid >= anchor + (current + 1) * step) return Math.floor((bid - anchor) / step);
  if (bid <= anchor + (current - 1) * step) return Math.ceil((bid - anchor) / step);
  return current;
}
export function visitedLevels(current: number, reached: number, backfill = false): number[] {
  if (current === reached) return [];
  if (!backfill) return [reached];
  const direction = reached > current ? 1 : -1;
  const levels: number[] = [];
  for (let k = current + direction; direction > 0 ? k <= reached : k >= reached; k += direction) levels.push(k);
  return levels;
}
export function gridComment(level: number, side: 'buy' | 'sell'): string {
  return `G|${level}|${side === 'buy' ? 'B' : 'S'}`;
}