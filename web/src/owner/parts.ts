// Every page of the web app, for the list on the owner's page. test/owner.test.tsx fails when src/app/App.tsx has a
// page that isn't here.
import type { IconName } from "../ui";

export const APP_PARTS: { to: string; label: string; about: string; icon: IconName }[] = [
  { to: "/", label: "Flights", about: "Your trips, and each flight on a globe, a detailed map or satellite pictures", icon: "flights" },
  { to: "/?add=1", label: "Add a flight", about: "By flight number, or typed in", icon: "plus" },
  { to: "/sky", label: "Sky", about: "What's flying overhead", icon: "sky" },
  { to: "/passport", label: "Passport", about: "Distance, hours, airports and countries", icon: "passport" },
  { to: "/feed", label: "Feed", about: "Posts, comments, trending and everyone's profiles", icon: "feed" },
  { to: "/feed?compose=1", label: "New post", about: "A photo, a caption and a flight", icon: "edit" },
  { to: "/activity", label: "Activity", about: "Likes, comments and new followers", icon: "bell" },
  { to: "/premium", label: "Premium", about: "What the paid plan adds", icon: "star" },
  { to: "/link", label: "Connect your phone", about: "Flights in sync, and one feed account on every device", icon: "phone" },
  { to: "/settings", label: "Settings", about: "Look, units, live data and the feed account", icon: "settings" },
  { to: "/early-access", label: "Early access page", about: "Where people join the sign-up list", icon: "users" },
];
