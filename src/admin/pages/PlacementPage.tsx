// Plan de placement : visualisation par salle, actions manuelles (déplacer,
// échanger, déplacer un couple, verrouiller, libérer, bloquer), placement
// automatique, réorganisation avec aperçu et contrôle de cohérence.
// Les règles (capacité, adjacence des couples, zones) sont revérifiées en base.
import { useEffect, useMemo, useState } from 'react';
import { Link, useSearchParams } from 'react-router-dom';
import {
  ArrowLeftRight, CheckCircle2, Download, Lock, LockOpen, MousePointerClick, Move, Printer, RefreshCw, ShieldCheck,
  Sparkles, Unlink, Users, Wand2, X,
} from 'lucide-react';
import { Alert, Badge, Button, Checkbox, Dialog, Select, Spinner } from '@/components/ui';
import { useToast } from '@/components/Toaster';
import { rpc } from '@/lib/api';
import { errorCode, errorMessage } from '@/lib/errors';
import { downloadBytes } from '@/lib/download';
import { useAsync } from '@/lib/useAsync';
import { useAdmin } from '../AdminContext';
import { ConfirmDialog, LoadError, PageHeader, StatusBadge } from '../components/common';
import { PlanElements, SeatDot, SeatLegend, TableShapeSvg, ZoomableSvg, seatDescription } from '../components/SeatMap';
import { useRooms } from '../lib/hooks';
import { useLive } from '../lib/useLive';
import { ASSIGNMENT_STATUS, SEAT_STATE, SEAT_ZONE } from '../lib/labels';
import { buildRoomPlanPdf } from '../lib/plan-pdf';
import type { Paged, ParticipantRow, PlanSeat, RoomPlan } from '../lib/types';

type Mode =
  | { kind: 'idle' }
  | { kind: 'move'; seat: PlanSeat }
  | { kind: 'swap'; seat: PlanSeat }
  | { kind: 'couple'; bookingId: string; reference: string; first?: PlanSeat }
  | { kind: 'assign'; participant: ParticipantRow };

interface ReorgPreview {
  moves: Array<{ participant_id: string; reference: string; name: string; from_seat: string | null; to_seat: string; ticketed: boolean }>;
  failures: Array<{ reference: string }>;
  hash: string;
  bookings: number;
  applied: boolean;
}

