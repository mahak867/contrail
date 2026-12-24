import qrcode from "qrcode-generator";
import { useMemo } from "react";

/** A QR code drawn as one SVG path, always dark on white so cameras read it in dark mode too. */
export function Qr({ text, label }: { text: string; label: string }) {
  const { path, n } = useMemo(() => {
    const q = qrcode(0, "M");
    q.addData(text); q.make();
    const n = q.getModuleCount();
    let path = "";
    for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) if (q.isDark(y, x)) path += `M${x + 4} ${y + 4}h1v1h-1z`;
    return { path, n: n + 8 };
  }, [text]);
  return <svg className="set-qr" viewBox={`0 0 ${n} ${n}`} role="img" aria-label={label} shapeRendering="crispEdges"><rect width={n} height={n} fill="#fff" /><path d={path} fill="#0b1220" /></svg>;
}
