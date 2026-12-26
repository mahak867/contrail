// Keepsky's own line icons on a 24-unit grid, drawn for this app. Decorative: the control that holds one names it.
import type { ReactNode } from "react";

/** The plane from above, nose up. Also drawn on canvases (PLANE_PATH). */
export const PLANE_PATH = "M12 1.6c.9 0 1.5 1.3 1.5 3.2v4.1l8 5v2.2l-8-2.5v4.6l2.3 1.8v1.7L12 20.6l-3.8 1.1V20l2.3-1.8v-4.6l-8 2.5v-2.2l8-5V4.8c0-1.9.6-3.2 1.5-3.2Z";
const P: Record<string, ReactNode> = {
  plane: <path d={PLANE_PATH} fill="currentColor" stroke="none" />,
  flights: <><path d="M3 19.5h18" /><path d="m4.2 11.4 2.9 3 12.3-4.6c1-.4 1.4-1.4 1-2.2-.4-.8-1.4-1.1-2.3-.8l-4 1.5-5.6-3.9-1.8.7 3.2 4.9-3.5 1.3-1.6-1.2Z" /></>,
  feed: <><rect x="3.5" y="4.5" width="17" height="15" rx="3.5" /><path d="m4 16 4.6-4.4a1.6 1.6 0 0 1 2.2 0L15.500 16" /><path d="m13.500 14 1.700-1.600a1.600 1.600 0 0 1 2.200 0l3 2.800" /><circle cx="15.500" cy="8.800" r="1.300" /></>,
  sky: <><circle cx="12" cy="12" r="8.500" /><circle cx="12" cy="12" r="4" opacity=".55" /><path d="M12 12 18 6" /><circle cx="12" cy="12" r="1" fill="currentColor" /></>,
  passport: <><rect x="5" y="3" width="14" height="18" rx="2.500" /><circle cx="12" cy="10.500" r="3.600" /><path d="M8.400 10.500h7.200M12 6.900c-2 2.200-2 5 0 7.200 2-2.200 2-5 0-7.200ZM9 17.800h6" /></>,
  settings: <><path d="M4 7h9M17.500 7H20M4 17h2.500M11 17h9" /><circle cx="15.200" cy="7" r="2.200" /><circle cx="8.700" cy="17" r="2.200" /></>,
  map: <><path d="m3.500 6.800 5.500-2.300 6 2.500 5.500-2.300v12.500L15 19.500l-6-2.500-5.500 2.300Z" /><path d="M9 4.500V17M15 7v12.500" /></>,
  globe: <><circle cx="12" cy="12" r="8.500" /><path d="M3.500 12h17M12 3.500c-3 2.600-4 5.300-4 8.500s1 5.900 4 8.500c3-2.600 4-5.300 4-8.500s-1-5.900-4-8.500Z" /></>,
  pause: <path d="M8.500 5.500v13M15.500 5.500v13" />,
  play: <path d="M8 5.200v13.600L19 12Z" />,
  plus: <path d="M12 5v14M5 12h14" />,
  search: <><circle cx="10.800" cy="10.800" r="6.300" /><path d="m15.500 15.500 4.500 4.500" /></>,
  close: <path d="m6 6 12 12M18 6 6 18" />,
  back: <path d="m14.500 5-7 7 7 7" />,
  next: <path d="m9.500 5 7 7-7 7" />,
  down: <path d="m5.500 9 6.500 6.500L18.500 9" />,
  more: <><circle cx="5.500" cy="12" r="1.600" fill="currentColor" stroke="none" /><circle cx="12" cy="12" r="1.600" fill="currentColor" stroke="none" /><circle cx="18.500" cy="12" r="1.600" fill="currentColor" stroke="none" /></>,
  heart: <path d="M12 20s-7.800-4.600-7.800-10.300A4.200 4.200 0 0 1 12 7.500a4.200 4.200 0 0 1 7.800 2.200C19.800 15.400 12 20 12 20Z" />,
  heartFill: <path d="M12 20s-7.800-4.600-7.800-10.300A4.200 4.200 0 0 1 12 7.500a4.200 4.200 0 0 1 7.800 2.200C19.800 15.400 12 20 12 20Z" fill="currentColor" />,
  comment: <path d="M20.300 11.600c0 4-3.700 7.200-8.300 7.200-1 0-2-.200-3-.500L4.300 20l1.300-3.700a6.600 6.600 0 0 1-1.900-4.700c0-4 3.700-7.200 8.300-7.200s8.300 3.200 8.300 7.200Z" />,
  share: <><path d="M12 14.500V3.500M8 7l4-3.800L16 7" /><path d="M6.500 11H6a2 2 0 0 0-2 2v5.500a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V13a2 2 0 0 0-2-2h-.500" /></>,
  trash: <path d="M4.500 6.500h15M9.500 6V4.200h5V6M6.500 6.500l.900 13h9.200l.900-13M10.300 10.500v5.500M13.700 10.500v5.500" />,
  refresh: <><path d="M19.500 12a7.500 7.500 0 1 1-2.300-5.400" /><path d="M19.700 3.500v4h-4" /></>,
  clock: <><circle cx="12" cy="12" r="8.300" /><path d="M12 7.500V12l3 2" /></>,
  check: <path d="m5 12.800 4.500 4.500L19 7.500" />,
  warn: <><path d="M12 4 2.900 19.500h18.200Z" /><path d="M12 10v4.500M12 17v.200" /></>,
  info: <><circle cx="12" cy="12" r="8.300" /><path d="M12 11v5M12 8v.200" /></>,
  user: <><circle cx="12" cy="8.500" r="3.800" /><path d="M4.800 19.800c.800-3.500 3.700-5.300 7.200-5.300s6.400 1.800 7.200 5.300" /></>,
  users: <><circle cx="9" cy="9" r="3.300" /><path d="M2.800 19c.600-3 3-4.600 6.200-4.600S14.600 16 15.200 19M15.500 5.900a3.300 3.300 0 0 1 0 6.200M17.500 14.800c2 .600 3.300 2 3.700 4.200" /></>,
  phone: <><rect x="6.500" y="2.800" width="11" height="18.400" rx="2.600" /><path d="M10.500 18.300h3" /></>,
  computer: <><rect x="3" y="4.500" width="18" height="12" rx="2" /><path d="M8.500 20h7M12 16.500V20" /></>,
  key: <><circle cx="8" cy="15.500" r="4" /><path d="m11 12.700 8.500-8.500M16 7.700l2.500 2.500" /></>,
  bell: <path d="M6 16.500V11a6 6 0 0 1 12 0v5.500l1.500 1.800h-15ZM10 20.500c.500.600 1.200.900 2 .900s1.500-.300 2-.900" />,
  camera: <><path d="M4 8.500h3.200L9 5.800h6l1.800 2.700H20a1 1 0 0 1 1 1v8.700a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V9.500a1 1 0 0 1 1-1Z" /><circle cx="12" cy="13.300" r="3.400" /></>,
  image: <><rect x="3.500" y="4.500" width="17" height="15" rx="3" /><path d="m4 16.500 5-4.800 4.500 4.300 2.500-2.300 4 3.800" /></>,
  flag: <path d="M5.500 21V4M5.500 4.500c4-2 7 2 13 0v9c-6 2-9-2-13 0" />,
  block: <><circle cx="12" cy="12" r="8.300" /><path d="m6.200 6.200 11.600 11.600" /></>,
  lock: <><rect x="5" y="10.500" width="14" height="9.500" rx="2.500" /><path d="M8 10.500V8a4 4 0 0 1 8 0v2.500" /></>,
  star: <path d="m12 3.800 2.500 5.200 5.700.800-4.100 4 1 5.700L12 16.800l-5.100 2.700 1-5.700-4.100-4 5.700-.800Z" />,
  sun: <><circle cx="12" cy="12" r="4" /><path d="M12 2.800v2.400M12 18.800v2.400M2.800 12h2.400M18.800 12h2.400M5.500 5.500l1.700 1.700M16.800 16.800l1.700 1.700M18.500 5.500l-1.700 1.700M7.200 16.800l-1.700 1.700" /></>,
  rain: <><path d="M7.200 14.500a3.700 3.700 0 0 1-.3-7.400 5.200 5.200 0 0 1 10-.4 3.900 3.900 0 0 1 .3 7.800Z" /><path d="m9 17.500-1 2.500M12.700 17.500l-1 2.500M16.400 17.500l-1 2.500" /></>,
  moon: <path d="M19.800 14.500A8.300 8.300 0 0 1 9.500 4.200a8.300 8.300 0 1 0 10.300 10.300Z" />,
  locate: <path d="M20.500 3.500 3.500 10.800l7.300 2.400 2.400 7.300Z" />,
  target: <><circle cx="12" cy="12" r="6.500" /><path d="M12 2.500v4M12 17.500v4M2.500 12h4M17.500 12h4" /></>,
  minus: <path d="M5 12h14" />,
  home: <path d="m3.800 11.500 8.200-7 8.200 7M6 10v9.500h4.500V14h3v5.500H18V10" />,
  offline: <path d="M3.500 3.500l17 17M8.500 15.300a5 5 0 0 1 5.200-1.200M5.500 11.800a9.500 9.500 0 0 1 4-2.300M13 9.200a9.500 9.500 0 0 1 5.500 2.600M2.800 8.500a13.500 13.500 0 0 1 3.400-2.200M10.500 5.200a13.500 13.500 0 0 1 10.700 3.300M12 18.500v.200" />,
  edit: <path d="M4.500 19.500 5.500 15 16 4.500l3.500 3.500L9 18.500ZM14 6.500l3.500 3.500" />,
  copy: <><rect x="8" y="8" width="12" height="12" rx="2.500" /><path d="M16 8V6.500A2.500 2.500 0 0 0 13.500 4h-7A2.500 2.500 0 0 0 4 6.500v7A2.500 2.500 0 0 0 6.500 16H8" /></>,
  filter: <path d="M4 7h16M7 12h10M10 17h4" />,
  up: <path d="M12 19V5.500M6 11l6-6 6 6" />,
  fall: <path d="M12 5v13.500M6 13l6 6 6-6" />,
  bag: <><rect x="6" y="7.500" width="12" height="12.500" rx="2.500" /><path d="M9.500 7.500V4h5v3.500M9.800 11v5.500M14.200 11v5.500" /></>,
  external: <path d="M13.500 4.500h6v6M19 5l-8.500 8.500M10 5.500H6.500a2 2 0 0 0-2 2v10a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V14" />,
};
export type IconName = keyof typeof P & string;
export function Icon({ name, size = 22, stroke = 1.8 }: { name: IconName; size?: number; stroke?: number }) {
  return (
    <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={stroke} strokeLinecap="round" strokeLinejoin="round" aria-hidden="true" focusable="false">
      {P[name]}
    </svg>
  );
}
