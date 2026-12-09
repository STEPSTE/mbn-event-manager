// Plan de salle (lecture et actions de placement) en SVG accessible :
// chaque siège est un bouton focalisable doté d'une description textuelle,
// l'état n'est jamais transmis par la seule couleur (motifs et symboles).
import { useState, type KeyboardEvent } from 'react';
import { Minus, Plus, RotateCcw } from 'lucide-react';
import { cn } from '@/lib/cn';
import type { PlanElement, PlanSeat, PlanTable } from '../lib/types';
import { SEAT_RADIUS } from '../lib/geometry';
import { SEAT_ZONE } from '../lib/labels';

export type SeatVisual = 'free' | 'free_admin' | 'free_student' | 'reserved' | 'temporary' | 'confirmed' | 'present' | 'blocked' | 'disabled';

export function seatVisual(s: PlanSeat): SeatVisual {
  if (s.occupant) {
    if (s.occupant.present) return 'present';
    return s.occupant.assignment_status === 'confirmed' ? 'confirmed' : 'temporary';
  }
  if (s.state === 'disabled') return 'disabled';
  if (s.state === 'blocked') return 'blocked';
  if (s.zone === 'reserved') return 'reserved';
  if (s.zone === 'admin') return 'free_admin';
  if (s.zone === 'student') return 'free_student';
  return 'free';
}

export const SEAT_STYLES: Record<SeatVisual, { fill: string; stroke: string; text: string; label: string; dash?: string }> = {
  free: { fill: '#ffffff', stroke: '#8a94a3', text: '#101828', label: 'Libre' },
  free_admin: { fill: '#fbf3e1', stroke: '#9a6b12', text: '#101828', label: 'Libre — prioritaire Administration', dash: '4 2' },
  free_student: { fill: '#eef3fb', stroke: '#3F6FD0', text: '#101828', label: 'Libre — réservée étudiants', dash: '4 2' },
  reserved: { fill: 'url(#hatch)', stroke: '#5b6472', text: '#101828', label: 'Réservée (hors attribution)' },
  temporary: { fill: '#C08A1E', stroke: '#7a5c22', text: '#101828', label: 'Provisoire (paiement en attente)' },
  confirmed: { fill: '#8C2A47', stroke: '#5c1a2e', text: '#ffffff', label: 'Confirmée' },
  present: { fill: '#1E8A6E', stroke: '#164B3C', text: '#ffffff', label: 'Présent' },
  blocked: { fill: '#3a4250', stroke: '#101828', text: '#ffffff', label: 'Bloquée' },
  disabled: { fill: '#f1f1f1', stroke: '#c4c4c4', text: '#9a9a9a', label: 'Désactivée', dash: '2 2' },
};

export function seatDescription(s: PlanSeat): string {
  const v = SEAT_STYLES[seatVisual(s)].label;
  const parts = [`Siège ${s.code}`, v];
  if (s.occupant) {
    parts.push(`${s.occupant.name} (${s.occupant.category_label}, ${s.occupant.pass_name}, ${s.occupant.reference})`);
    if (s.occupant.locked) parts.push('placement verrouillé');
  } else if (s.zone !== 'general') parts.push(`zone ${SEAT_ZONE[s.zone] ?? s.zone}`);
  if (s.is_accessible) parts.push('accessible PMR');
  if (s.block_reason) parts.push(`motif : ${s.block_reason}`);
  return parts.join(' — ');
}