export default function PlacementPage() {
  const { eventId, event, can } = useAdmin();
  const toast = useToast();
  const [params, setParams] = useSearchParams();
  const rooms = useRooms(eventId);
  const roomId = params.get('salle') || rooms.data?.find((r) => r.is_active)?.id || '';
  const plan = useAsync(() => (roomId ? rpc<RoomPlan>('admin_room_plan', { p_room_id: roomId }) : Promise.resolve(null)), [roomId]);
  const unplaced = useAsync(
    () => rpc<Paged<ParticipantRow>>('admin_list_participants', { p_event_id: eventId, p_params: { placement: 'unassigned', limit: 200 } }),
    [eventId],
  );
  const reloadAll = async () => {
    await Promise.all([plan.reload(), unplaced.reload(), rooms.reload()]);
  };
  useLive(reloadAll, { eventId, tables: ['seat_assignments', 'checkins'], intervalMs: 45_000 });

  const [selectedId, setSelectedId] = useState<string | null>(params.get('siege'));
  const [mode, setMode] = useState<Mode>({ kind: 'idle' });
  const [pending, setPending] = useState<null | { title: string; description: string; run: (force: boolean) => Promise<unknown> }>(null);
  const [releaseSeat, setReleaseSeat] = useState<PlanSeat | null>(null);
  const [blockSeats, setBlockSeats] = useState<PlanSeat | null>(null);
  const [reorg, setReorg] = useState(false);
  const [issues, setIssues] = useState<null | Array<{ type: string; reference: string; booking_id: string; message: string; seat_code?: string }>>(null);
  const [busy, setBusy] = useState<string | null>(null);

  const seats = useMemo(() => plan.data?.seats ?? [], [plan.data]);
  const selected = seats.find((s) => s.id === selectedId) ?? null;
  const writable = can('placement.write');

  useEffect(() => {
    setMode({ kind: 'idle' });
  }, [roomId]);

  const highlighted = useMemo(() => {
    const set = new Set<string>();
    if (mode.kind === 'move' || mode.kind === 'assign' || mode.kind === 'couple') {
      for (const s of seats) if (!s.occupant && s.state === 'active' && s.zone !== 'reserved') set.add(s.id);
    }
    if (mode.kind === 'swap') for (const s of seats) if (s.id !== mode.seat.id && s.state === 'active') set.add(s.id);
    if (selected?.occupant?.partner_seat_id) set.add(selected.occupant.partner_seat_id);
    return set;
  }, [mode, seats, selected]);

  const act = async (label: string, fn: () => Promise<unknown>) => {
    setBusy(label);
    try {
      await fn();
      toast.success(label);
      setMode({ kind: 'idle' });
      await reloadAll();
    } catch (e) {
      toast.error(errorMessage(e));
    } finally {
      setBusy(null);
    }
  };

  /** Opération pouvant nécessiter une confirmation de séparation de couple. */
  const confirmable = (title: string, description: string, run: (force: boolean) => Promise<unknown>) => {
    setPending({ title, description, run });
  };

  const onSeatClick = (s: PlanSeat) => {
    if (mode.kind === 'move') {
      if (s.occupant || s.state !== 'active') { toast.error('Choisissez un siège libre et disponible.'); return; }
      const from = mode.seat;
      confirmable('Confirmer le déplacement', `${from.occupant!.name} : ${from.code} → ${s.code}. Si un billet a déjà été émis, il est réémis et renvoyé par e-mail.`,
        (force) => rpc('admin_move_participant', { p_participant_id: from.occupant!.participant_id, p_target_seat_id: s.id, p_options: { force, notify: true } }));
      return;
    }
    if (mode.kind === 'swap') {
      if (s.id === mode.seat.id) return;
      const a = mode.seat;
      confirmable('Confirmer l’échange', `${a.code} (${a.occupant?.name ?? 'libre'}) ⇄ ${s.code} (${s.occupant?.name ?? 'libre'}). Les billets concernés sont réémis.`,
        (force) => rpc('admin_swap_seats', { p_seat_a: a.id, p_seat_b: s.id, p_options: { force, notify: true } }));
      return;
    }
    if (mode.kind === 'assign') {
      if (s.occupant || s.state !== 'active') { toast.error('Choisissez un siège libre et disponible.'); return; }
      const p = mode.participant;
      confirmable('Confirmer l’attribution', `${p.first_name} ${p.last_name} (${p.reference}) → ${s.code}.`,
        (force) => rpc('admin_assign_participant', { p_participant_id: p.id, p_seat_id: s.id, p_options: { force, notify: true } }));
      return;
    }
    if (mode.kind === 'couple') {
      if (s.occupant && s.occupant.booking_id !== mode.bookingId) { toast.error('Choisissez des sièges libres.'); return; }
      if (!mode.first) { setMode({ ...mode, first: s }); return; }
      const first = mode.first;
      confirmable('Confirmer le déplacement du couple', `${mode.reference} : ${first.code} et ${s.code}.`,
        (force) => rpc('admin_move_couple', { p_booking_id: mode.bookingId, p_seat_1: first.id, p_seat_2: s.id, p_options: { force, notify: true } }));
      return;
    }
    setSelectedId(s.id === selectedId ? null : s.id);
  };

  const exportPdf = async (withNames: boolean) => {
    if (!plan.data) return;
    setBusy('pdf');
    try {
      const bytes = await buildRoomPlanPdf(plan.data, event?.name ?? '', withNames);
      downloadBytes(bytes, `plan-${plan.data.room.code}.pdf`, 'application/pdf');
    } catch (e) {
      toast.error(errorMessage(e));
    } finally {
      setBusy(null);
    }
  };

  if (rooms.error) return <LoadError error={rooms.error} onRetry={rooms.reload} />;
  if (!rooms.data) return <Spinner />;
  const room = rooms.data.find((r) => r.id === roomId);

  return (
    <div className="space-y-4">
      <PageHeader title="Plan de placement"
        description="Les participants ne choisissent jamais leur place : l’attribution est automatique. Vous pouvez ajuster manuellement (les contraintes de capacité et d’adjacence des couples sont toujours vérifiées)."
        actions={<>
          <Button size="sm" variant="secondary" icon={<RefreshCw className="size-4" aria-hidden />} loading={plan.loading} onClick={() => void reloadAll()}>Actualiser</Button>
          <Button size="sm" variant="secondary" icon={<ShieldCheck className="size-4" aria-hidden />} loading={busy === 'check'}
            onClick={async () => { setBusy('check'); try { setIssues(await rpc('admin_consistency_report', { p_event_id: eventId })); } catch (e) { toast.error(errorMessage(e)); } finally { setBusy(null); } }}>
            Contrôle de cohérence
          </Button>
          {writable && <Button size="sm" variant="secondary" icon={<Wand2 className="size-4" aria-hidden />} onClick={() => setReorg(true)}>Réorganiser</Button>}
          {writable && (
            <Button size="sm" icon={<Sparkles className="size-4" aria-hidden />} loading={busy === 'auto'}
              onClick={() => act('Placement automatique terminé.', async () => {
                const r = await rpc<{ placed: number; failed: Array<{ reference: string }> }>('admin_auto_place', { p_event_id: eventId });
                if (r.failed.length) toast.error(`${r.placed} réservation(s) placée(s). Sans place compatible : ${r.failed.map((x) => x.reference).join(', ')}.`);
              })}>
              Placement automatique
            </Button>
          )}
        </>} />

      <nav aria-label="Salles" className="flex flex-wrap gap-2">
        {rooms.data.map((r) => (
          <button key={r.id} type="button" onClick={() => { setParams({ salle: r.id }, { replace: true }); setSelectedId(null); }}
            aria-current={r.id === roomId ? 'page' : undefined}
            className={`cursor-pointer rounded-xl border px-4 py-2 text-left text-sm transition-colors ${r.id === roomId ? 'border-burgundy bg-burgundy text-white' : 'border-line bg-white hover:border-burgundy/40'}`}>
            <span className="block font-semibold">{r.name}{!r.is_active && ' (inactive)'}</span>
            <span className={`block text-xs ${r.id === roomId ? 'text-white/80' : 'text-muted'}`}>
              {r.stats.confirmed + r.stats.temporary} / {r.capacity} occupées · {r.stats.free} libres
            </span>
          </button>
        ))}
      </nav>

      {room && !room.layout_validated && (
        <Alert tone="warning" title="Plan provisoire">
          Ce plan est un modèle à valider : vérifiez la disposition réelle de la salle dans l’éditeur avant l’ouverture des réservations.
          {can('rooms.manage') && <> <Link className="font-semibold underline" to={`/admin/salles/${room.id}/editeur`}>Ouvrir l’éditeur</Link></>}
        </Alert>
      )}

      {mode.kind !== 'idle' && (
        <div className="sticky top-16 z-20 flex flex-wrap items-center gap-3 rounded-xl bg-night px-4 py-3 text-sm text-white shadow-lg" role="status">
          <MousePointerClick className="size-5 text-gold" aria-hidden />
          <span className="flex-1">
            {mode.kind === 'move' && <>Déplacer <strong>{mode.seat.occupant?.name}</strong> : cliquez sur un siège libre (cerclé de vert).</>}
            {mode.kind === 'swap' && <>Échanger <strong>{mode.seat.code}</strong> : cliquez sur l’autre siège.</>}
            {mode.kind === 'assign' && <>Placer <strong>{mode.participant.first_name} {mode.participant.last_name}</strong> : cliquez sur un siège libre.</>}
            {mode.kind === 'couple' && <>Couple <strong>{mode.reference}</strong> : choisissez {mode.first ? <>le second siège (adjacent à {mode.first.code})</> : 'le premier siège'}.</>}
          </span>
          <Button size="sm" variant="secondary" icon={<X className="size-4" aria-hidden />} onClick={() => setMode({ kind: 'idle' })}>Annuler</Button>
        </div>
      )}

      <div className="grid gap-4 xl:grid-cols-[1fr_360px]">
        <div className="space-y-3">
          {plan.error ? <LoadError error={plan.error} onRetry={plan.reload} /> : !plan.data ? <Spinner /> : (
            <>
              <ZoomableSvg width={plan.data.room.plan_width} height={plan.data.room.plan_height} label={`Plan de ${plan.data.room.name}`}>
                <PlanElements elements={plan.data.layout?.elements ?? []} />
                {plan.data.tables.map((t) => <TableShapeSvg key={t.id} t={t} selected={selected?.table_id === t.id} />)}
                {seats.map((s) => (
                  <SeatDot key={s.id} s={s} selected={s.id === selectedId || (mode.kind === 'couple' && mode.first?.id === s.id)}
                    highlighted={highlighted.has(s.id)} onClick={() => onSeatClick(s)} />
                ))}
              </ZoomableSvg>
              <div className="flex flex-wrap items-center justify-between gap-3">
                <SeatLegend />
                <div className="flex gap-2 print:hidden">
                  <Button size="sm" variant="secondary" icon={<Printer className="size-4" aria-hidden />} onClick={() => window.print()}>Imprimer</Button>
                  <Button size="sm" variant="secondary" icon={<Download className="size-4" aria-hidden />} loading={busy === 'pdf'} onClick={() => void exportPdf(true)}>PDF (plan + liste)</Button>
                </div>
              </div>
            </>
          )}
        </div>

        <aside className="space-y-4 print:hidden" aria-label="Détails et actions">
          {selected ? (
            <SeatPanel seat={selected} plan={plan.data!} writable={writable} busy={busy}
              onClose={() => setSelectedId(null)}
              onMove={() => setMode({ kind: 'move', seat: selected })}
              onSwap={() => setMode({ kind: 'swap', seat: selected })}
              onCouple={() => setMode({ kind: 'couple', bookingId: selected.occupant!.booking_id, reference: selected.occupant!.reference })}
              onRelease={() => setReleaseSeat(selected)}
              onBlock={() => setBlockSeats(selected)}
              act={act} />
          ) : (
            <div className="rounded-2xl border border-line bg-white p-4 text-sm text-muted shadow-sm">
              Sélectionnez un siège sur le plan (clic ou touche Entrée) pour voir son occupant et les actions disponibles.
            </div>
          )}
          <section className="rounded-2xl border border-line bg-white shadow-sm" aria-labelledby="unplaced-title">
            <h2 id="unplaced-title" className="flex items-center gap-2 border-b border-line px-4 py-3 text-sm font-semibold">
              <Users className="size-4" aria-hidden /> Participants sans place ({unplaced.data?.total ?? '…'})
            </h2>
            <ul className="max-h-80 divide-y divide-line overflow-y-auto">
              {(unplaced.data?.rows ?? []).map((p) => (
                <li key={p.id} className="flex items-center gap-2 px-4 py-2 text-sm">
                  <span className="min-w-0 flex-1">
                    <span className="block truncate font-medium">{p.first_name} {p.last_name}</span>
                    <span className="block text-xs text-muted">{p.reference} · {p.category_label} · {p.pass_name}{p.booking_status === 'waitlisted' ? ' · liste d’attente' : ''}</span>
                  </span>
                  {writable && p.booking_status !== 'waitlisted' && (
                    <Button size="sm" variant="ghost" onClick={() => setMode({ kind: 'assign', participant: p })}>Placer</Button>
                  )}
                </li>
              ))}
              {unplaced.data?.rows.length === 0 && <li className="px-4 py-6 text-center text-sm text-muted">Tous les participants actifs sont placés.</li>}
            </ul>
          </section>
        </aside>
      </div>

      {/* Confirmation (avec forçage explicite en cas de séparation de couple) */}
      {pending && (
        <PendingDialog pending={pending} onClose={() => setPending(null)} onDone={async () => { setPending(null); setMode({ kind: 'idle' }); await reloadAll(); }} />
      )}
      <ConfirmDialog open={releaseSeat !== null} onClose={() => setReleaseSeat(null)} tone="danger" confirmLabel="Libérer la place"
        title={`Libérer ${releaseSeat?.code ?? ''}`}
        description={`${releaseSeat?.occupant?.name ?? ''} n’aura plus de place : son billet éventuel est révoqué et la réservation est signalée pour être replacée.`}
        reason={{ label: 'Motif', required: true }}
        onConfirm={async ({ reason }) => { await rpc('admin_release_seat', { p_seat_id: releaseSeat!.id, p_reason: reason }); toast.success('Place libérée.'); await reloadAll(); }} />
      {blockSeats && <SeatStateDialog seat={blockSeats} onClose={() => setBlockSeats(null)} onDone={reloadAll} />}
      {reorg && <ReorganizeDialog eventId={eventId} roomId={roomId} roomName={room?.name ?? ''} onClose={() => setReorg(false)} onDone={reloadAll} />}
      <Dialog open={issues !== null} onClose={() => setIssues(null)} title="Contrôle de cohérence" size="lg">
        {issues?.length === 0 ? (
          <Alert tone="success" title="Aucune anomalie">Aucun participant confirmé sans place, aucun couple séparé, aucun billet incohérent.</Alert>
        ) : (
          <ul className="space-y-2">
            {issues?.map((i, k) => (
              <li key={k} className="rounded-lg border border-amber-300 bg-amber-50 px-3 py-2 text-sm">
                <Link to={`/admin/reservations/${i.booking_id}`} className="font-mono font-semibold text-burgundy hover:underline">{i.reference}</Link> — {i.message}{i.seat_code ? ` (${i.seat_code})` : ''}
              </li>
            ))}
          </ul>
        )}
      </Dialog>
    </div>
  );
}

