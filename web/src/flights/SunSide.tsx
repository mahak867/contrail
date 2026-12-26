// "Window side": which side of the cabin gets the sun and when, to pick a seat for the view or for the shade.
import type { CSSProperties, ReactElement } from "react";
import { landing, takeoff } from "../core/clock";
import * as fmt from "../core/format";
import type { Flight } from "../core/models";
import { flightSun, seatWords, sunHeadline, sunMinutes, sunnySide, type Light } from "../core/sunside";
import { Card, cx, Icon } from "../ui";
import { PLANE_PATH } from "../ui/icons";

const NAMES: Record<Light, string> = { left: "Left", right: "Right", other: "Ahead, behind or overhead", dark: "Sun down" };

export function SunSide({ f }: { f: Flight }): ReactElement | null {
  const p = flightSun(f), off = takeoff(f), total = p.parts.reduce((n, x) => n + x.minutes, 0), main = sunnySide(p), seat = seatWords(f, p);
  // An airport whose place isn't known would give a made-up answer.
  if (!total || [f.departure.airport, f.arrival.airport].some((a) => !a.lat && !a.lon)) return null;
  const side = (s: "left" | "right") => (
    <div className={cx("sun-side", s, main === s && "main")}>
      <span className="foot muted">{s === "left" ? "Left, A seats" : "Right side"}</span>
      <b className="num" aria-hidden="true">{fmt.duration(p[s] * 60)}</b><span className="vh">{fmt.spokenDuration(p[s] * 60)} of sun</span>
    </div>
  );
  return (
    <Card title="Window side" icon="sun" className="sun">
      <p><b>{sunHeadline(p)}</b></p>
      {sunMinutes(p) > 0 && (
        <>
          <div className="sun-cabin" style={{ "--l": p.left / total, "--r": p.right / total } as CSSProperties}>
            {side("left")}
            <svg viewBox="0 0 24 24" width="76" height="76" aria-hidden="true"><path d={PLANE_PATH} /></svg>
            {side("right")}
          </div>
          <div className="sun-flight">
            <div className="sun-strip" role="img" aria-label={`From takeoff to landing: ${p.parts.map((x) => `${NAMES[x.light].toLowerCase()}, ${fmt.spokenDuration(x.minutes * 60)}`).join("; ")}`}>
              {p.parts.map((x, i) => <i key={i} className={x.light} style={{ flexGrow: x.minutes }} />)}
            </div>
            <div className="spread caption muted num"><span>{fmt.time(off, f.departure.airport.tz)} takeoff</span><span>{fmt.time(landing(f), f.arrival.airport.tz)} landing</span></div>
            <ul className="sun-key caption muted" aria-hidden="true">{(["left", "right", "other", "dark"] as const).filter((l) => p.parts.some((x) => x.light === l)).map((l) => <li key={l}><i className={l} />{NAMES[l]}</li>)}</ul>
          </div>
        </>
      )}
      {p.events.length > 0 && <ul className="sun-events foot">{p.events.slice(0, 3).map((e) => <li key={e.at}><Icon name={e.kind === "sunrise" ? "sun" : "moon"} size={16} />{e.kind === "sunrise" ? "Sunrise" : "Sunset"} about {fmt.duration(Math.max(0, e.at - off))} after takeoff{e.side ? `, on the ${e.side}` : ""}</li>)}</ul>}
      {seat && <p className="sun-seat foot"><b>{seat}</b></p>}
      <p className="caption muted">Worked out from the shortest route and the sun's position. The real route can differ a little.</p>
    </Card>
  );
}
