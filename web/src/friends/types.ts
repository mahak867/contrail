// Friends and what two of them compare. A friend is someone who follows you and whom you follow (the feed's follows).
import type { Avatar } from "../feed/types";

/** The totals a person's own device works out from their saved flights. Never the flights themselves. */
export interface Totals { flights: number; km: number; hours: number; countries: number; airports: number; longestKm: number }
export interface Card { all: Totals; year: Totals }
/** on: both said yes. asked: waiting for them. asks: they are waiting for you. off: nobody has asked. */
export type Comparing = "on" | "asked" | "asks" | "off";
export interface Friend { id: string; displayName: string; avatar: Avatar | null; comparing: Comparing; totals: Totals | null }
export interface Request { id: string; displayName: string; avatar: Avatar | null; via: "link" | "code" }
export interface Invite { code: string; url: string; expiresAt: number }
export interface FriendsList { friends: Friend[]; requests: Request[]; invite: Invite | null }
export interface Comparison { friend: { id: string; displayName: string; avatar: Avatar | null }; year: number; me: Card; them: Card; bothBeenTo: string[] }
