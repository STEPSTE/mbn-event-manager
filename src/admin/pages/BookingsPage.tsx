// Liste des réservations : recherche, filtres, tri, actions groupées, exports
// et création manuelle (guichet, réservation pour un tiers).
import { useState } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import { AlertTriangle, Plus, RefreshCw } from 'lucide-react';
import { Badge, Button } from '@/components/ui';
import { useToast } from '@/components/Toaster';
import { rpc } from '@/lib/api';
import { useAsync } from '@/lib/useAsync';
import { formatCents, formatCompactDateTime } from '@shared/format.ts';
import { useAdmin } from '../AdminContext';
import {
  ConfirmDialog, DataTable, ExportButtons, FilterSelect, LoadError, PageHeader, Pagination, SearchInput,
  StatusBadge, optionsFrom, type Column,
} from '../components/common';
import { CreateBookingDialog } from '../components/CreateBookingDialog';
import { exportCsv, exportPdf, exportXlsx, type ExportColumn } from '../lib/export';
import { compact, fetchAll, useRooms, useSearchField, useUrlFilters } from '../lib/hooks';
import {
  BOOKING_STATUS, CATEGORY_SHORT, METHOD_LABEL, PAYMENT_STATUS, SOURCE_LABEL, VERIFICATION_STATUS, labelOf,
} from '../lib/labels';
import type { BookingRow, Paged } from '../lib/types';

const KEYS = ['q', 'status', 'payment_status', 'category', 'pass', 'method', 'verification', 'needs_attention', 'room_id', 'sort', 'dir', 'page'] as const;
const LIMIT = 25;

export const BOOKING_EXPORT_COLUMNS: ExportColumn[] = [
  { key: 'reference', label: 'Référence' },
  { key: 'created', label: 'Créée le' },
  { key: 'status', label: 'Statut' },
  { key: 'primary_name', label: 'Participant principal' },
  { key: 'primary_email', label: 'E-mail' },
  { key: 'primary_phone', label: 'Téléphone' },
  { key: 'institution', label: 'Établissement' },
  { key: 'category', label: 'Catégorie' },
  { key: 'pass', label: 'Pass' },
  { key: 'seats_count', label: 'Places' },
  { key: 'total', label: 'Montant (€)' },
  { key: 'paid', label: 'Payé (€)' },
  { key: 'method', label: 'Moyen de paiement' },
  { key: 'payment_status', label: 'Paiement' },
  { key: 'verification', label: 'Vérification catégorie' },
  { key: 'placement', label: 'Placement' },
  { key: 'expires', label: 'Échéance' },
  { key: 'source', label: 'Origine' },
];

export function bookingExportRow(b: BookingRow): Record<string, unknown> {
  return {
    reference: b.reference,
    created: formatCompactDateTime(b.created_at),
    status: labelOf(BOOKING_STATUS, b.status).label,
    primary_name: b.primary_name,
    primary_email: b.primary_email,
    primary_phone: b.primary_phone,
    institution: b.institution,
    category: b.category_label,
    pass: b.pass_name,
    seats_count: b.seats_count,
    total: b.total_cents / 100,
    paid: b.amount_paid_cents / 100,
    method: METHOD_LABEL[b.payment_method] ?? b.payment_method,
    payment_status: labelOf(PAYMENT_STATUS, b.payment_status).label,
    verification: labelOf(VERIFICATION_STATUS, b.category_verification).label,
    placement: b.placement,
    expires: b.expires_at ? formatCompactDateTime(b.expires_at) : '',
    source: SOURCE_LABEL[b.source] ?? b.source,
  };
}

type BulkAction = 'cancel' | 'resend_tickets' | 'payment_reminder' | 'verify_category';

