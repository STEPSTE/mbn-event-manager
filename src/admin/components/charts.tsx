// Graphiques du back-office (Recharts). Palette catégorielle validée
// (séparation daltonisme et contraste vérifiés) : bordeaux, or, vert, bleu.
import type { ReactNode } from 'react';
import {
  Bar, BarChart, CartesianGrid, Legend, ResponsiveContainer, Tooltip, XAxis, YAxis,
} from 'recharts';

export const SERIES = ['#8C2A47', '#C08A1E', '#1E8A6E', '#3F6FD0'] as const;
export const TRACK = '#E9E4DA';
const AXIS = { fontSize: 12, fill: '#5b6472' };
const GRID = '#efe9de';

export function ChartCard({ title, description, children, table }: {
  title: string; description?: string; children: ReactNode;
  table: { columns: string[]; rows: Array<Array<ReactNode>> };
}) {
  return (
    <figure className="rounded-2xl border border-line bg-white p-4 shadow-sm sm:p-5">
      <figcaption>
        <h2 className="text-base font-semibold text-night">{title}</h2>
        {description && <p className="text-xs text-muted">{description}</p>}
      </figcaption>
      <div className="mt-4">{children}</div>
      <details className="mt-3 text-sm">
        <summary className="cursor-pointer text-xs font-semibold text-burgundy">Voir les données</summary>
        <div className="mt-2 overflow-x-auto">
          <table className="w-full text-left text-xs">
            <thead className="text-muted"><tr>{table.columns.map((c) => <th key={c} scope="col" className="py-1 pr-3 font-semibold">{c}</th>)}</tr></thead>
            <tbody>
              {table.rows.map((r, i) => (
                <tr key={i} className="border-t border-line/60">{r.map((v, j) => <td key={j} className="py-1 pr-3">{v}</td>)}</tr>
              ))}
            </tbody>
          </table>
        </div>
      </details>
    </figure>
  );
}

function TooltipBox({ active, payload, label, format }: {
  active?: boolean; payload?: Array<{ name: string; value: number; color: string; dataKey: string }>; label?: string;
  format?: (v: number, key: string) => string;
}) {
  if (!active || !payload?.length) return null;
  return (
    <div className="rounded-lg border border-line bg-white px-3 py-2 text-xs shadow-lg">
      {label && <p className="mb-1 font-semibold text-night">{label}</p>}
      {payload.filter((p) => p.dataKey !== '__track').map((p) => (
        <p key={p.dataKey} className="flex items-center gap-2 text-night">
          <span className="inline-block size-2.5 rounded-sm" style={{ background: p.color }} aria-hidden />
          {p.name} : <strong>{format ? format(p.value, p.dataKey) : p.value}</strong>
        </p>
      ))}
    </div>
  );
}

/** Barres verticales à une série (ex. réservations par jour). */
export function ColumnChart({ data, xKey, yKey, name, color = SERIES[0], format, axisFormat, height = 220, xFormat }: {
  data: Array<Record<string, string | number>>; xKey: string; yKey: string; name: string; color?: string;
  format?: (v: number) => string; axisFormat?: (v: number) => string; height?: number; xFormat?: (v: string) => string;
}) {
  return (
    <ResponsiveContainer width="100%" height={height}>
      <BarChart data={data} margin={{ top: 8, right: 8, left: -12, bottom: 0 }}>
        <CartesianGrid vertical={false} stroke={GRID} />
        <XAxis dataKey={xKey} tick={AXIS} tickLine={false} axisLine={{ stroke: GRID }} tickFormatter={xFormat} minTickGap={12} />
        <YAxis tick={AXIS} tickLine={false} axisLine={false} allowDecimals={false} tickFormatter={axisFormat ?? format} width={axisFormat || format ? 64 : 40} />
        <Tooltip cursor={{ fill: 'rgba(16,24,40,0.04)' }}
          content={<TooltipBox format={format ? (v) => format(v) : undefined} />}
          labelFormatter={xFormat ? (l) => xFormat(String(l)) : undefined} />
        <Bar dataKey={yKey} name={name} fill={color} radius={[4, 4, 0, 0]} maxBarSize={36} />
      </BarChart>
    </ResponsiveContainer>
  );
}

/** Barres horizontales à une série (répartitions par moyen, catégorie…). */
export function HBarChart({ data, labelKey, valueKey, name, color = SERIES[0] }: {
  data: Array<Record<string, string | number>>; labelKey: string; valueKey: string; name: string; color?: string;
}) {
  const height = Math.max(120, data.length * 38 + 30);
  return (
    <ResponsiveContainer width="100%" height={height}>
      <BarChart data={data} layout="vertical" margin={{ top: 0, right: 24, left: 0, bottom: 0 }}>
        <CartesianGrid horizontal={false} stroke={GRID} />
        <XAxis type="number" tick={AXIS} tickLine={false} axisLine={false} allowDecimals={false} />
        <YAxis type="category" dataKey={labelKey} tick={AXIS} tickLine={false} axisLine={false} width={150} />
        <Tooltip cursor={{ fill: 'rgba(16,24,40,0.04)' }} content={<TooltipBox />} />
        <Bar dataKey={valueKey} name={name} fill={color} radius={[0, 4, 4, 0]} maxBarSize={22}
          label={{ position: 'right', fill: '#101828', fontSize: 12 }} />
      </BarChart>
    </ResponsiveContainer>
  );
}

/** Remplissage des salles : confirmées + provisoires empilées sur la capacité. */
export function RoomFillChart({ data }: { data: Array<{ name: string; capacity: number; confirmed: number; temporary: number }> }) {
  const rows = data.map((r) => ({ ...r, free: Math.max(0, r.capacity - r.confirmed - r.temporary) }));
  const height = Math.max(140, rows.length * 52 + 50);
  return (
    <ResponsiveContainer width="100%" height={height}>
      <BarChart data={rows} layout="vertical" margin={{ top: 0, right: 16, left: 0, bottom: 0 }} barCategoryGap={14}>
        <CartesianGrid horizontal={false} stroke={GRID} />
        <XAxis type="number" tick={AXIS} tickLine={false} axisLine={false} allowDecimals={false} />
        <YAxis type="category" dataKey="name" tick={AXIS} tickLine={false} axisLine={false} width={90} />
        <Tooltip cursor={{ fill: 'rgba(16,24,40,0.04)' }} content={<TooltipBox />} />
        <Legend iconType="square" wrapperStyle={{ fontSize: 12 }} itemSorter={null}
          formatter={(value) => <span style={{ color: '#101828' }}>{value}</span>} />
        <Bar dataKey="confirmed" name="Places confirmées" stackId="s" fill={SERIES[0]} stroke="#fff" strokeWidth={2} />
        <Bar dataKey="temporary" name="Places provisoires" stackId="s" fill={SERIES[1]} stroke="#fff" strokeWidth={2} />
        <Bar dataKey="free" name="Places libres" stackId="s" fill={TRACK} stroke="#b9b1a3" strokeWidth={1} radius={[0, 4, 4, 0]} />
      </BarChart>
    </ResponsiveContainer>
  );
}
