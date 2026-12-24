import type { ReactNode } from "react";
import { Link } from "../app/router";
import { Icon } from "../ui";
import type { Feature } from "./plan";
import "./premium.css";

/** Stands where a Premium feature would be: what it is, and the way to it. Shown only once plans are on. */
export function Locked({ feature, title, children }: { feature: Feature; title: string; children?: ReactNode }) {
  return <section className="card pr-locked"><h2 className="card-title"><Icon name="lock" size={15} stroke={2.2} />{title}</h2>{children && <p className="foot muted">{children}</p>}<Link to={`/premium?for=${feature}`} className="btn btn-tint btn-small">See Premium</Link></section>;
}