export default function BookingsPage() {
  const { eventId, event, can } = useAdmin();
  const toast = useToast();
  const navigate = useNavigate();
  const [f, setF] = useUrlFilters(KEYS);
  const [search, setSearch] = useSearchField(f.q, (q) => setF({ q }));
  const offset = (Number(f.page || 1) - 1) * LIMIT;
  const params = compact({
    search: f.q, status: f.status, payment_status: f.payment_status, category: f.category, pass: f.pass,
    method: f.method, verification: f.verification, needs_attention: f.needs_attention === '1', room_id: f.room_id,
    sort: f.sort || 'created_at', dir: f.dir || 'desc',
  });
  const list = useAsync(
    () => rpc<Paged<BookingRow>>('admin_list_bookings', { p_event_id: eventId, p_params: { ...params, limit: LIMIT, offset } }),
    [eventId, JSON.stringify(params), offset],
  );
  const rooms = useRooms(eventId);
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const [bulk, setBulk] = useState<BulkAction | null>(null);
  const [creating, setCreating] = useState(false);

  const runBulk = async (action: BulkAction, p: Record<string, unknown> = {}) => {
    const res = await rpc<{ ok: number; errors: Array<{ booking_id: string; error: string }> }>('admin_bulk_bookings', {
      p_booking_ids: [...selected], p_action: action, p_params: p,
    });
    if (res.errors.length) toast.error(`${res.ok} réservation(s) traitée(s), ${res.errors.length} en erreur : ${res.errors[0].error}`);
    else toast.success(`${res.ok} réservation(s) traitée(s).`);
    setSelected(new Set());
    await list.reload();
  };

  const columns: Column<BookingRow>[] = [
    {
      key: 'reference', header: 'Référence', sortable: true,
      cell: (b) => (
        <div className="space-y-1">
          <Link to={`/admin/reservations/${b.id}`} className="font-mono text-sm font-semibold whitespace-nowrap text-burgundy hover:underline">{b.reference}</Link>
          <div className="flex flex-wrap gap-1">
            {b.source === 'admin' && <Badge tone="neutral">Back-office</Badge>}
            {b.needs_attention && <Badge tone="danger" icon={<AlertTriangle className="size-3" aria-hidden />}>À traiter</Badge>}
          </div>
        </div>
      ),
    },
    {
      key: 'last_name', header: 'Participant principal', sortable: true,
      cell: (b) => (
        <div className="min-w-0">
          <p className="font-medium text-night">{b.primary_name ?? '—'}</p>
          <p className="truncate text-xs text-muted">{b.primary_email}</p>
        </div>
      ),
    },
    {
      key: 'pass', header: 'Pass',
      cell: (b) => (
        <div>
          <p>{b.pass_name}</p>
          <p className="text-xs text-muted">{CATEGORY_SHORT[b.category_code] ?? b.category_label}{b.category_verification === 'pending' && ' · à vérifier'}</p>
        </div>
      ),
    },
    {
      key: 'total_cents', header: 'Montant', sortable: true, className: 'text-right',
      cell: (b) => (
        <div className="text-right tabular-nums">
          <p className="font-medium">{formatCents(b.total_cents)}</p>
          {b.amount_paid_cents > 0 && b.amount_paid_cents < b.total_cents && <p className="text-xs text-muted">payé {formatCents(b.amount_paid_cents)}</p>}
        </div>
      ),
    },
    { key: 'status', header: 'Statut', sortable: true, cell: (b) => <StatusBadge map={BOOKING_STATUS} value={b.status} /> },
    {
      key: 'payment_status', header: 'Paiement', sortable: true,
      cell: (b) => (
        <div className="space-y-1">
          <StatusBadge map={PAYMENT_STATUS} value={b.payment_status} />
          <p className="text-xs text-muted">{METHOD_LABEL[b.payment_method]}{b.pending_proofs > 0 && ` · ${b.pending_proofs} justificatif(s)`}</p>
        </div>
      ),
    },
    {
      key: 'placement', header: 'Placement', hideOnMobile: true,
      cell: (b) => b.placement
        ? <p className="font-mono text-xs leading-relaxed whitespace-nowrap">{b.placement.split(", ").map((s) => <span key={s} className="block">{s}</span>)}</p>
        : <span className="text-xs text-muted">{b.status === 'waitlisted' ? 'Liste d’attente' : 'Non placé'}</span>,
    },
    {
      key: 'created_at', header: 'Créée le', sortable: true, hideOnMobile: true,
      cell: (b) => (
        <div className="text-xs whitespace-nowrap">
          <p>{formatCompactDateTime(b.created_at)}</p>
          {b.status === 'pending' && b.expires_at && <p className="text-muted">échéance {formatCompactDateTime(b.expires_at)}</p>}
        </div>
      ),
    },
  ];

  const doExport = async (format: 'csv' | 'xlsx' | 'pdf') => {
    const rows = (await fetchAll<BookingRow>('admin_list_bookings', eventId, params)).map(bookingExportRow);
    const name = 'reservations';
    if (format === 'csv') exportCsv(name, BOOKING_EXPORT_COLUMNS, rows);
    else if (format === 'xlsx') await exportXlsx(name, 'Réservations', BOOKING_EXPORT_COLUMNS, rows);
    else await exportPdf(name, 'Réservations', `${event?.name ?? ''} — ${rows.length} réservation(s)`,
      BOOKING_EXPORT_COLUMNS.filter((c) => ['reference', 'status', 'primary_name', 'category', 'pass', 'total', 'payment_status', 'placement', 'created'].includes(c.key)), rows);
  };

  const anyFilter = KEYS.some((k) => !['sort', 'dir', 'page'].includes(k) && f[k]);
  return (
    <div>
      <PageHeader
        title="Réservations"
        description="Toutes les réservations de l’événement. Cliquez sur une réservation pour la gérer (paiements, placement, billets, historique)."
        actions={<>
          <Button variant="secondary" size="sm" icon={<RefreshCw className="size-4" aria-hidden />} onClick={() => void list.reload()} loading={list.loading}>Actualiser</Button>
          {can('bookings.write') && <Button size="sm" icon={<Plus className="size-4" aria-hidden />} onClick={() => setCreating(true)}>Nouvelle réservation</Button>}
        </>}
      />

      <div className="mb-4 space-y-3 rounded-2xl border border-line bg-white p-4 shadow-sm">
        <div className="flex flex-wrap items-end gap-3">
          <SearchInput value={search} onChange={setSearch} label="Rechercher une réservation" placeholder="Référence, nom, e-mail, téléphone…" />
          {anyFilter && <Button size="sm" variant="ghost" onClick={() => { setSearch(''); setF({ q: '', status: '', payment_status: '', category: '', pass: '', method: '', verification: '', needs_attention: '', room_id: '' }); }}>Effacer les filtres</Button>}
        </div>
        <div className="grid grid-cols-2 gap-3 sm:grid-cols-3 lg:grid-cols-7">
          <FilterSelect label="Statut" value={f.status} onChange={(v) => setF({ status: v })} options={optionsFrom(BOOKING_STATUS)} />
          <FilterSelect label="Paiement" value={f.payment_status} onChange={(v) => setF({ payment_status: v })} options={optionsFrom(PAYMENT_STATUS)} />
          <FilterSelect label="Catégorie" value={f.category} onChange={(v) => setF({ category: v })} allLabel="Toutes"
            options={[{ value: 'student', label: 'Étudiant' }, { value: 'staff', label: 'Administration' }]} />
          <FilterSelect label="Pass" value={f.pass} onChange={(v) => setF({ pass: v })} options={[{ value: 'solo', label: 'Solo' }, { value: 'couple', label: 'Couple' }]} />
          <FilterSelect label="Moyen" value={f.method} onChange={(v) => setF({ method: v })} options={optionsFrom(METHOD_LABEL)} />
          <FilterSelect label="Vérification" value={f.verification} onChange={(v) => setF({ verification: v })} allLabel="Toutes" options={optionsFrom(VERIFICATION_STATUS)} />
          <FilterSelect label="Salle" value={f.room_id} onChange={(v) => setF({ room_id: v })} allLabel="Toutes"
            options={(rooms.data ?? []).map((r) => ({ value: r.id, label: r.name }))} />
        </div>
        <label className="inline-flex cursor-pointer items-center gap-2 text-sm">
          <input type="checkbox" className="size-4 accent-burgundy" checked={f.needs_attention === '1'}
            onChange={(e) => setF({ needs_attention: e.target.checked ? '1' : '' })} />
          Uniquement les réservations nécessitant une intervention
        </label>
      </div>

      <div className="mb-3 flex flex-wrap items-center justify-between gap-3">
        {selected.size > 0 ? (
          <div className="flex flex-wrap items-center gap-2 rounded-xl bg-night px-3 py-2 text-sm text-white" role="region" aria-label="Actions groupées">
            <span className="font-semibold">{selected.size} sélectionnée(s)</span>
            {can('communications.send') && <Button size="sm" variant="gold" onClick={() => setBulk('payment_reminder')}>Relancer le paiement</Button>}
            {can('tickets.issue') && <Button size="sm" variant="secondary" onClick={() => setBulk('resend_tickets')}>Renvoyer les billets</Button>}
            {can('bookings.write') && <Button size="sm" variant="secondary" onClick={() => setBulk('verify_category')}>Valider la catégorie</Button>}
            {can('bookings.write') && <Button size="sm" variant="danger" onClick={() => setBulk('cancel')}>Annuler</Button>}
            <Button size="sm" variant="ghost" className="text-white hover:bg-white/10" onClick={() => setSelected(new Set())}>Désélectionner</Button>
          </div>
        ) : <span />}
        <ExportButtons onExport={doExport} />
      </div>

      {list.error ? <LoadError error={list.error} onRetry={list.reload} /> : (
        <DataTable
          caption="Liste des réservations"
          columns={columns}
          rows={list.data?.rows}
          loading={list.loading}
          selected={can('bookings.write') || can('communications.send') || can('tickets.issue') ? selected : undefined}
          onSelectedChange={setSelected}
          sort={{ key: f.sort || 'created_at', dir: (f.dir as 'asc' | 'desc') || 'desc' }}
          onSortChange={(s) => setF({ sort: s.key, dir: s.dir })}
          onRowClick={(b) => navigate(`/admin/reservations/${b.id}`)}
          empty={anyFilter ? 'Aucune réservation ne correspond à ces filtres.' : 'Aucune réservation pour le moment.'}
        />
      )}
      {list.data && <Pagination total={list.data.total} limit={LIMIT} offset={offset} onChange={(o) => setF({ page: String(o / LIMIT + 1) }, false)} />}

      <ConfirmDialog open={bulk === 'cancel'} onClose={() => setBulk(null)} tone="danger" confirmLabel="Annuler les réservations"
        title={`Annuler ${selected.size} réservation(s)`}
        description="Les places sont libérées et les billets éventuels révoqués. Les paiements déjà validés restent à rembourser manuellement."
        reason={{ label: 'Motif d’annulation (communiqué au participant)', required: true }}
        options={[{ key: 'notify', label: 'Informer les participants par e-mail', initial: true }]}
        onConfirm={({ reason, options }) => runBulk('cancel', { reason, notify: options.notify })} />
      <ConfirmDialog open={bulk === 'payment_reminder'} onClose={() => setBulk(null)} confirmLabel="Envoyer les relances"
        title={`Relancer ${selected.size} réservation(s)`}
        description="Un e-mail de relance avec les instructions de paiement est envoyé aux réservations en attente de paiement."
        onConfirm={() => runBulk('payment_reminder')} />
      <ConfirmDialog open={bulk === 'resend_tickets'} onClose={() => setBulk(null)} confirmLabel="Renvoyer"
        title={`Renvoyer les billets de ${selected.size} réservation(s)`}
        description="Les billets actifs sont renvoyés par e-mail (réservations confirmées uniquement)."
        onConfirm={() => runBulk('resend_tickets')} />
      <ConfirmDialog open={bulk === 'verify_category'} onClose={() => setBulk(null)} tone="success" confirmLabel="Valider"
        title={`Valider la catégorie de ${selected.size} réservation(s)`}
        description="Confirme l’appartenance à l’administration après vérification."
        reason={{ label: 'Note interne (facultative)' }}
        onConfirm={({ reason }) => runBulk('verify_category', { note: reason || null })} />

      {creating && event && (
        <CreateBookingDialog eventId={eventId} eventSlug={event.slug} onClose={() => setCreating(false)}
          onCreated={(id) => { setCreating(false); navigate(`/admin/reservations/${id}`); }} />
      )}
    </div>
  );
}
