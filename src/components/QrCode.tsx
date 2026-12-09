import { useMemo } from 'react';
import { create } from 'qrcode';

/** QR code vectoriel (SVG), net à toutes les tailles et à l'impression. */
export function QrCode({ value, size = 220, label, className }: { value: string; size?: number; label: string; className?: string }) {
  const { path, count } = useMemo(() => {
    const qr = create(value, { errorCorrectionLevel: 'M' });
    const n = qr.modules.size;
    let d = '';
    for (let y = 0; y < n; y++) {
      let x = 0;
      while (x < n) {
        if (!qr.modules.get(y, x)) { x++; continue; }
        const start = x;
        while (x < n && qr.modules.get(y, x)) x++;
        d += `M${start + 4} ${y + 4}h${x - start}v1h-${x - start}z`;
      }
    }
    return { path: d, count: n + 8 };
  }, [value]);
  return (
    <svg
      role="img"
      aria-label={label}
      viewBox={`0 0 ${count} ${count}`}
      width={size}
      height={size}
      shapeRendering="crispEdges"
      className={className}
    >
      <rect width={count} height={count} fill="#ffffff" />
      <path d={path} fill="#101828" />
    </svg>
  );
}
