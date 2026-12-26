// Drops on the glass. They sit, join, grow heavy and run the way the phone leans; a finger wipes them off. Pixels; y is down.
export interface Drop { x: number; y: number; r: number; vx: number; vy: number; left: number; seed: number }
export class Wet {
  drops: Drop[] = [];
  /** Mist on the glass, 0 to 1, in cells. */
  readonly mist: Float32Array;
  constructor(public w: number, public h: number, readonly cols = 32, readonly rows = 48, private rnd: () => number = Math.random) { this.mist = new Float32Array(cols * rows); }
  private add(x: number, y: number, r: number): void { if (this.drops.length < 230) this.drops.push({ x, y, r, vx: 0, vy: 0, left: 0, seed: this.rnd() }); }
  /** A pane that has been out in it for a while. */
  soak(rain: number): void { const n = Math.round((this.w * this.h) / 2100 * rain); for (let i = 0; i < n; i++) this.add(this.rnd() * this.w, this.rnd() * this.h, 1.3 + this.rnd() ** 3.2 * 8); this.mist.fill(0.16 * rain); }
  /** `lean`: which way is down on the glass, 1 for straight down. */
  step(dt: number, rain: number, lean: { x: number; y: number }): void {
    const { w, h } = this;
    for (let n = rain * dt * ((w * h) / 26_000); n > 0; n--) if (this.rnd() < n) this.add(this.rnd() * w, this.rnd() * h, 1.3 + this.rnd() ** 3.2 * 7);
    for (const d of this.drops) {
      // Small drops hold on to the glass; big ones let go.
      const pull = Math.max(0, d.r - 4.6) * 34, hold = Math.exp(-dt * 3.2);
      d.vx = d.vx * hold + (lean.x * pull + (this.rnd() - 0.5) * pull * 0.5) * dt * 3.2; d.vy = d.vy * hold + lean.y * pull * dt * 3.2;
      const step = Math.hypot(d.vx, d.vy) * dt;
      if (step < 0.01) { if (rain < 0.05) d.r -= dt * 0.25; continue; }
      d.x += d.vx * dt; d.y += d.vy * dt; d.left += step;
      // It leaves a line of beads behind, and shrinks by what it leaves.
      if (d.left > d.r * 2.6) { d.left = 0; const r = d.r * (0.16 + this.rnd() * 0.16); this.add(d.x - d.vx * dt, d.y - d.r * 1.1, r); d.r = Math.max(2, d.r - r * r * 0.03); }
      this.clear(d.x, d.y, d.r * 1.3, 0.8);
      for (const o of this.drops) if (o !== d && o.r > 0 && o.r <= d.r && Math.hypot(o.x - d.x, o.y - d.y) < d.r + o.r * 0.6) { d.r = Math.min(10, Math.cbrt(d.r ** 3 + o.r ** 3)); o.r = 0; }
    }
    this.drops = this.drops.filter((d) => d.r > 0.4 && d.x > -20 && d.x < w + 20 && d.y > -20 && d.y < h + 20);
    for (let i = 0; i < this.mist.length; i++) this.mist[i] = this.mist[i]! + (0.2 * rain - this.mist[i]!) * Math.min(1, dt * 0.05);
  }
  private clear(x: number, y: number, r: number, by: number): void {
    const cw = this.w / this.cols, ch = this.h / this.rows;
    for (let j = Math.max(0, Math.floor((y - r) / ch)); j <= Math.min(this.rows - 1, (y + r) / ch); j++) for (let i = Math.max(0, Math.floor((x - r) / cw)); i <= Math.min(this.cols - 1, (x + r) / cw); i++) {
      const far = Math.hypot((i + 0.5) * cw - x, (j + 0.5) * ch - y);
      if (far < r + cw * 0.5) this.mist[j * this.cols + i]! *= 1 - by * Math.min(1, Math.max(0.2, 1.3 - far / r));
    }
  }
  /** A finger along the glass: a clear stripe, with some water pushed to its lower edge. */
  wipe(x: number, y: number, r = 24): void {
    let took = 0;
    this.drops = this.drops.filter((d) => { const gone = Math.hypot(d.x - x, d.y - y) < r + d.r * 0.4; if (gone) took += d.r ** 3; return !gone; });
    this.clear(x, y, r, 1);
    if (took > 160) this.add(x + (this.rnd() - 0.5) * r, y + r * 1.05, Math.min(7, Math.cbrt(took)));
  }
}
