import { describe, expect, it } from "vitest";
import { ANA, feedData, id, MEI, pictureFor } from "../e2e/fixtures/feed";
import { SCENES } from "../e2e/fixtures/scenes";
import type { Flight } from "../src/core/models";
import { append, frame, local, newer, okId, okTint, withFresh, withLike } from "../src/feed/pages";
import { canPost, headline, hue, initial, joinActivity, length, longTime, okBio, okComment, okName, postable, routesOf, sections, shortTime, tagOf, tidy } from "../src/feed/text";

const NOW = Date.UTC(2026, 11, 24, 12), T = NOW / 1000, d = feedData(NOW);
const place = (iata: string, tz = "UTC") => ({ iata, icao: "", name: iata, city: iata, country: "", lat: 0, lon: 0, tz });
const flight = (num: string, a: string, b: string, at: number, more: Partial<Flight> = {}): Flight => ({
  id: num, number: num, airlineName: "Velair", airlineIATA: "VL", departure: { airport: place(a), scheduled: at }, arrival: { airport: place(b), scheduled: at + 3600 },
  phase: "arrived", phaseIsReported: false, events: [], source: "live", ...more,
});

describe("text limits", () => {
  it("counts an emoji as one character, as the server does", () => { expect(length("a✈️🛫")).toBe(4); expect(length("🛫🛫")).toBe(2); });
  it("tidies like the server: spaces, line breaks and invisible characters", () => {
    expect(tidy("  a \u200b b \r\n\r\n\r\n\r\n c\u202e ")).toBe("a b\n\nc");
  });
  it("checks names, comments, bios and posts", () => {
    expect([okName("A"), okName(" Al "), okName("a\nb"), okName("x".repeat(31))]).toEqual([false, true, false, false]);
    expect([okComment("  "), okComment("hi"), okComment("x".repeat(301))]).toEqual([false, true, false]);
    expect([okBio(""), okBio("a\nb\nc\nd"), okBio("a\nb\nc\nd\ne")]).toEqual([true, true, false]);
    expect([canPost("", false), canPost("", true), canPost("hi", false), canPost("🛫".repeat(500), false), canPost("x".repeat(501), true)]).toEqual([false, true, true, true, false]);
  });
});

describe("times", () => {
  it("is short beside a name and in full for a screen reader", () => {
    const ago = (ms: number) => [shortTime(NOW - ms, NOW), longTime(NOW - ms, NOW)];
    expect(ago(20_000)).toEqual(["now", "just now"]);
    expect(ago(12 * 60_000)).toEqual(["12m", "12 minutes ago"]);
    expect(ago(3600_000)).toEqual(["1h", "1 hour ago"]);
    expect(ago(3 * 86400_000)).toEqual(["3d", "3 days ago"]);
    expect(shortTime(NOW - 10 * 86400_000, NOW)).toMatch(/14/);
    expect(shortTime(NOW - 400 * 86400_000, NOW)).toMatch(/2025/);
    expect(shortTime(NOW + 5000, NOW)).toBe("now");
  });
});

describe("flights in posts", () => {
  it("sends the number, route, day and plane, and nothing private", () => {
    const f = flight("vl0012", "DEL", "LHR", Date.UTC(2026, 11, 20, 20) / 1000, { seat: "12A", bookingCode: "ABC123", notes: "x", aircraft: { model: " Airbus A350-900 ", registration: "g-vlra" } });
    f.departure.airport.tz = "Asia/Kolkata";
    expect(tagOf(f)).toEqual({ number: "VL 12", airline: "Velair", from: "DEL", to: "LHR", date: "2026-12-21", aircraft: "Airbus A350-900", registration: "G-VLRA" });
  });
  it("refuses what the server would", () => { expect(tagOf(flight("VL 1", "DEL", "DEL", T))).toBeNull(); expect(tagOf(flight("nonsense", "DEL", "LHR", T))).toBeNull(); expect(tagOf(flight("VL 1", "", "LHR", T))).toBeNull(); });
  it("offers only the person's own recent flights, never samples or friends'", () => {
    const own = [flight("VL 1", "DEL", "LHR", T - 9e5), flight("VL 2", "DEL", "LHR", T - 1e4), flight("VL 3", "DEL", "LHR", T + 9e5), flight("VL 4", "DEL", "LHR", T - 1e4, { source: "demo" }), flight("VL 5", "DEL", "LHR", T - 1e4, { friendName: "Mei" }), flight("VL 6", "DEL", "LHR", T - 400 * 86400)];
    expect(postable(own, T).map((f) => f.number)).toEqual(["VL 2", "VL 1"]);
  });
  it("counts a route once in either direction, newest first", () => {
    expect(routesOf([flight("VL 1", "LHR", "DEL", 1), flight("VL 2", "DEL", "LHR", 2), flight("VL 3", "SIN", "BOM", 3), flight("VL 4", "AAA", "BBB", 4, { source: "demo" })])).toEqual(["BOM-SIN", "DEL-LHR"]);
  });
});

