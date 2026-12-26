// The places that have satellite land to stand on. Elsewhere the round chart stays.
import { distanceKm, type Coord } from "../../core/geo";
import { readJSON } from "../../store/store";
import type { SkyWeather } from "./SkyScene";
import type { Pack } from "./world";
const PACKS: (Coord & Pack)[] = [{ lat: 12.9941, lon: 80.1709, far: "/sky/MAA-far.webp", near: "/sky/MAA-near.webp", high: "/sky/MAA-high.webp", top: 1.075 }];
/** Land is centred on its airport, so it only fits a place close by. */
export const landNear = (at: Coord): Pack | null => PACKS.find((p) => distanceKm(p, at) < 1.5) ?? null;
/** Weather for the first pictures, set by hand. The real reading replaces it. */
export const trialWeather = (): SkyWeather => { const rain = readJSON<number>("contrail.sky.rain", 0); return { rain, cloud: rain ? 0.95 : 0.62, wind: { from: 230, kmh: rain ? 34 : 16 } }; };
