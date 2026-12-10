// Éditeur de plan de salle : tables rondes / rectangulaires, rangées, chaises,
// éléments graphiques (scène, entrée, bar…), glisser-déposer, rotation, zoom,
// clavier, annulation, enregistrement versionné. La base refuse tout plan qui
// dépasse la capacité ou supprime / bloque une place occupée.
import { useCallback, useEffect, useMemo, useRef, useState, type PointerEvent as ReactPointerEvent } from 'react';
import { Link, useParams } from 'react-router-dom';
import {
  ArrowLeft, Copy, Download, Grid3x3, Minus, Plus, Redo2, RotateCw, Save, Square, Circle, Rows3, Armchair, Trash2, Undo2, Type,
} from 'lucide-react';
import { Alert, Badge, Button, Checkbox, Field, Input, Select, Spinner } from '@/components/ui';
import { useToast } from '@/components/Toaster';
import { rpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { downloadBytes } from '@/lib/download';
import { useAsync } from '@/lib/useAsync';
import { cn } from '@/lib/cn';
import { useAdmin } from '../AdminContext';
import { LoadError } from '../components/common';
import { PlanElements, TableShapeSvg } from '../components/SeatMap';
import { SEAT_RADIUS, defaultTableSize, seatPositions, tableLabelPrefix, type TableKind } from '../lib/geometry';
import { SEAT_STATE, SEAT_ZONE, TABLE_KIND } from '../lib/labels';
import { buildRoomPlanPdf } from '../lib/plan-pdf';
import type { PlanElement, RoomPlan } from '../lib/types';

interface SeatMeta { state: string; zone: string; is_accessible: boolean; occupant?: string }
interface EdTable {
  key: string;
  id?: string;
  label: string;
  kind: TableKind;
  x: number;
  y: number;
  width: number;
  height: number;
  rotation: number;
  seat_count: number;
  zone: string;
  is_blocked: boolean;
  seats: Record<number, SeatMeta>;
}
interface Doc { tables: EdTable[]; elements: PlanElement[]; width: number; height: number }
type Sel = { type: 'table' | 'element'; key: string } | null;

const GRID = 10;
const snap = (v: number, on: boolean) => (on ? Math.round(v / GRID) * GRID : Math.round(v));
let seq = 0;
const newKey = () => `n${Date.now().toString(36)}${(seq++).toString(36)}`;

const ELEMENT_TYPES: Record<string, string> = {
  stage: 'Scène', entrance: 'Entrée', bar: 'Bar / buffet', dancefloor: 'Piste de danse', obstacle: 'Obstacle / pilier', text: 'Texte / repère',
};

function fromPlan(plan: RoomPlan): Doc {
  const tables: EdTable[] = plan.tables.map((t) => {
    const seats: Record<number, SeatMeta> = {};
    for (const s of plan.seats.filter((x) => x.table_id === t.id)) {
      seats[s.seat_number] = { state: s.state, zone: s.zone, is_accessible: s.is_accessible, occupant: s.occupant?.name };
    }
    return { key: t.id, id: t.id, label: t.label, kind: t.kind, x: Number(t.x), y: Number(t.y), width: Number(t.width), height: Number(t.height),
      rotation: Number(t.rotation) || 0, seat_count: t.seat_count, zone: t.zone, is_blocked: t.is_blocked, seats };
  });
  return {
    tables,
    elements: (plan.layout?.elements ?? []).map((e) => ({ ...e })),
    width: plan.room.plan_width,
    height: plan.room.plan_height,
  };
}

function usableSeats(d: Doc): number {
  return d.tables.reduce((n, t) => n + Array.from({ length: t.seat_count }, (_, i) => t.seats[i + 1]?.state ?? 'active').filter((s) => s !== 'disabled').length, 0);
}

function nextLabel(tables: EdTable[], kind: TableKind): string {
  const prefix = tableLabelPrefix(kind);
  const used = new Set(tables.map((t) => t.label.toUpperCase()));
  for (let i = 1; i < 200; i++) {
    const l = `${prefix}${String(i).padStart(2, '0')}`;
    if (!used.has(l)) return l;
  }
  return `${prefix}${Date.now() % 1000}`;
}

export default function RoomEditorPage() {
  const { roomId = '' } = useParams();
  const { event } = useAdmin();
  const toast = useToast();
  const plan = useAsync(() => rpc<RoomPlan>('admin_room_plan', { p_room_id: roomId }), [roomId]);
  const [doc, setDoc] = useState<Doc | null>(null);
  const [history, setHistory] = useState<Doc[]>([]);
  const [future, setFuture] = useState<Doc[]>([]);
  const [sel, setSel] = useState<Sel>(null);
  const [zoom, setZoom] = useState(1);
  const [snapOn, setSnapOn] = useState(true);
  const [dirty, setDirty] = useState(false);
  const [saving, setSaving] = useState(false);
  const [saveError, setSaveError] = useState<string | null>(null);
  const [validated, setValidated] = useState(false);
  const [comment, setComment] = useState('');
  const svgRef = useRef<SVGSVGElement>(null);
  const drag = useRef<{ key: string; type: 'table' | 'element'; dx: number; dy: number; moved: boolean; before: Doc } | null>(null);

  useEffect(() => {
    if (plan.data) {
      setDoc(fromPlan(plan.data));
      setValidated(plan.data.room.layout_validated);
      setHistory([]);
      setFuture([]);
      setDirty(false);
    }
  }, [plan.data]);

  // Avertit avant de quitter avec des modifications non enregistrées
  useEffect(() => {
    if (!dirty) return;
    const h = (e: BeforeUnloadEvent) => { e.preventDefault(); };
    window.addEventListener('beforeunload', h);
    return () => window.removeEventListener('beforeunload', h);
  }, [dirty]);

  const commit = useCallback((next: Doc, before?: Doc) => {
    setDoc((cur) => {
      const prev = before ?? cur;
      if (prev) setHistory((h) => [...h.slice(-49), prev]);
      return next;
    });
    setFuture([]);
    setDirty(true);
  }, []);

  const update = (mut: (d: Doc) => Doc) => { if (doc) commit(mut(structuredClone(doc))); };
  const undo = () => {
    if (!history.length || !doc) return;
    setFuture((f) => [doc, ...f]);
    setDoc(history[history.length - 1]);
    setHistory((h) => h.slice(0, -1));
    setDirty(true);
  };
  const redo = () => {
    if (!future.length || !doc) return;
    setHistory((h) => [...h, doc]);
    setDoc(future[0]);
    setFuture((f) => f.slice(1));
    setDirty(true);
  };

  const selTable = sel?.type === 'table' ? doc?.tables.find((t) => t.key === sel.key) : undefined;
  const selElement = sel?.type === 'element' ? doc?.elements.find((e) => e.id === sel.key) : undefined;
  const occupiedCount = (t: EdTable) => Object.values(t.seats).filter((s) => s.occupant).length;

  const toPlan = (e: { clientX: number; clientY: number }) => {
    const svg = svgRef.current!;
    const pt = svg.createSVGPoint();
    pt.x = e.clientX;
    pt.y = e.clientY;
    const p = pt.matrixTransform(svg.getScreenCTM()!.inverse());
    return { x: p.x, y: p.y };
  };

  const startDrag = (e: ReactPointerEvent, type: 'table' | 'element', key: string) => {
    if (!doc) return;
    e.stopPropagation();
    const p = toPlan(e);
    const item = type === 'table' ? doc.tables.find((t) => t.key === key)! : doc.elements.find((x) => x.id === key)!;
    drag.current = { key, type, dx: p.x - item.x, dy: p.y - item.y, moved: false, before: doc };
    setSel({ type, key });
    svgRef.current?.setPointerCapture(e.pointerId);
  };
  const onMove = (e: ReactPointerEvent) => {
    const d = drag.current;
    if (!d || !doc) return;
    const p = toPlan(e);
    const x = Math.max(0, Math.min(doc.width, snap(p.x - d.dx, snapOn)));
    const y = Math.max(0, Math.min(doc.height, snap(p.y - d.dy, snapOn)));
    d.moved = true;
    setDoc((cur) => cur && (d.type === 'table'
      ? { ...cur, tables: cur.tables.map((t) => (t.key === d.key ? { ...t, x, y } : t)) }
      : { ...cur, elements: cur.elements.map((el) => (el.id === d.key ? { ...el, x, y } : el)) }));
  };
  const endDrag = () => {
    const d = drag.current;
    drag.current = null;
    if (d?.moved) {
      setHistory((h) => [...h.slice(-49), d.before]);
      setFuture([]);
      setDirty(true);
    }
  };

  const addTable = (kind: TableKind) => update((d) => {
    const seats = kind === 'round' ? 10 : kind === 'rect' ? 8 : kind === 'row' ? 10 : 1;
    const size = defaultTableSize(kind, seats);
    const t: EdTable = { key: newKey(), label: nextLabel(d.tables, kind), kind, x: Math.round(d.width / 2), y: Math.round(d.height / 2),
      ...size, rotation: 0, seat_count: seats, zone: 'general', is_blocked: false, seats: {} };
    d.tables.push(t);
    setSel({ type: 'table', key: t.key });
    return d;
  });
  const addElement = (type: string) => update((d) => {
    const el: PlanElement = { id: newKey(), type, label: ELEMENT_TYPES[type], x: Math.round(d.width / 2), y: 120,
      width: type === 'stage' ? 400 : type === 'dancefloor' ? 260 : 140, height: type === 'stage' ? 70 : type === 'dancefloor' ? 180 : 40, rotation: 0 };
    d.elements.push(el);
    setSel({ type: 'element', key: el.id });
    return d;
  });
  const patchTable = (patch: Partial<EdTable>) => selTable && update((d) => {
    d.tables = d.tables.map((t) => (t.key === selTable.key ? { ...t, ...patch } : t));
    return d;
  });
  const patchElement = (patch: Partial<PlanElement>) => selElement && update((d) => {
    d.elements = d.elements.map((e) => (e.id === selElement.id ? { ...e, ...patch } : e));
    return d;
  });
  const removeSelected = () => {
    if (selTable) {
      if (occupiedCount(selTable) > 0) { toast.error('Cette table comporte des participants placés : déplacez-les avant de la supprimer.'); return; }
      update((d) => ({ ...d, tables: d.tables.filter((t) => t.key !== selTable.key) }));
    } else if (selElement) update((d) => ({ ...d, elements: d.elements.filter((e) => e.id !== selElement.id) }));
    setSel(null);
  };
  const duplicate = () => selTable && update((d) => {
    const copy: EdTable = { ...structuredClone(selTable), key: newKey(), id: undefined, label: nextLabel(d.tables, selTable.kind), x: selTable.x + 40, y: selTable.y + 40,
      seats: Object.fromEntries(Object.entries(selTable.seats).map(([n, s]) => [n, { ...s, occupant: undefined }])) };
    d.tables.push(copy);
    setSel({ type: 'table', key: copy.key });
    return d;
  });

  // Raccourcis clavier : flèches (déplacer), R (rotation), Suppr, Ctrl+Z / Ctrl+Y
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const tag = (e.target as HTMLElement).tagName;
      if (tag === 'INPUT' || tag === 'SELECT' || tag === 'TEXTAREA') return;
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'z') { e.preventDefault(); if (e.shiftKey) redo(); else undo(); return; }
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'y') { e.preventDefault(); redo(); return; }
      if (!sel) return;
      const step = e.shiftKey ? 50 : GRID;
      const moves: Record<string, [number, number]> = { ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, -step], ArrowDown: [0, step] };
      if (moves[e.key]) {
        e.preventDefault();
        const [dx, dy] = moves[e.key];
        if (selTable) patchTable({ x: selTable.x + dx, y: selTable.y + dy });
        if (selElement) patchElement({ x: selElement.x + dx, y: selElement.y + dy });
      } else if (e.key.toLowerCase() === 'r') {
        if (selTable) patchTable({ rotation: (selTable.rotation + 15) % 360 });
        if (selElement) patchElement({ rotation: (selElement.rotation + 15) % 360 });
      } else if (e.key === 'Delete' || e.key === 'Backspace') {
        e.preventDefault();
        removeSelected();
      } else if (e.key === 'Escape') setSel(null);
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  });

  const usable = doc ? usableSeats(doc) : 0;
  const capacity = plan.data?.room.capacity ?? 0;
  const duplicateLabels = useMemo(() => {
    const seen = new Set<string>();
    const dup = new Set<string>();
    for (const t of doc?.tables ?? []) {
      const l = t.label.trim().toUpperCase();
      if (seen.has(l)) dup.add(l);
      seen.add(l);
    }
    return dup;
  }, [doc]);

  const save = async () => {
    if (!doc || !plan.data) return;
    setSaving(true);
    setSaveError(null);
    try {
      const stage = doc.elements.find((e) => e.type === 'stage');
      const payload = {
        plan_width: doc.width,
        plan_height: doc.height,
        front: stage ? { x: stage.x, y: stage.y } : { x: plan.data.room.front_x, y: plan.data.room.front_y },
        validated,
        comment: comment.trim() || null,
        elements: doc.elements,
        tables: doc.tables.map((t, i) => ({
          ...(t.id ? { id: t.id } : {}),
          label: t.label.trim().toUpperCase(), kind: t.kind, x: t.x, y: t.y, width: t.width, height: t.height, rotation: t.rotation,
          seat_count: t.seat_count, zone: t.zone, is_blocked: t.is_blocked, sort_order: i,
          seats: seatPositions(t).map((p) => {
            const m = t.seats[p.seat_number];
            return { seat_number: p.seat_number, x: p.x, y: p.y, state: m?.state ?? 'active', zone: m?.zone ?? t.zone, is_accessible: m?.is_accessible ?? false };
          }),
        })),
      };
      const res = await rpc<{ version: number; usable_seats: number }>('admin_save_room_layout', { p_room_id: roomId, p_layout: payload });
      toast.success(`Plan enregistré (version ${res.version}, ${res.usable_seats} places utilisables).`);
      setComment('');
      await plan.reload();
    } catch (e) {
      setSaveError(errorMessage(e));
    } finally {
      setSaving(false);
    }
  };

  if (plan.error) return <LoadError error={plan.error} onRetry={plan.reload} />;
  if (!plan.data || !doc) return <Spinner />;

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <Link to="/admin/salles" className="inline-flex items-center gap-1.5 text-sm font-medium text-burgundy hover:underline"><ArrowLeft className="size-4" aria-hidden />Salles</Link>
          <h1 className="font-display text-2xl font-semibold">Éditeur — {plan.data.room.name}</h1>
          <p className="text-sm text-muted">
            Version {plan.data.layout?.version ?? '—'} · <strong className={usable > capacity ? 'text-red-700' : 'text-night'}>{usable} places utilisables</strong> / capacité {capacity}
            {dirty && <Badge tone="warning" className="ml-2">Modifications non enregistrées</Badge>}
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          <Button size="sm" variant="secondary" icon={<Undo2 className="size-4" aria-hidden />} onClick={undo} disabled={!history.length} aria-label="Annuler (Ctrl+Z)">Annuler</Button>
          <Button size="sm" variant="secondary" icon={<Redo2 className="size-4" aria-hidden />} onClick={redo} disabled={!future.length} aria-label="Rétablir (Ctrl+Y)">Rétablir</Button>
          <Button size="sm" variant="secondary" icon={<Download className="size-4" aria-hidden />}
            onClick={async () => downloadBytes(await buildRoomPlanPdf(plan.data!, event?.name ?? '', false), `plan-${plan.data!.room.code}.pdf`, 'application/pdf')}>PDF</Button>
          <Button size="sm" icon={<Save className="size-4" aria-hidden />} onClick={save} loading={saving} disabled={usable > capacity || duplicateLabels.size > 0}>Enregistrer</Button>
        </div>
      </div>

      {usable > capacity && <Alert tone="error">Le plan comporte {usable} places utilisables pour une capacité de {capacity} : retirez ou désactivez des places avant d’enregistrer.</Alert>}
      {duplicateLabels.size > 0 && <Alert tone="error">Libellés de table en double : {[...duplicateLabels].join(', ')}.</Alert>}
      {saveError && <Alert tone="error" title="Enregistrement refusé">{saveError}</Alert>}

      <div className="grid gap-4 xl:grid-cols-[180px_1fr_320px]">
        {/* Palette d'outils */}
        <div className="space-y-4 rounded-2xl border border-line bg-white p-3 shadow-sm" role="toolbar" aria-label="Ajouter un élément">
          <div>
            <p className="mb-2 text-xs font-semibold text-muted uppercase">Tables</p>
            <div className="grid grid-cols-2 gap-2 xl:grid-cols-1">
              <Button size="sm" variant="secondary" icon={<Circle className="size-4" aria-hidden />} onClick={() => addTable('round')}>Ronde</Button>
              <Button size="sm" variant="secondary" icon={<Square className="size-4" aria-hidden />} onClick={() => addTable('rect')}>Rectangulaire</Button>
              <Button size="sm" variant="secondary" icon={<Rows3 className="size-4" aria-hidden />} onClick={() => addTable('row')}>Rangée</Button>
              <Button size="sm" variant="secondary" icon={<Armchair className="size-4" aria-hidden />} onClick={() => addTable('chair')}>Chaise</Button>
            </div>
          </div>
          <div>
            <p className="mb-2 text-xs font-semibold text-muted uppercase">Repères</p>
            <div className="grid grid-cols-2 gap-2 xl:grid-cols-1">
              {Object.entries(ELEMENT_TYPES).map(([k, l]) => (
                <Button key={k} size="sm" variant="ghost" icon={<Type className="size-4" aria-hidden />} onClick={() => addElement(k)}>{l}</Button>
              ))}
            </div>
          </div>
          <div className="space-y-2 border-t border-line pt-3 text-sm">
            <Checkbox label="Magnétisme (grille)" checked={snapOn} onChange={(e) => setSnapOn(e.target.checked)} />
            <div className="flex items-center gap-1">
              <Button size="sm" variant="ghost" onClick={() => setZoom((z) => Math.max(0.5, z - 0.25))} aria-label="Zoom arrière" icon={<Minus className="size-4" aria-hidden />} />
              <span className="w-12 text-center text-xs tabular-nums" aria-live="polite">{Math.round(zoom * 100)} %</span>
              <Button size="sm" variant="ghost" onClick={() => setZoom((z) => Math.min(3, z + 0.25))} aria-label="Zoom avant" icon={<Plus className="size-4" aria-hidden />} />
            </div>
            <p className="text-xs text-muted">Glisser pour déplacer · flèches (Maj : ×5) · R : rotation · Suppr · Ctrl+Z</p>
          </div>
        </div>

        {/* Plan */}
        <div className="overflow-auto rounded-2xl border border-line bg-white" style={{ maxHeight: '78vh' }}>
          <svg ref={svgRef} viewBox={`0 0 ${doc.width} ${doc.height}`} style={{ width: `${zoom * 100}%`, minWidth: zoom * 520, touchAction: 'none' }}
            className="block select-none" role="application" aria-label={`Éditeur du plan de ${plan.data.room.name}`}
            onPointerMove={onMove} onPointerUp={endDrag} onPointerCancel={endDrag} onPointerDown={() => setSel(null)}>
            <defs>
              <pattern id="grid" width={GRID * 5} height={GRID * 5} patternUnits="userSpaceOnUse">
                <path d={`M ${GRID * 5} 0 L 0 0 0 ${GRID * 5}`} fill="none" stroke="#efe9de" strokeWidth="1" />
              </pattern>
            </defs>
            <rect width={doc.width} height={doc.height} fill="url(#grid)" />
            {doc.elements.map((el) => (
              <g key={el.id} onPointerDown={(e) => startDrag(e, 'element', el.id)} className="cursor-move">
                <PlanElements elements={[el]} />
                {sel?.key === el.id && <rect x={el.x - el.width / 2 - 4} y={el.y - el.height / 2 - 4} width={el.width + 8} height={el.height + 8} fill="none" stroke="#701D35" strokeWidth={2} strokeDasharray="6 3" transform={`rotate(${el.rotation || 0} ${el.x} ${el.y})`} />}
              </g>
            ))}
            {doc.tables.map((t) => (
              <g key={t.key} onPointerDown={(e) => startDrag(e, 'table', t.key)} className="cursor-move"
                tabIndex={0} role="button" aria-label={`${TABLE_KIND[t.kind]} ${t.label}, ${t.seat_count} place(s)`} aria-pressed={sel?.key === t.key}
                onKeyDown={(e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setSel({ type: 'table', key: t.key }); } }}>
                <TableShapeSvg t={t} selected={sel?.key === t.key} />
                {t.kind === 'chair' && <rect x={t.x - 18} y={t.y - 18} width={36} height={36} fill="transparent" stroke={sel?.key === t.key ? '#701D35' : 'none'} strokeDasharray="4 2" />}
                {seatPositions(t).map((p) => {
                  const m = t.seats[p.seat_number];
                  const state = m?.state ?? 'active';
                  return (
                    <g key={p.seat_number}>
                      <circle cx={p.x} cy={p.y} r={SEAT_RADIUS - 2}
                        fill={m?.occupant ? '#8C2A47' : state === 'blocked' ? '#3a4250' : state === 'disabled' ? '#f1f1f1' : (m?.zone ?? t.zone) === 'admin' ? '#fbf3e1' : '#fff'}
                        stroke={state === 'disabled' ? '#c4c4c4' : '#8a94a3'} strokeWidth={1.5} strokeDasharray={state === 'disabled' ? '2 2' : undefined} />
                      <text x={p.x} y={p.y} textAnchor="middle" dominantBaseline="central" fontSize={10} fontWeight={700}
                        fill={m?.occupant || state === 'blocked' ? '#fff' : '#101828'} pointerEvents="none">{p.seat_number}</text>
                    </g>
                  );
                })}
              </g>
            ))}
          </svg>
        </div>

        {/* Propriétés */}
        <aside className="space-y-4 rounded-2xl border border-line bg-white p-4 shadow-sm" aria-label="Propriétés">
          {selTable ? (
            <TableProperties t={selTable} occupied={occupiedCount(selTable)} onChange={patchTable} onDelete={removeSelected} onDuplicate={duplicate} />
          ) : selElement ? (
            <div className="space-y-3">
              <h2 className="font-semibold">{ELEMENT_TYPES[selElement.type] ?? 'Élément'}</h2>
              <Field label="Libellé">{({ id }) => <Input id={id} value={selElement.label ?? ''} onChange={(e) => patchElement({ label: e.target.value.slice(0, 40) })} />}</Field>
              <div className="grid grid-cols-3 gap-2">
                <Field label="Largeur">{({ id }) => <Input id={id} type="number" min={10} value={selElement.width} onChange={(e) => patchElement({ width: Math.max(10, Number(e.target.value)) })} />}</Field>
                <Field label="Hauteur">{({ id }) => <Input id={id} type="number" min={10} value={selElement.height} onChange={(e) => patchElement({ height: Math.max(10, Number(e.target.value)) })} />}</Field>
                <Field label="Rotation">{({ id }) => <Input id={id} type="number" value={selElement.rotation} onChange={(e) => patchElement({ rotation: Number(e.target.value) % 360 })} />}</Field>
              </div>
              <div className="flex gap-2">
                <Button size="sm" variant="secondary" icon={<RotateCw className="size-4" aria-hidden />} onClick={() => patchElement({ rotation: (selElement.rotation + 90) % 360 })}>90°</Button>
                <Button size="sm" variant="danger" icon={<Trash2 className="size-4" aria-hidden />} onClick={removeSelected}>Supprimer</Button>
              </div>
            </div>
          ) : (
            <div className="space-y-3 text-sm">
              <h2 className="font-semibold">Plan</h2>
              <p className="text-muted">Sélectionnez une table ou un repère pour le modifier.</p>
              <div className="grid grid-cols-2 gap-2">
                <Field label="Largeur">{({ id }) => <Input id={id} type="number" min={400} max={4000} value={doc.width} onChange={(e) => update((d) => ({ ...d, width: Math.max(400, Math.min(4000, Number(e.target.value))) }))} />}</Field>
                <Field label="Hauteur">{({ id }) => <Input id={id} type="number" min={300} max={4000} value={doc.height} onChange={(e) => update((d) => ({ ...d, height: Math.max(300, Math.min(4000, Number(e.target.value))) }))} />}</Field>
              </div>
              <p className="text-xs text-muted"><Grid3x3 className="mr-1 inline size-3.5" aria-hidden />La scène sert de point de référence pour les places les plus proches (priorité Administration).</p>
            </div>
          )}
          <div className="space-y-3 border-t border-line pt-4">
            <Checkbox label="Plan conforme à la salle réelle (validé)" checked={validated} onChange={(e) => { setValidated(e.target.checked); setDirty(true); }} />
            <Field label="Commentaire de version">{({ id }) => <Input id={id} value={comment} onChange={(e) => setComment(e.target.value)} maxLength={300} placeholder="Ex. : ajout de deux tables près du bar" />}</Field>
          </div>
          <details className="border-t border-line pt-3 text-sm">
            <summary className="cursor-pointer font-semibold">Versions ({plan.data.versions.length})</summary>
            <ul className="mt-2 space-y-1 text-xs">
              {plan.data.versions.map((v) => (
                <li key={v.version} className={cn(v.is_current && 'font-semibold')}>v{v.version} · {new Date(v.created_at).toLocaleString('fr-FR')} {v.comment && `— ${v.comment}`}</li>
              ))}
            </ul>
          </details>
        </aside>
      </div>
    </div>
  );
}

