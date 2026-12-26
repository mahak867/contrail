// What went wrong with a feed request, and what a person can do about it.
import { ApiError, explain } from "../data/api";

export type ProblemKind = "offline" | "busy" | "server" | "off" | "gone" | "other";
export interface Problem { kind: ProblemKind; text: string; /** For "busy": when to try again, in milliseconds. */ until?: number }

const WORDS: Record<string, string> = {
  too_many_uploads: "Too many photos are waiting to be posted. Try again tomorrow.",
  too_many_follows: "You follow as many people as Keepsky allows. Unfollow someone first.",
  too_many_blocks: "You've blocked as many people as Keepsky allows.",
  post_not_found: "This post isn't here any more.",
  comment_not_found: "This comment isn't here any more.",
  profile_not_found: "This profile isn't here any more.",
  account_not_found: "This person isn't on the feed any more.",
  blocked: "You can't follow this person.",
  no_account: "Pick a name for the feed first.",
  invite_invalid: "This code doesn't work any more. Ask your friend for a new one.",
  own_invite: "This is your own code. Send it to a friend.",
  request_not_found: "This request isn't here any more.",
  too_many_requests_waiting: "This person has too many requests waiting. Try again later.",
  friend_not_found: "You two aren't connected any more.",
  not_comparing: "You two aren't comparing any more.",
  premium_needed: "Starting a comparison is part of Premium.",
  bad_card: "Your totals couldn't be worked out. Check your flights for wrong dates.",
  bad_text: "That text is too long, or empty.",
  empty_post: "Add a photo or write something first.",
  bad_bio: "A bio is at most 160 characters on 4 lines.",
  bad_airport: "That airport code isn't known. Use three letters, like LHR.",
  bad_avatar: "That photo couldn't be used. Choose it again.",
  bad_flight: "That flight's details can't be posted. Choose another flight, or none.",
  bad_photo: "The photo didn't arrive. Try again.",
  too_large: "That photo is too large. Try another one.",
  not_an_image: "That photo couldn't be read. Try another one.",
  own_content: "This one is yours: delete it instead.",
  links_not_allowed: "Web addresses can't be posted. Take the link out and try again.",
  text_not_allowed: "That has a word that can't be posted. Change it and try again.",
};
const minutes = (ms: number) => { const m = Math.max(1, Math.ceil(ms / 60_000)); return m === 1 ? "a minute" : m < 90 ? `${m} minutes` : `about ${Math.round(m / 60)} hours`; };
export const waitText = (until: number, now: number): string => (until <= now ? "Try again now." : `Try again in ${minutes(until - now)}.`);

export function problem(e: unknown, now = Date.now()): Problem {
  if (!(e instanceof ApiError)) return { kind: "other", text: explain(e) };
  if (e.offline) return { kind: "offline", text: navigator.onLine ? "Keepsky can't be reached right now. Check your connection and try again." : "You're offline. Try again when you're connected." };
  if (e.code === "social_disabled") return { kind: "off", text: "The flight feed isn't switched on." };
  if (e.status === 429 && !WORDS[e.code]) {
    const until = now + (e.retryAfter ?? 60) * 1000;
    return { kind: "busy", text: `That's a lot at once. ${waitText(until, now)}`, until };
  }
  if (e.status === 404) return { kind: "gone", text: WORDS[e.code] ?? "This isn't here any more." };
  if (e.status >= 500) return { kind: "server", text: "Keepsky's server had a problem. Try again in a minute." };
  return { kind: "other", text: WORDS[e.code] ?? explain(e) };
}
