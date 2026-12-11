// « Votre place dans la salle » : plan de la salle du participant avec SA
// place en rouge (numéro + nom), sa table entourée d'orange. Les autres
// sièges sont neutres (aucune information sur les autres participants).
import { useEffect, useMemo, useState } from 'react';
import { LocateFixed, Maximize2, MapPin } from 'lucide-react';
import { rpc } from '@/lib/api';
import { cn } from '@/lib/cn';

interface MapSeat { x: number; y: number; n: number; mine: boolean; code: string | null; holder: string | null }
interface MapTable { label: string; kind: string; x: number; y: number; width: number; height: number; rotation: number; mine: boolean }
interface MapElement { id?: string; type: string; label?: string; x: number; y: number; width: number; height: number; rotation?: number }
export interface SeatMapRoom {
  room_code: string; room_name: string; width: number; height: number;
  elements: MapElement[]; tables: MapTable[]; seats: MapSeat[];
  my_seats: Array<{ seat_code: string; table_label: string; seat_number: number; name: string }>;
}
interface SeatMapResponse { reference: string; rooms: SeatMapRoom[] }

const R = 14;
const RED = '#DB051D';
const ORANGE = '#E28629';
const NAVY = '#0A0F2C';

/** Charge le plan via le lien de suivi (réservation) ou via un billet. */
export function MySeatMap({ source, className }: {
  source: { kind: 'booking'; reference: string; token: string } | { kind: 'ticket'; token: string }; className?: string;
}) {
  const [data, setData] = useState<SeatMapResponse | null>(null);
  const key = source.kind === 'booking' ? `${source.reference}|${source.token}` : source.token;
  useEffect(() => {
    let alive = true;
    const call = source.kind === 'booking'
      ? rpc<SeatMapResponse>('get_my_seat_map', { p_reference: source.reference, p_token: source.token })
      : rpc<SeatMapResponse>('get_ticket_seat_map', { p_token: source.token });
    call.then((d) => { if (alive) setData(d); }).catch(() => { if (alive) setData(null); });
    return () => { alive = false; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key]);
  if (!data || data.rooms.length === 0) return null;
  return (
    <div className={cn('space-y-6', className)}>
      {data.rooms.map((room) => <RoomPlan key={room.room_code} room={room} reference={data.reference} />)}
    </div>
  );
}

function RoomPlan({ room, reference }: { room: SeatMapRoom; reference: string }) {
  const mine = room.seats.filter((s) => s.mine);
  const [focus, setFocus] = useState(true);
  const fullBox = `0 0 ${room.width} ${room.height}`;
  const focusBox = useMemo(() => {
    if (!mine.length) return fullBox;
    const pad = 170;
    const xs = mine.map((s) => s.x), ys = mine.map((s) => s.y);
    const minX = Math.max(0, Math.min(...xs) - pad), minY = Math.max(0, Math.min(...ys) - pad);
    const maxX = Math.min(room.width, Math.max(...xs) + pad), maxY = Math.min(room.height, Math.max(...ys) + pad);
    return `${minX} ${minY} ${maxX - minX} ${maxY - minY}`;
  }, [mine, room.width, room.height, fullBox]);
  const summary = room.my_seats.map((s) => `${s.name} : table ${s.table_label}, place ${s.seat_number}`).join(' ; ');

  return (
    <section className="overflow-hidden rounded-[22px] border border-line bg-white shadow-sm" aria-labelledby={`plan-${room.room_code}`}>
      <div className="bg-night px-5 py-4 text-white">
        <p className="eyebrow text-gold">Votre place dans la salle</p>
        <h2 id={`plan-${room.room_code}`} className="mt-1 font-display text-xl font-semibold">{room.room_name}</h2>
        <ul className="mt-3 flex flex-wrap gap-2">
          {room.my_seats.map((s) => (
            <li key={s.seat_code} className="inline-flex items-center gap-1.5 rounded-full bg-burgundy px-3 py-1 text-sm font-bold">
              <MapPin className="size-4" aria-hidden />Table {s.table_label} · Place {s.seat_number}
              <span className="font-normal text-white/80">— {s.name}</span>
            </li>
          ))}
        </ul>
        <p className="mt-2 font-mono text-xs text-steel">Réf. {reference}</p>
      </div>

      <div className="relative bg-[#f7f8fc]">
        <button type="button" onClick={() => setFocus((f) => !f)}
          className="absolute top-3 right-3 z-10 inline-flex cursor-pointer items-center gap-1.5 rounded-full bg-white px-3 py-1.5 text-xs font-semibold text-night shadow">
          {focus ? <><Maximize2 className="size-3.5" aria-hidden />Toute la salle</> : <><LocateFixed className="size-3.5" aria-hidden />Ma place</>}
        </button>
        <svg viewBox={focus ? focusBox : fullBox} className="block h-auto max-h-[70vh] w-full" role="img"
          aria-label={`Plan de la ${room.room_name}. ${summary}.`}>
          <rect x={0} y={0} width={room.width} height={room.height} fill="#f7f8fc" />
          {room.elements.map((e, i) => (
            <g key={e.id ?? i} transform={`rotate(${e.rotation || 0} ${e.x} ${e.y})`}>
              <rect x={e.x - e.width / 2} y={e.y - e.height / 2} width={e.width} height={e.height} rx={6}
                fill={e.type === 'stage' ? NAVY : e.type === 'entrance' ? '#1e7a3e' : '#e6ebf4'} />
              {e.label && <text x={e.x} y={e.y} textAnchor="middle" dominantBaseline="central" fontSize={Math.min(22, e.height * 0.45)}
                fill={e.type === 'stage' ? ORANGE : e.type === 'entrance' ? '#fff' : NAVY} fontWeight={700}>{e.label}</text>}
            </g>
          ))}
          {room.tables.map((t) => {
            const stroke = t.mine ? ORANGE : '#c3cbe0';
            const sw = t.mine ? 5 : 1.5;
            const fill = t.mine ? '#fdf0e3' : '#ffffff';
            return (
              <g key={t.label}>
                {t.kind === 'round' && <circle cx={t.x} cy={t.y} r={t.width / 2} fill={fill} stroke={stroke} strokeWidth={sw} />}
                {(t.kind === 'rect' || t.kind === 'row') && (
                  <rect x={t.x - t.width / 2} y={t.y - t.height / 2} width={t.width} height={t.height} rx={8}
                    fill={t.kind === 'row' ? 'none' : fill} stroke={stroke} strokeWidth={sw} strokeDasharray={t.kind === 'row' && !t.mine ? '6 4' : undefined}
                    transform={`rotate(${t.rotation || 0} ${t.x} ${t.y})`} />
                )}
                {t.kind !== 'chair' && (
                  <text x={t.kind === 'row' ? t.x - t.width / 2 - 26 : t.x} y={t.y} textAnchor="middle" dominantBaseline="central"
                    fontSize={t.mine ? 20 : 15} fontWeight={800} fill={t.mine ? '#9a5410' : '#4e5672'}>{t.label}</text>
                )}
              </g>
            );
          })}
          {room.seats.filter((s) => !s.mine).map((s, i) => (
            <circle key={i} cx={s.x} cy={s.y} r={R - 3} fill="#e6ebf4" stroke="#c3cbe0" strokeWidth={1.5} />
          ))}
          {mine.map((s, i) => (
            <g key={s.code}>
              <circle cx={s.x} cy={s.y} r={R + 7} fill={RED} opacity={0.15} className="motion-safe:animate-ping" style={{ transformOrigin: `${s.x}px ${s.y}px` }} />
              <circle cx={s.x} cy={s.y} r={R + 3} fill={RED} stroke="#fff" strokeWidth={3} />
              <text x={s.x} y={s.y} textAnchor="middle" dominantBaseline="central" fontSize={14} fontWeight={800} fill="#fff">{s.n}</text>
              <SeatTag x={s.x} y={i % 2 === 0 ? s.y - R - 12 : s.y + R + 14} below={i % 2 === 1} text={`${s.holder ?? ''} · place ${s.n}`} />
            </g>
          ))}
        </svg>
      </div>
      <p className="flex flex-wrap items-center gap-x-4 gap-y-1 px-5 py-3 text-xs text-muted">
        <span className="inline-flex items-center gap-1.5"><span className="inline-block size-3 rounded-full" style={{ background: RED }} aria-hidden />Votre place</span>
        <span className="inline-flex items-center gap-1.5"><span className="inline-block size-3 rounded-full border-2" style={{ borderColor: ORANGE }} aria-hidden />Votre table</span>
        <span>Plan indicatif : les hôtes vous orientent à l’entrée.</span>
      </p>
    </section>
  );
}

function SeatTag({ x, y, text, below }: { x: number; y: number; text: string; below?: boolean }) {
  const w = Math.max(80, text.length * 8.2 + 20);
  const top = below ? y + 4 : y - 30;
  return (
    <g pointerEvents="none">
      <rect x={x - w / 2} y={top} width={w} height={26} rx={13} fill={NAVY} />
      <path d={below ? `M${x - 6} ${y + 5} L${x} ${y - 2} L${x + 6} ${y + 5} Z` : `M${x - 6} ${y - 5} L${x} ${y + 2} L${x + 6} ${y - 5} Z`} fill={NAVY} />
      <text x={x} y={top + 13} textAnchor="middle" dominantBaseline="central" fontSize={13} fontWeight={700} fill="#fff">{text}</text>
    </g>
  );
}