function TableProperties({ t, occupied, onChange, onDelete, onDuplicate }: {
  t: EdTable; occupied: number; onChange: (p: Partial<EdTable>) => void; onDelete: () => void; onDuplicate: () => void;
}) {
  const setKind = (kind: TableKind) => {
    const size = defaultTableSize(kind, t.seat_count);
    onChange({ kind, ...size, seat_count: kind === 'chair' ? 1 : t.seat_count });
  };
  const setSeatCount = (n: number) => {
    const count = Math.max(1, Math.min(40, Math.floor(n) || 1));
    const highestOccupied = Math.max(0, ...Object.entries(t.seats).filter(([, s]) => s.occupant).map(([k]) => Number(k)));
    if (count < highestOccupied) return;
    const size = t.kind === 'round' ? defaultTableSize('round', count) : t.kind === 'row' ? { width: Math.max(t.width, count * 46), height: t.height } : {};
    onChange({ seat_count: count, ...size });
  };
  const setSeat = (n: number, patch: Partial<SeatMeta>) => {
    const cur = t.seats[n] ?? { state: 'active', zone: t.zone, is_accessible: false };
    onChange({ seats: { ...t.seats, [n]: { ...cur, ...patch } } });
  };
  return (
    <div className="space-y-3">
      <h2 className="font-semibold">{TABLE_KIND[t.kind]} {t.label}</h2>
      {occupied > 0 && <Alert tone="info">{occupied} participant(s) placé(s) : les places occupées ne peuvent être ni retirées ni bloquées.</Alert>}
      <div className="grid grid-cols-2 gap-2">
        <Field label="Libellé">{({ id }) => <Input id={id} value={t.label} maxLength={6} onChange={(e) => onChange({ label: e.target.value.toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 6) })} />}</Field>
        <Field label="Type">{({ id }) => (
          <Select id={id} value={t.kind} onChange={(e) => setKind(e.target.value as TableKind)}>
            {Object.entries(TABLE_KIND).map(([k, l]) => <option key={k} value={k}>{l}</option>)}
          </Select>
        )}</Field>
        <Field label="Places">{({ id }) => <Input id={id} type="number" min={1} max={40} value={t.seat_count} disabled={t.kind === 'chair'} onChange={(e) => setSeatCount(Number(e.target.value))} />}</Field>
        <Field label="Rotation (°)">{({ id }) => <Input id={id} type="number" value={t.rotation} disabled={t.kind === 'round'} onChange={(e) => onChange({ rotation: Number(e.target.value) % 360 })} />}</Field>
        {t.kind !== 'chair' && <Field label={t.kind === 'round' ? 'Diamètre' : 'Longueur'}>{({ id }) => <Input id={id} type="number" min={20} value={t.width} onChange={(e) => onChange({ width: Math.max(20, Number(e.target.value)), ...(t.kind === 'round' ? { height: Math.max(20, Number(e.target.value)) } : {}) })} />}</Field>}
        {t.kind === 'rect' && <Field label="Profondeur">{({ id }) => <Input id={id} type="number" min={20} value={t.height} onChange={(e) => onChange({ height: Math.max(20, Number(e.target.value)) })} />}</Field>}
        <Field label="Zone">{({ id }) => (
          <Select id={id} value={t.zone} onChange={(e) => onChange({ zone: e.target.value, seats: Object.fromEntries(Object.entries(t.seats).map(([k, s]) => [k, { ...s, zone: e.target.value }])) })}>
            {Object.entries(SEAT_ZONE).map(([k, l]) => <option key={k} value={k}>{l}</option>)}
          </Select>
        )}</Field>
      </div>
      <Checkbox label="Table exclue de l’attribution automatique" checked={t.is_blocked} onChange={(e) => onChange({ is_blocked: e.target.checked })} />
      <div className="flex flex-wrap gap-2">
        {t.kind !== 'round' && <Button size="sm" variant="secondary" icon={<RotateCw className="size-4" aria-hidden />} onClick={() => onChange({ rotation: (t.rotation + 90) % 360 })}>90°</Button>}
        <Button size="sm" variant="secondary" icon={<Copy className="size-4" aria-hidden />} onClick={onDuplicate}>Dupliquer</Button>
        <Button size="sm" variant="danger" icon={<Trash2 className="size-4" aria-hidden />} onClick={onDelete} disabled={occupied > 0}>Supprimer</Button>
      </div>
      <details className="text-sm">
        <summary className="cursor-pointer font-semibold">Sièges ({t.seat_count})</summary>
        <ul className="mt-2 max-h-64 space-y-1 overflow-y-auto">
          {Array.from({ length: t.seat_count }, (_, i) => i + 1).map((n) => {
            const m = t.seats[n];
            return (
              <li key={n} className="flex items-center gap-2 text-xs">
                <span className="w-6 font-mono font-semibold">{n}</span>
                <select aria-label={`État du siège ${n}`} value={m?.state ?? 'active'} disabled={Boolean(m?.occupant)}
                  onChange={(e) => setSeat(n, { state: e.target.value })} className="h-7 flex-1 rounded border border-night/15 px-1 text-xs">
                  {Object.entries(SEAT_STATE).map(([k, l]) => <option key={k} value={k}>{l}</option>)}
                </select>
                <label className="flex items-center gap-1"><input type="checkbox" className="accent-burgundy" checked={m?.is_accessible ?? false} onChange={(e) => setSeat(n, { is_accessible: e.target.checked })} />PMR</label>
                {m?.occupant && <span className="truncate text-muted" title={m.occupant}>· occupé</span>}
              </li>
            );
          })}
        </ul>
      </details>
    </div>
  );
}