export function SeatLegend({ compact }: { compact?: boolean }) {
  const order: SeatVisual[] = ['free', 'free_admin', 'free_student', 'reserved', 'temporary', 'confirmed', 'present', 'blocked', 'disabled'];
  return (
    <ul className={cn('flex flex-wrap gap-x-4 gap-y-2 text-xs text-night', compact && 'gap-x-3')} aria-label="Légende du plan">
      {order.map((k) => (
        <li key={k} className="flex items-center gap-1.5">
          <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden>
            <defs><Hatch /></defs>
            <circle cx="8" cy="8" r="6.5" fill={SEAT_STYLES[k].fill} stroke={SEAT_STYLES[k].stroke} strokeWidth="1.5" strokeDasharray={SEAT_STYLES[k].dash} />
            {k === 'blocked' && <path d="M5 5l6 6M11 5l-6 6" stroke="#fff" strokeWidth="1.5" />}
            {k === 'present' && <path d="M5 8.5l2 2 4-4.5" stroke="#fff" strokeWidth="1.6" fill="none" />}
          </svg>
          {SEAT_STYLES[k].label}
        </li>
      ))}
      <li className="flex items-center gap-1.5"><span aria-hidden className="font-bold">♿</span> Accessible</li>
      <li className="flex items-center gap-1.5"><span aria-hidden className="inline-block size-2.5 rounded-full bg-night ring-2 ring-white" /> Placement verrouillé</li>
    </ul>
  );
}

function Hatch() {
  return (
    <pattern id="hatch" width="6" height="6" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">
      <rect width="6" height="6" fill="#e5e7eb" />
      <line x1="0" y1="0" x2="0" y2="6" stroke="#6b7280" strokeWidth="2" />
    </pattern>
  );
}

export function PlanElements({ elements }: { elements: PlanElement[] }) {
  return (
    <>
      {elements.map((e) => (
        <g key={e.id} transform={`rotate(${e.rotation || 0} ${e.x} ${e.y})`}>
          <rect x={e.x - e.width / 2} y={e.y - e.height / 2} width={e.width} height={e.height} rx={6}
            fill={e.type === 'stage' ? '#101828' : e.type === 'entrance' ? '#164B3C' : '#e7e1d6'}
            stroke={e.type === 'stage' ? '#D4AF67' : 'none'} strokeWidth={2} />
          {e.label && (
            <text x={e.x} y={e.y} textAnchor="middle" dominantBaseline="central" fontSize={Math.min(22, e.height * 0.45)}
              fill={e.type === 'stage' ? '#D4AF67' : e.type === 'entrance' ? '#fff' : '#101828'} fontWeight={600}>
              {e.label}
            </text>
          )}
        </g>
      ))}
    </>
  );
}

export function TableShapeSvg({ t, selected, dimmed }: { t: Pick<PlanTable, 'kind' | 'x' | 'y' | 'width' | 'height' | 'rotation' | 'label' | 'is_blocked' | 'zone'>; selected?: boolean; dimmed?: boolean }) {
  const fill = t.is_blocked ? '#d9d9d9' : t.zone === 'admin' ? '#f6ead0' : '#efe9de';
  const stroke = selected ? '#701D35' : '#b9b1a3';
  return (
    <g opacity={dimmed ? 0.5 : 1}>
      {t.kind === 'round' && <circle cx={t.x} cy={t.y} r={t.width / 2} fill={fill} stroke={stroke} strokeWidth={selected ? 3 : 1.5} />}
      {(t.kind === 'rect' || t.kind === 'row') && (
        <rect x={t.x - t.width / 2} y={t.y - t.height / 2} width={t.width} height={t.height} rx={t.kind === 'row' ? 4 : 8}
          fill={t.kind === 'row' ? 'none' : fill} stroke={t.kind === 'row' ? (selected ? '#701D35' : '#d6cfc2') : stroke}
          strokeWidth={selected ? 3 : 1.5} strokeDasharray={t.kind === 'row' ? '6 4' : undefined}
          transform={`rotate(${t.rotation || 0} ${t.x} ${t.y})`} />
      )}
      {t.kind !== 'chair' && (
        <text x={t.kind === 'row' ? t.x - t.width / 2 - 26 : t.x} y={t.y} textAnchor="middle" dominantBaseline="central"
          fontSize={t.kind === 'row' ? 13 : 16} fontWeight={700} fill="#101828"
          transform={t.kind === 'row' ? `rotate(${t.rotation || 0} ${t.x} ${t.y})` : undefined}>
          {t.label}{t.is_blocked ? ' ⦸' : ''}
        </text>
      )}
    </g>
  );
}

