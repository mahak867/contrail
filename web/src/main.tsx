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
import { refresh, start } from "./store/flights";
import { loadPlan } from "./premium/plan";
import { syncNow } from "./sync/sync";

createRoot(document.getElementById("root")!).render(<StrictMode><App /></StrictMode>);

void bringOver();
void start().then(() => { void syncNow(); void refresh(); });
void loadPlan();
void checkUnread();
// Check again when the page comes back into view, and every minute while it is showing.
const tick = () => { if (!document.hidden) { void refresh(); void syncNow(); void loadPlan(); void checkUnread(); } };
setInterval(tick, 60_000);
document.addEventListener("visibilitychange", tick);
addEventListener("online", () => { void refresh(); void syncNow(true); });
if ("serviceWorker" in navigator && import.meta.env.PROD) addEventListener("load", () => void navigator.serviceWorker.register("/sw.js").catch(() => undefined));
