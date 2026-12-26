import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import "@fontsource-variable/inter/wght.css";
import "@fontsource-variable/nunito/wght.css";
import "./styles/tokens.css";
import "./styles/base.css";
import "./styles/ui.css";
import "./styles/shell.css";
import "./store/settings";
import { App } from "./app/App";
import { checkUnread } from "./feed/unread";
import { bringOver } from "./move/bring";
import { onFlightsEdited, refresh, start } from "./store/flights";
import { loadPlan } from "./premium/plan";
import { syncNow } from "./sync/sync";

createRoot(document.getElementById("root")!).render(<StrictMode><App /></StrictMode>);

void bringOver();
// Only someone who compares with a friend has this key; everyone else never loads the code behind it.
const shareTotals = () => { try { if (localStorage.getItem("contrail.card") === null) return; } catch { return; } void import("./friends/store").then((m) => m.keepFresh()).catch(() => undefined); };
let edited: ReturnType<typeof setTimeout> | undefined;
onFlightsEdited(() => { clearTimeout(edited); edited = setTimeout(shareTotals, 5_000); });
void start().then(() => { void syncNow(); void refresh(); shareTotals(); });
void loadPlan();
void checkUnread();
// Check again when the page comes back into view, and every minute while it is showing.
const tick = () => { if (!document.hidden) { void refresh(); void syncNow(); void loadPlan(); void checkUnread(); shareTotals(); } };
setInterval(tick, 60_000);
document.addEventListener("visibilitychange", tick);
addEventListener("online", () => { void refresh(); void syncNow(true); });
if ("serviceWorker" in navigator && import.meta.env.PROD) addEventListener("load", () => void navigator.serviceWorker.register("/sw.js").catch(() => undefined));