function PendingDialog({ pending, onClose, onDone }: {
  pending: { title: string; description: string; run: (force: boolean) => Promise<unknown> };
  onClose: () => void; onDone: () => Promise<void>;
}) {
  const toast = useToast();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<{ code: string; message: string } | null>(null);
  const [force, setForce] = useState(false);
  const go = async () => {
    setBusy(true);
    setError(null);
    try {
      await pending.run(force);
      toast.success('Placement mis à jour.');
      await onDone();
    } catch (e) {
      setError({ code: errorCode(e), message: errorMessage(e) });
    } finally {
      setBusy(false);
    }
  };
  const forceable = error?.code === 'COUPLE_WOULD_BE_SEPARATED' || error?.code === 'SEATS_NOT_ADJACENT';
  return (
    <Dialog open onClose={busy ? () => undefined : onClose} title={pending.title}
      footer={<>
        <Button variant="secondary" onClick={onClose} disabled={busy}>Annuler</Button>
        <Button onClick={go} loading={busy} variant={force ? 'danger' : 'primary'} disabled={forceable && !force}>{force ? 'Confirmer malgré la séparation' : 'Confirmer'}</Button>
      </>}>
      <p className="text-sm">{pending.description}</p>
      {error && <Alert tone="error" className="mt-4">{error.message}</Alert>}
      {forceable && (
        <div className="mt-4 rounded-lg border border-red-200 bg-red-50 p-3">
          <Checkbox label="Je confirme explicitement que ce couple ne sera pas placé côte à côte (exception tracée dans le journal)." checked={force} onChange={(e) => setForce(e.target.checked)} />
        </div>
      )}
    </Dialog>
  );
}

