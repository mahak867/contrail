// The name, address and contact email on the early access pages, in one place: change them here and the pages, their
// titles, what a shared link shows and the list's file name all follow. The pages write them as {{name}} and {{email}}.
export const NAME = "Contrail";
export const ADDRESS = "https://contrail.mahakf.xyz";
export const EMAIL = "contrail@mahakf.xyz";

export const fill = (html: string) => html.replaceAll("{{name}}", NAME).replaceAll("{{email}}", EMAIL);
