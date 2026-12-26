// The name, address and contact email on the early access pages, in one place: change them here and the pages, their
// titles, what a shared link shows and the list's file name all follow. The pages write them as {{name}} and {{email}}.
export const NAME = "Keepsky";
export const ADDRESS = "https://keepsky.mahakf.xyz";
export const EMAIL = "keepsky@mahakf.xyz";

/** How much cheaper Premium is for people who join early, in percent. null until it's decided: then no number shows. */
export const EARLY_OFF: number | null = null;

export const fill = (html: string) => html.replaceAll("{{early}}", EARLY_OFF ? `early price, ${EARLY_OFF}% off` : "early price").replaceAll("{{name}}", NAME).replaceAll("{{email}}", EMAIL);