function SeatPanel({ seat, plan, writable, busy, onClose, onMove, onSwap, onCouple, onRelease, onBlock, act }: {
  seat: PlanSeat; plan: RoomPlan; writable: boolean; busy: string | null; onClose: () => void;
  onMove: () => void; onSwap: () => void; onCouple: () => void; onRelease: () => void; onBlock: () => void;
  act: (label: string, fn: () => Promise<unknown>) => Promise<void>;
}) {
  const o = seat.occupant;
  const table = plan.tables.find((t) => t.id === seat.table_id);
  const partner = o?.partner_seat_id ? plan.seats.find((s) => s.id === o.partner_seat_id) : null;
  return (
    <section className="rounded-2xl border border-line bg-white shadow-sm" aria-labelledby="seat-title">
      <div className="flex items-start justify-between gap-2 border-b border-line px-4 py-3">
        <div>
          <h2 id="seat-title" className="font-mono text-lg font-bold">{seat.code}</h2>
          <p className="text-xs text-muted">{plan.room.name} · {table?.label} · place {seat.seat_number}</p>
        </div>
        <button type="button" onClick={onClose} className="cursor-pointer rounded p-1 text-muted hover:bg-night/5" aria-label="Fermer"><X className="size-4" aria-hidden /></button>
      </div>
      <div className="space-y-3 px-4 py-3 text-sm">
        <p className="sr-only">{seatDescription(seat)}</p>
        <div className="flex flex-wrap gap-1.5">
          <Badge>{SEAT_STATE[seat.state]}</Badge>
          <Badge tone={seat.zone === 'admin' ? 'gold' : 'neutral'}>Zone : {SEAT_ZONE[seat.zone]}</Badge>
          {seat.is_accessible && <Badge tone="info">Accessible PMR</Badge>}
        </div>
        {seat.block_reason && <p className="text-xs text-muted">Motif : {seat.block_reason}</p>}
        {o ? (
          <div className="rounded-lg bg-ivory p-3">
            <p className="font-semibold text-night">{o.name}</p>
            <p className="text-xs text-muted">{o.category_label} · {o.pass_name}</p>
            <div className="mt-2 flex flex-wrap gap-1.5">
              <StatusBadge map={ASSIGNMENT_STATUS} value={o.assignment_status} />
              {o.locked && <Badge icon={<Lock className="size-3" aria-hidden />}>Verrouillé</Badge>}
              {o.present && <Badge tone="success" icon={<CheckCircle2 className="size-3" aria-hidden />}>Présent</Badge>}
              {o.ticket_status === 'active' && <Badge tone="info">Billet émis</Badge>}
            </div>
            {partner && <p className="mt-2 text-xs">Partenaire : {partner.occupant?.name} ({partner.code})</p>}
            <Link to={`/admin/reservations/${o.booking_id}`} className="mt-2 inline-block text-xs font-semibold text-burgundy hover:underline">Réservation {o.reference}</Link>
          </div>
        ) : <p className="text-muted">Siège libre.</p>}

        {writable && (
          <div className="grid gap-2">
            {o && (
              <>
                <Button size="sm" variant="secondary" icon={<Move className="size-4" aria-hidden />} onClick={onMove} disabled={o.present}>Déplacer</Button>
                <Button size="sm" variant="secondary" icon={<ArrowLeftRight className="size-4" aria-hidden />} onClick={onSwap} disabled={o.present}>Échanger avec un autre siège</Button>
                {o.pass_code === 'couple' && <Button size="sm" variant="secondary" icon={<Users className="size-4" aria-hidden />} onClick={onCouple} disabled={o.present}>Déplacer le couple</Button>}
                <Button size="sm" variant="secondary" loading={busy === 'lock'}
                  icon={o.locked ? <LockOpen className="size-4" aria-hidden /> : <Lock className="size-4" aria-hidden />}
                  onClick={() => void act(o.locked ? 'Placement déverrouillé.' : 'Placement verrouillé.', () => rpc('admin_lock_assignment', { p_participant_id: o.participant_id, p_locked: !o.locked }))}>
                  {o.locked ? 'Déverrouiller' : 'Verrouiller (exclu des réorganisations)'}
                </Button>
                <Button size="sm" variant="ghost" className="text-red-700" icon={<Unlink className="size-4" aria-hidden />} onClick={onRelease} disabled={o.present}>Libérer la place</Button>
              </>
            )}
            {!o && (
              <>
                <Button size="sm" variant="secondary" onClick={onBlock}>État, zone et accessibilité…</Button>
                <Button size="sm" variant="secondary" icon={<ArrowLeftRight className="size-4" aria-hidden />} onClick={onSwap}>Y déplacer un occupant (échange)</Button>
              </>
            )}
            {table && (
              <Button size="sm" variant="ghost"
                onClick={() => void act(table.is_blocked ? `Table ${table.label} débloquée.` : `Table ${table.label} bloquée pour l’attribution automatique.`,
                  () => rpc('admin_set_table_blocked', { p_table_id: table.id, p_blocked: !table.is_blocked }))}>
                {table.is_blocked ? `Débloquer la table ${table.label}` : `Bloquer la table ${table.label}`}
              </Button>
            )}
          </div>
        )}
      </div>
    </section>
  );
}