describe("pages of posts", () => {
  const [a, b, c] = d.posts as [typeof d.posts[0], typeof d.posts[0], typeof d.posts[0]];
  it("never lists a post twice", () => expect(append(["a", "b"], ["b", "c", "c"])).toEqual(["a", "b", "c"]));
  it("calls only later posts new, not older ones that moved up or your own", () => {
    const late = { ...c, id: "late", createdAt: NOW }, own = { ...late, id: "own", mine: true };
    expect(newer([a, b], [late, own, c, a]).map((p) => p.id)).toEqual(["late"]);
  });
  it("keeps your own new post on top for an hour", () => {
    expect(withFresh(["x"], [{ ...a, id: "mine", createdAt: NOW - 60_000 }], NOW)).toEqual(["mine", "x"]);
    expect(withFresh(["x"], [{ ...a, id: "mine", createdAt: NOW - 2 * 3600_000 }], NOW)).toEqual(["x"]);
    expect(withFresh(["mine"], [{ ...a, id: "mine", createdAt: NOW }], NOW)).toEqual(["mine"]);
  });
  it("moves the like count once however often it is applied", () => {
    const on = withLike(b, true);
    expect([on.likes, on.likedByMe, withLike(on, true).likes, withLike(on, false).likes]).toEqual([119, true, 119, 118]);
    expect(withLike({ ...b, likes: 0, likedByMe: true }, false).likes).toBe(0);
  });
  it("frames photos as portrait, square or landscape", () => expect([frame({ width: 1, height: 5 }), frame({ width: 10, height: 10 }), frame({ width: 40, height: 9 }), frame({ width: 0, height: 0 })]).toEqual([0.8, 1, 1.6, 1.6]));
  it("uses only this site's address for photos", () => {
    expect(local("https://elsewhere.example/ph/x/full?exp=1&sig=2")).toBe("/ph/x/full?exp=1&sig=2");
    expect([local(null), local("javascript:alert(1)"), local("data:text/html,x")]).toEqual([null, null, null]);
    expect([okTint("#A1b2c3"), okTint("red"), okTint(null)]).toEqual(["#A1b2c3", undefined, undefined]);
    expect([okId(ANA.id), okId("short"), okId("../".padEnd(22, "a"))]).toEqual([true, false, false]);
  });
});

describe("people", () => {
  it("has an initial and a steady colour", () => {
    expect([initial("  ana"), initial("🛫 7up"), initial("✈")]).toEqual(["A", "7", "?"]);
    expect(hue(ANA.id)).toBe(hue(ANA.id));
    // FeedRules.avatarHue in the phone app: ((7 * 31 + 97) * 31 + 98) % 6
    expect(hue("ab")).toBe(((7 * 31 + 97) * 31 + 98) % 6);
  });
});

describe("activity", () => {
  const [likes, follow, comment, mention, two] = d.activity as typeof d.activity;
  it("says what happened", () => {
    expect(headline(likes!)).toEqual({ who: "Ana Lima", rest: "and 12 others liked your post" });
    expect(headline(follow!).rest).toBe("started following you");
    expect(headline(comment!).rest).toBe("commented on your post");
    expect(headline(mention!).rest).toBe("mentioned you in a comment");
    expect(headline(two!).rest).toBe("and Ella Okafor started following you");
    expect(headline({ ...likes!, actors: [likes!.actors[0]!], count: 2 }).rest).toBe("and 1 other liked your post");
    expect(headline({ ...likes!, actors: [], count: 1 }).who).toBe("Someone");
  });
  it("puts new things first, then by day", () => {
    const today = { ...comment!, key: "t", unread: false, createdAt: NOW - 1000 };
    expect(sections([...d.activity, today], NOW).map((s) => [s.title, s.groups.length])).toEqual([["New", 3], ["Today", 1], ["This week", 2], ["Earlier", 1]]);
  });
  it("joins one post's likes across pages", () => {
    const page = [{ ...likes!, actors: [{ id: MEI.id, displayName: "Mei Tan", following: false }], count: 20, oldestId: 3 }];
    const out = joinActivity([{ ...likes!, actors: likes!.actors.slice(0, 1) }], page);
    expect(out).toHaveLength(1);
    expect([out[0]!.count, out[0]!.oldestId, out[0]!.actors.map((a) => a.displayName)]).toEqual([20, 3, ["Ana Lima", "Mei Tan"]]);
  });
});

describe("the made-up feed", () => {
  it("has ids the server could have made, and a drawing for every photo", () => {
    for (const p of [...d.posts, d.wordsOnly, d.mine]) {
      expect(p.id).toMatch(/^[A-Za-z0-9_-]{22}$/);
      if (p.photo) expect(pictureFor(local(p.photo.url)!.split("?")[0]!)).toContain("<svg");
    }
    expect(new Set(d.posts.map((p) => p.author.id)).size).toBe(6);
    expect(Object.values(SCENES).every((s) => !/href|<script|<image/.test(s.svg))).toBe(true);
    expect(id("x")).toHaveLength(22);
  });
});
