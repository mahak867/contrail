// What the server's feed routes answer (backend/src/social.ts, profiles.ts, activity.ts). Times are milliseconds.
// Fields this file doesn't know are ignored.

export interface Avatar { url: string; thumbURL: string | null }
export interface Author { id: string; displayName: string; avatar?: Avatar | null }
export interface FlightTag { number: string; airline: string | null; from: string; to: string; date: string; aircraft: string | null; registration: string | null }
export interface Photo { url: string; thumbURL: string | null; width: number; height: number; tint?: string | null }
export interface Post {
  id: string;
  author: Author;
  caption: string;
  flight: FlightTag | null;
  photo: Photo | null;
  likes: number;
  comments: number;
  likedByMe: boolean;
  mine: boolean;
  /** "held" only ever shows on your own posts. */
  status: string;
  createdAt: number;
}
export interface PostPage { posts: Post[]; next: string | null }
export interface Comment { id: string; author: Author; text: string; status: string; createdAt: number; mine: boolean; canDelete: boolean }

export interface Trend { key: string; posts: number; authors: number; likes: number }
export interface Trending { airports: Trend[]; aircraft: Trend[]; hours: number; computedAt: number | null }
export interface Topic { kind: "airport" | "aircraft"; key: string }
export type Scope = "foryou" | "following" | "all" | "routes" | "mine";

export interface Person { id: string; displayName: string; avatar: Avatar | null; bio: string; homeAirport: string | null; followers: number; posts: number; followedByMe: boolean; isMe: boolean }
export interface Suggestion extends Person { reason: string; reasonCode: string | null }
export interface Profile {
  id: string;
  displayName: string;
  bio: string;
  homeAirport: string | null;
  avatar: Avatar | null;
  isPrivate: boolean;
  createdAt: number;
  /** The travel counts are null where a private profile keeps them back. */
  stats: { posts: number; followers: number; following: number; flights: number | null; airports: number | null; routes: number | null; countries: number | null };
  viewer: { isMe: boolean; following: boolean; followsMe: boolean; blockedByMe: boolean; canSeeDetails: boolean };
}
export interface GridPost { id: string; photo: Photo | null; flight: { number: string; from: string; to: string } | null; likes: number; comments: number; status: string; createdAt: number }

export interface ActivityGroup {
  key: string;
  kind: "like" | "comment" | "follow" | "mention";
  actors: { id: string; displayName: string; following: boolean }[];
  count: number;
  post: { id: string; thumbURL: string | null } | null;
  text: string | null;
  mentionIn: "comment" | "post" | null;
  createdAt: number;
  unread: boolean;
  newestId: number;
  oldestId: number;
}
export type ReportReason = "spam" | "offensive" | "unsafe" | "other";
