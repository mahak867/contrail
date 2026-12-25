// The owner's private page (owner.html, at /owner). Not part of the installed app: the service worker keeps none of it.
import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import "@fontsource-variable/inter/wght.css";
import "@fontsource-variable/nunito/wght.css";
import "../styles/tokens.css";
import "../styles/base.css";
import "../styles/ui.css";
import "./owner.css";
import "../store/settings";
import { APP_NAME } from "../core/brand";
import { OwnerPage } from "./OwnerPage";

document.title = `Owner's view · ${APP_NAME}`;
createRoot(document.getElementById("root")!).render(<StrictMode><OwnerPage /></StrictMode>);
