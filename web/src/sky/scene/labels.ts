// Where each name goes beside its plane: under it, over it or to a side, wherever nothing else is. The first in the list choose first.
export interface Spot { id: string; x: number; y: number; r: number; w: number; h: number }
export interface Box { x: number; y: number; w: number; h: number }
const over = (a: Box, b: Box) => Math.abs(a.x - b.x) * 2 < a.w + b.w && Math.abs(a.y - b.y) * 2 < a.h + b.h;
export function placeNames(list: Spot[], area: { w: number; h: number }, taken: Box[] = [], last?: Map<string, number>): Map<string, { x: number; y: number; side: number }> {
  const out = new Map<string, { x: number; y: number; side: number }>(), used = [...taken];
  for (const s of list) used.push({ x: s.x, y: s.y, w: s.r * 1.1, h: s.r * 0.9 });
  for (const s of list) {
    const gap = s.r * 0.62 + 5, at: [number, number][] = [[s.x, s.y + gap + s.h / 2], [s.x, s.y - gap - s.h / 2], [s.x + s.r + 4 + s.w / 2, s.y], [s.x - s.r - 4 - s.w / 2, s.y]];
    // The side it had last time first, so names don't hop about.
    const was = last?.get(s.id), order = was === undefined ? [0, 1, 2, 3] : [was, ...[0, 1, 2, 3].filter((i) => i !== was)];
    for (const i of order) {
      const b = { x: at[i]![0], y: at[i]![1], w: s.w, h: s.h };
      if (b.x - b.w / 2 < 6 || b.x + b.w / 2 > area.w - 6 || b.y - b.h / 2 < 6 || b.y + b.h / 2 > area.h - 6 || used.some((u) => over(u, b))) continue;
      used.push(b); out.set(s.id, { x: b.x, y: b.y, side: i }); break;
    }
  }
  return out;
}
