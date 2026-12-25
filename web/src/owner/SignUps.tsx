import { useState } from "react";
import { APP_NAME } from "../core/brand";
import * as fmt from "../core/format";
import { priceLabel } from "../early/prices";
import { Button, Empty } from "../ui";
import type { SignUp, SignUps as List } from "./api";

const FIRST = 20, ORDER = ["high", "mid", "low", "free", null];
const joined = (s: number) => new Date(s * 1000).toLocaleString(undefined, { day: "numeric", month: "short", year: "numeric", hour: "numeric", minute: "2-digit" });

/** The server only takes emails that a spreadsheet can't mistake for a formula, and the answers are our own words. */
export const toCsv = (people: readonly SignUp[]): string => ["Email,Would pay a month,Joined", ...people.map((p) => `${p.email},"${priceLabel(p.price, p.currency)}",${new Date(p.joinedAt * 1000).toISOString()}`)].join("\r\n");
function download(people: readonly SignUp[]): void {
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob(["\ufeff", toCsv(people)], { type: "text/csv" }));
  a.download = `${APP_NAME.toLowerCase()}-early-access.csv`;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 10_000);
}

export function SignUps({ list }: { list: List }) {
  const [all, setAll] = useState(false), { count, people } = list, shown = all ? people : people.slice(0, FIRST);
  if (count === 0) return <Empty icon="users" title="Nobody has joined yet" level={3}>People who leave their email on the early access page show up here.</Empty>;
  const answers = [...list.answers].sort((a, b) => (a.currency ?? "~").localeCompare(b.currency ?? "~") || ORDER.indexOf(a.price) - ORDER.indexOf(b.price));
  return (
    <>
      <div className="stack">
        <h3>What they'd pay a month</h3>
        <ul className="own-answers">{answers.map((a) => <li key={`${a.price}${a.currency}`}><span>{priceLabel(a.price, a.currency)}</span><span className="own-bar-track" aria-hidden="true"><span style={{ width: `${(a.people / count) * 100}%` }} /></span><b className="num">{fmt.number(a.people)}</b></li>)}</ul>
      </div>
      <div className="stack">
        <div className="own-head"><h3>Emails</h3><Button kind="quiet" icon="fall" onClick={() => download(people)}>Download for a spreadsheet</Button></div>
        {shown.length < count && <p className="foot muted">Showing the newest {fmt.number(shown.length)} of {fmt.number(count)}.{people.length < count && ` The download has the newest ${fmt.number(people.length)}.`}</p>}
        <ul className="own-people" aria-label="Emails">{shown.map((p) => <li key={p.email}><span className="own-email">{p.email}</span><span className="foot muted"><span className="vh">Would pay: </span>{priceLabel(p.price, p.currency)}</span><span className="foot muted"><span className="vh">Joined </span>{joined(p.joinedAt)}</span></li>)}</ul>
        {shown.length < people.length && <Button kind="quiet" className="own-start" onClick={() => setAll(true)}>Show {people.length < count ? `the newest ${fmt.number(people.length)}` : `all ${fmt.number(count)}`}</Button>}
      </div>
    </>
  );
}