function SeatStateDialog({ seat, onClose, onDone }: { seat: PlanSeat; onClose: () => void; onDone: () => Promise<void> }) {
  const toast = useToast();
  const [state, setState] = useState(seat.state);
  const [zone, setZone] = useState(seat.zone);
  const [accessible, setAccessible] = useState(seat.is_accessible);
  return (
    <ConfirmDialog open onClose={onClose} title={`Siège ${seat.code}`} confirmLabel="Enregistrer"
      reason={{ label: 'Motif du blocage (si bloqué ou désactivé)', initial: seat.block_reason ?? '' }}
      onConfirm={async ({ reason }) => {
        if (state !== seat.state) await rpc('admin_set_seats_state', { p_seat_ids: [seat.id], p_state: state, p_reason: reason || null });
        if (zone !== seat.zone) await rpc('admin_set_seats_zone', { p_seat_ids: [seat.id], p_zone: zone });
        if (accessible !== seat.is_accessible) await rpc('admin_set_seats_accessible', { p_seat_ids: [seat.id], p_accessible: accessible });
        toast.success('Siège mis à jour.');
        await onDone();
      }}>
      <div className="grid gap-4 sm:grid-cols-2">
        <label className="text-sm font-medium">État
          <Select className="mt-1" value={state} onChange={(e) => setState(e.target.value)}>
            {Object.entries(SEAT_STATE).map(([k, l]) => <option key={k} value={k}>{l}</option>)}
          </Select>
        </label>
        <label className="text-sm font-medium">Zone
          <Select className="mt-1" value={zone} onChange={(e) => setZone(e.target.value)}>
            {Object.entries(SEAT_ZONE).map(([k, l]) => <option key={k} value={k}>{l}</option>)}
          </Select>
        </label>
      </div>
      <Checkbox label="Place accessible (PMR)" checked={accessible} onChange={(e) => setAccessible(e.target.checked)} />
    </ConfirmDialog>
  );
}

