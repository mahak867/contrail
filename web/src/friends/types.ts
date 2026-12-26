// Friends and what two of them compare. A friend is someone who follows you and whom you follow (the feed's follows).
import type { Avatar } from "../feed/types";

/** The totals a person's own device works out from their saved flights. Never the flights themselves. */
export interface Totals { flights: number; km: number; hours: number; countries: number; airports: number; longestKm: number }
/** What a device sends once its person said yes to comparing (backend/src/friends.ts, cleanCard). */
export interface Card { all: Totals; year: { year: number } & Totals; countries: string[] }
/** on: both said yes. asked: waiting for them. asks: they are waiting for you. off: nobody has asked. */
export type Comparing = "on" | "asked" | "asks" | "off";
export interface Person { id: string; displayName: string; avatar: Avatar | null }
export interface Friend extends Person { comparing: Comparing; totals: Totals | null }
export interface Request extends Person { via: "link" | "code" }
export interface Invite { code: string; expiresAt: number }
/** `mayAsk`: starting a comparison is part of Premium; answering one never is. `sharing`: this account compares with someone. */
export interface FriendsList { friends: Friend[]; requests: Request[]; invite: Invite | null; mayAsk: boolean; sharing: boolean }
/** `year` totals are null for someone who hasn't opened Keepsky since New Year. */
export interface Side { all: Totals; year: Totals | null }
export interface Comparison { friend: Person; year: number; me: Side; them: Side; bothBeenTo: string[] }
