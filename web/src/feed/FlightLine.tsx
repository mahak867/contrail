// The flight a photo was taken on, drawn as its route: two airports and the arc between them. On a post it lies over
// the foot of the photo and draws itself once, the first time it comes into view.
import { airports } from "../core/airports";
import { flights } from "../store/flights";
import { useStore } from "../store/store";
import { cx, Icon } from "../ui";
import type { FlightTag } from "./types";

type Tag = Pick<FlightTag, "number" | "from" | "to">;
export function FlightLine({ flight: f, over }: { flight: Tag; /** Lies on a photo. */ over?: boolean }) {
  // City names arrive with the airport list.
  useStore(flights, (s) => s.ready);
  const city = (code: string) => airports?.get(code)?.city;
  return (
    <span className={cx("feed-line", over && "over")}>
      <span className="feed-line-end"><b className="code">{f.from}</b><small className="truncate">{city(f.from) ?? "\u00a0"}</small></span>
      <span className="vh"> to </span>
      <span className="feed-line-mid">
        <svg viewBox="0 0 120 26" aria-hidden="true">
          <path className="feed-line-ahead" d="M4 22 Q60 -6 116 22" />
          <path className="feed-line-flown" d="M4 22 Q60 -6 116 22" pathLength={1} />
          <circle cx={4} cy={22} r={2.6} /><circle cx={116} cy={22} r={2.6} />
        </svg>
        <span className="feed-line-plane"><Icon name="plane" size={18} /></span>
        <span className="feed-line-number code">{f.number}</span>
      </span>
      <span className="feed-line-end last"><b className="code">{f.to}</b><small className="truncate">{city(f.to) ?? "\u00a0"}</small></span>
    </span>
  );
}