function ReorganizeDialog({ eventId, roomId, roomName, onClose, onDone }: {
  eventId: string; roomId: string; roomName: string; onClose: () => void; onDone: () => Promise<void>;
}) {
  const toast = useToast();
  const [scopeRoom, setScopeRoom] = useState(true);
  const [includeTicketed, setIncludeTicketed] = useState(false);
  const [preview, setPreview] = useState<ReorgPreview | null>(null);
  const [busy, setBusy] = useState<'preview' | 'apply' | null>(null);
  const [error, setError] = useState<string | null>(null);
  const scope = { room_id: scopeRoom ? roomId : null, include_ticketed: includeTicketed };
  const run = async (apply: boolean) => {
    setBusy(apply ? 'apply' : 'preview');
    setError(null);
    try {
      const res = await rpc<ReorgPreview>('admin_reorganize', { p_event_id: eventId, p_scope: scope, p_apply: apply, p_expected_hash: apply ? preview?.hash : null });
      if (apply) {
        toast.success(`Réorganisation appliquée : ${res.moves.length} déplacement(s).`);
        await onDone();
        onClose();
      } else setPreview(res);
    } catch (e) {
      setError(errorMessage(e));
      if (errorCode(e) === 'PLAN_CHANGED') setPreview(null);
    } finally {
      setBusy(null);
    }
  };
  return (
    <Dialog open onClose={onClose} size="xl" title="Réorganisation intelligente"
      description="Recalcule le placement pour regrouper les places libres et respecter les priorités. Les placements verrouillés ne sont jamais modifiés. Rien n’est appliqué sans votre validation de l’aperçu."
      footer={<>
        <Button variant="secondary" onClick={onClose}>Fermer</Button>
        <Button variant="secondary" onClick={() => void run(false)} loading={busy === 'preview'}>{preview ? 'Recalculer l’aperçu' : 'Calculer l’aperçu'}</Button>
        <Button onClick={() => void run(true)} loading={busy === 'apply'} disabled={!preview || preview.moves.length === 0 || preview.failures.length > 0}>Appliquer</Button>
      </>}>
      <div className="space-y-3">
        <Checkbox label={`Limiter à la salle affichée (${roomName})`} checked={scopeRoom} onChange={(e) => { setScopeRoom(e.target.checked); setPreview(null); }} />
        <Checkbox label="Inclure les participants ayant déjà un billet (billets réémis et renvoyés par e-mail)" checked={includeTicketed}
          onChange={(e) => { setIncludeTicketed(e.target.checked); setPreview(null); }} />
        {error && <Alert tone="error">{error}</Alert>}
        {preview && (
          <>
            <Alert tone={preview.failures.length ? 'error' : 'info'}>
              {preview.bookings} réservation(s) concernée(s) · {preview.moves.length} déplacement(s)
              {preview.failures.length > 0 && ` · ${preview.failures.length} réservation(s) ne pourraient pas être replacées (${preview.failures.map((f) => f.reference).join(', ')}) : application impossible.`}
            </Alert>
            {preview.moves.length > 0 && (
              <div className="max-h-80 overflow-auto rounded-lg border border-line">
                <table className="w-full text-left text-sm">
                  <caption className="sr-only">Déplacements proposés</caption>
                  <thead className="bg-ivory text-xs text-muted uppercase"><tr><th scope="col" className="px-3 py-2">Participant</th><th scope="col" className="px-3 py-2">Réservation</th><th scope="col" className="px-3 py-2">Actuel</th><th scope="col" className="px-3 py-2">Proposé</th></tr></thead>
                  <tbody>
                    {preview.moves.map((m) => (
                      <tr key={m.participant_id} className="border-t border-line">
                        <td className="px-3 py-1.5">{m.name}{m.ticketed && <Badge tone="warning" className="ml-1">billet réémis</Badge>}</td>
                        <td className="px-3 py-1.5 font-mono text-xs">{m.reference}</td>
                        <td className="px-3 py-1.5 font-mono text-xs">{m.from_seat ?? '—'}</td>
                        <td className="px-3 py-1.5 font-mono text-xs font-semibold">{m.to_seat}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </>
        )}
      </div>
    </Dialog>
  );
}
