// Géométrie des plans de salle : position des sièges autour des tables.
// Coordonnées dans le repère du plan (unités ≈ pixels, origine en haut à gauche).

export type TableKind = 'round' | 'rect' | 'row' | 'chair';

export interface TableShape {
  kind: TableKind;
  x: number;
  y: number;
  width: number;
  height: number;
  rotation: number;
  seat_count: number;
}

export const SEAT_RADIUS = 14;
const GAP = 22;

function rotate(px: number, py: number, cx: number, cy: number, deg: number): [number, number] {
  if (!deg) return [px, py];
  const a = (deg * Math.PI) / 180;
  const dx = px - cx;
  const dy = py - cy;
  return [cx + dx * Math.cos(a) - dy * Math.sin(a), cy + dx * Math.sin(a) + dy * Math.cos(a)];
}

const round2 = (v: number) => Math.round(v * 100) / 100;

/** Positions des sièges d'une table, numérotés à partir de 1 dans l'ordre renvoyé. */
export function seatPositions(t: TableShape): Array<{ seat_number: number; x: number; y: number }> {
  const n = Math.max(0, Math.floor(t.seat_count));
  const out: Array<{ seat_number: number; x: number; y: number }> = [];
  for (let j = 0; j < n; j++) {
    let px: number;
    let py: number;
    if (t.kind === 'round') {
      const r = t.width / 2 + GAP;
      const angle = (2 * Math.PI * j) / n - Math.PI / 2;
      px = t.x + r * Math.cos(angle);
      py = t.y + r * Math.sin(angle);
    } else if (t.kind === 'rect') {
      // Moitié des sièges en haut (gauche → droite), moitié en bas (droite → gauche) :
      // la numérotation fait le tour de la table, les voisins restent adjacents.
      const top = Math.ceil(n / 2);
      const bottom = n - top;
      if (j < top) {
        px = t.x - t.width / 2 + (t.width * (j + 0.5)) / top;
        py = t.y - t.height / 2 - GAP + 6;
      } else {
        const k = j - top;
        px = t.x + t.width / 2 - (t.width * (k + 0.5)) / Math.max(bottom, 1);
        py = t.y + t.height / 2 + GAP - 6;
      }
    } else if (t.kind === 'row') {
      px = t.x - t.width / 2 + (t.width * (j + 0.5)) / n;
      py = t.y;
    } else {
      px = t.x;
      py = t.y;
    }
    const [rx, ry] = rotate(px, py, t.x, t.y, t.kind === 'round' ? 0 : t.rotation);
    out.push({ seat_number: j + 1, x: round2(rx), y: round2(ry) });
  }
  return out;
}

/** Dimensions par défaut d'une nouvelle table. */
export function defaultTableSize(kind: TableKind, seats: number): { width: number; height: number } {
  switch (kind) {
    case 'round': return { width: seats <= 6 ? 90 : 120, height: seats <= 6 ? 90 : 120 };
    case 'rect': return { width: Math.max(80, Math.ceil(seats / 2) * 44), height: 50 };
    case 'row': return { width: Math.max(46, seats * 46), height: 20 };
    default: return { width: 30, height: 30 };
  }
}

export function tableLabelPrefix(kind: TableKind): string {
  return kind === 'row' ? 'R' : kind === 'chair' ? 'C' : 'T';
}