export function SeatDot({ s, selected, highlighted, onClick, onKeyDown, tabbable = true }: {
  s: PlanSeat; selected?: boolean; highlighted?: boolean; onClick?: () => void; onKeyDown?: (e: KeyboardEvent<SVGGElement>) => void; tabbable?: boolean;
}) {
  const v = seatVisual(s);
  const st = SEAT_STYLES[v];
  const r = SEAT_RADIUS;
  return (
    <g
      role={onClick ? 'button' : 'img'}
      tabIndex={onClick && tabbable ? 0 : undefined}
      aria-label={seatDescription(s)}
      aria-pressed={onClick ? Boolean(selected) : undefined}
      onClick={onClick}
      onKeyDown={(e) => {
        if (onClick && (e.key === 'Enter' || e.key === ' ')) {
          e.preventDefault();
          onClick();
        }
        onKeyDown?.(e);
      }}
      className={cn(onClick && 'cursor-pointer outline-none [&:focus-visible>circle.ring]:stroke-[#D4AF67]')}
    >
      <title>{seatDescription(s)}</title>
      {(selected || highlighted) && (
        <circle cx={s.x} cy={s.y} r={r + 6} fill="none" stroke={selected ? '#701D35' : '#1E8A6E'} strokeWidth={3} strokeDasharray={highlighted && !selected ? '4 3' : undefined} />
      )}
      <circle className="ring" cx={s.x} cy={s.y} r={r + 3} fill="none" stroke="transparent" strokeWidth={3} />
      <circle cx={s.x} cy={s.y} r={r} fill={st.fill} stroke={st.stroke} strokeWidth={2} strokeDasharray={st.dash} />
      {v === 'blocked' ? (
        <path d={`M${s.x - 5} ${s.y - 5}l10 10M${s.x + 5} ${s.y - 5}l-10 10`} stroke="#fff" strokeWidth={2} />
      ) : (
        <text x={s.x} y={s.y} textAnchor="middle" dominantBaseline="central" fontSize={11} fontWeight={700} fill={st.text} pointerEvents="none">
          {s.seat_number}
        </text>
      )}
      {s.occupant?.locked && <circle cx={s.x + r - 2} cy={s.y - r + 2} r={4} fill="#101828" stroke="#fff" strokeWidth={1.5} />}
      {s.is_accessible && <text x={s.x - r + 1} y={s.y - r + 3} fontSize={11} textAnchor="middle" pointerEvents="none" aria-hidden>♿</text>}
    </g>
  );
}

/** Conteneur zoomable du plan. */
export function ZoomableSvg({ width, height, children, label, className }: {
  width: number; height: number; children: React.ReactNode; label: string; className?: string;
}) {
  const [zoom, setZoom] = useState(1);
  return (
    <div className={cn('relative rounded-2xl border border-line bg-white', className)}>
      <div className="absolute top-2 right-2 z-10 flex gap-1 rounded-lg bg-white/90 p-1 shadow print:hidden">
        <button type="button" className="cursor-pointer rounded p-1.5 hover:bg-night/5" onClick={() => setZoom((z) => Math.min(3, +(z + 0.25).toFixed(2)))} aria-label="Zoom avant"><Plus className="size-4" aria-hidden /></button>
        <button type="button" className="cursor-pointer rounded p-1.5 hover:bg-night/5" onClick={() => setZoom((z) => Math.max(0.5, +(z - 0.25).toFixed(2)))} aria-label="Zoom arrière"><Minus className="size-4" aria-hidden /></button>
        <button type="button" className="cursor-pointer rounded p-1.5 hover:bg-night/5" onClick={() => setZoom(1)} aria-label="Taille d’origine"><RotateCcw className="size-4" aria-hidden /></button>
        <span className="px-1 py-1 text-xs text-muted tabular-nums" aria-live="polite">{Math.round(zoom * 100)} %</span>
      </div>
      <div className="max-h-[75vh] overflow-auto">
        <svg viewBox={`0 0 ${width} ${height}`} style={{ width: `${zoom * 100}%`, minWidth: zoom * 640 }} role="group" aria-label={label} className="block">
          <defs><Hatch /></defs>
          <rect x={0} y={0} width={width} height={height} fill="#fcfbf8" />
          {children}
        </svg>
      </div>
    </div>
  );
}
