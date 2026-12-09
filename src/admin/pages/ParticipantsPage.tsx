// Participants : liste nominative (une ligne par personne), placement, billet, présence.
import { Link } from 'react-router-dom';
import { Lock, RefreshCw } from 'lucide-react';
import { Badge, Button } from '@/components/ui';
import { rpc } from '@/lib/api';
import { useAsync } from '@/lib/useAsync';
import { formatCompactDateTime } from '@shared/format.ts';
import { useAdmin } from '../AdminContext';
import {
  DataTable, ExportButtons, FilterSelect, LoadError, PageHeader, Pagination, SearchInput, StatusBadge, optionsFrom, type Column,
} from '../components/common';
import { exportCsv, exportPdf, exportXlsx, type ExportColumn } from '../lib/export';
import { compact, fetchAll, useRooms, useSearchField, useUrlFilters } from '../lib/hooks';
import { ASSIGNMENT_STATUS, BOOKING_STATUS, TICKET_STATUS, labelOf } from '../lib/labels';
import type { Paged, ParticipantRow } from '../lib/types';

const KEYS = ['q', 'booking_status', 'category', 'room_id', 'placement', 'inactive', 'page'] as const;
const LIMIT = 50;

const EXPORT_COLUMNS: ExportColumn[] = [
  { key: 'last_name', label: 'Nom' },
  { key: 'first_name', label: 'Prénom' },
  { key: 'category', label: 'Catégorie' },
  { key: 'institution', label: 'Établissement' },
  { key: 'campus', label: 'Campus' },
  { key: 'detail', label: 'Classe / fonction' },
  { key: 'email', label: 'E-mail' },
  { key: 'phone', label: 'Téléphone' },
  { key: 'reference', label: 'Réservation' },
  { key: 'pass', label: 'Pass' },
  { key: 'status', label: 'Statut' },
  { key: 'room', label: 'Salle' },
  { key: 'table', label: 'Table' },
  { key: 'seat', label: 'Siège' },
  { key: 'ticket', label: 'Billet' },
  { key: 'present', label: 'Présent' },
];

export default function ParticipantsPage() {
  const { eventId, event } = useAdmin();
  const [f, setF] = useUrlFilters(KEYS);
  const [search, setSearch] = useSearchField(f.q, (q) => setF({ q }));
  const offset = (Number(f.page || 1) - 1) * LIMIT;
  const params = compact({
    search: f.q, booking_status: f.booking_status, category: f.category, room_id: f.room_id, placement: f.placement,
    include_inactive: f.inactive === '1',
  });
  const list = useAsync(
    () => rpc<Paged<ParticipantRow>>('admin_list_participants', { p_event_id: eventId, p_params: { ...params, limit: LIMIT, offset } }),
    [eventId, JSON.stringify(params), offset],
  );
  const rooms = useRooms(eventId);

  const columns: Column<ParticipantRow>[] = [
    {
      key: 'name', header: 'Participant',
      cell: (p) => (
        <div>
          <p className="font-medium text-night">{p.last_name.toUpperCase()} {p.first_name}</p>
          <p className="text-xs text-muted">{p.category_label}{p.class_name ? ` · ${p.class_name}` : ''}{p.job_title ? ` · ${p.job_title}` : ''}</p>
        </div>
      ),
    },
    { key: 'institution', header: 'Établissement', hideOnMobile: true, cell: (p) => <span className="text-sm">{p.institution ?? '—'}{p.campus && <span className="block text-xs text-muted">{p.campus}</span>}</span> },
    {
      key: 'booking', header: 'Réservation',
      cell: (p) => (
        <div>
          <Link to={`/admin/reservations/${p.booking_id}`} className="font-mono text-sm font-semibold whitespace-nowrap text-burgundy hover:underline">{p.reference}</Link>
          <div className="mt-1"><StatusBadge map={BOOKING_STATUS} value={p.booking_status} /></div>
        </div>
      ),
    },
    {
      key: 'seat', header: 'Placement',
      cell: (p) => p.seat_code ? (
        <div>
          <p className="font-mono text-sm whitespace-nowrap">{p.seat_code}</p>
          <div className="mt-1 flex gap-1">
            <StatusBadge map={ASSIGNMENT_STATUS} value={p.assignment_status} />
            {p.locked && <Badge icon={<Lock className="size-3" aria-hidden />}>Verrouillé</Badge>}
          </div>
        </div>
      ) : <span className="text-xs text-muted">Non placé</span>,
    },
    { key: 'ticket', header: 'Billet', cell: (p) => p.ticket_status ? <StatusBadge map={TICKET_STATUS} value={p.ticket_status} /> : <span className="text-xs text-muted">—</span> },
    {
      key: 'present', header: 'Entrée', hideOnMobile: true,
      cell: (p) => p.checked_in_at ? <span className="text-xs"><Badge tone="success">Présent</Badge><span className="mt-1 block text-muted">{formatCompactDateTime(p.checked_in_at)}</span></span> : <span className="text-xs text-muted">—</span>,
    },
  ];

  const doExport = async (format: 'csv' | 'xlsx' | 'pdf') => {
    const rows = (await fetchAll<ParticipantRow>('admin_list_participants', eventId, params)).map((p) => ({
      last_name: p.last_name, first_name: p.first_name, category: p.category_label, institution: p.institution, campus: p.campus,
      detail: p.class_name ?? p.job_title, email: p.email, phone: p.phone, reference: p.reference, pass: p.pass_name,
      status: labelOf(BOOKING_STATUS, p.booking_status).label, room: p.room_name, table: p.table_label, seat: p.seat_code,
      ticket: p.ticket_status ? labelOf(TICKET_STATUS, p.ticket_status).label : '', present: p.checked_in_at ? 'Oui' : 'Non',
    }));
    if (format === 'csv') exportCsv('participants', EXPORT_COLUMNS, rows);
    else if (format === 'xlsx') await exportXlsx('participants', 'Participants', EXPORT_COLUMNS, rows);
    else await exportPdf('participants', 'Liste des participants', `${event?.name ?? ''} — ${rows.length} participant(s)`,
      EXPORT_COLUMNS.filter((c) => !['email', 'phone', 'campus', 'detail'].includes(c.key)), rows);
  };

  return (
    <div>
      <PageHeader title="Participants" description="Une ligne par personne (les pass couple comptent deux participants, chacun avec son billet)."
        actions={<Button variant="secondary" size="sm" icon={<RefreshCw className="size-4" aria-hidden />} loading={list.loading} onClick={() => void list.reload()}>Actualiser</Button>} />
      <div className="mb-4 space-y-3 rounded-2xl border border-line bg-white p-4 shadow-sm">
        <SearchInput value={search} onChange={setSearch} label="Rechercher un participant" placeholder="Nom, prénom, e-mail, établissement, référence…" />
        <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
          <FilterSelect label="Statut réservation" value={f.booking_status} onChange={(v) => setF({ booking_status: v })} options={optionsFrom(BOOKING_STATUS)} />
          <FilterSelect label="Catégorie" value={f.category} onChange={(v) => setF({ category: v })} allLabel="Toutes"
            options={[{ value: 'student', label: 'Étudiant' }, { value: 'staff', label: 'Administration' }, { value: 'guest', label: 'Invité' }]} />
          <FilterSelect label="Salle" value={f.room_id} onChange={(v) => setF({ room_id: v })} allLabel="Toutes" options={(rooms.data ?? []).map((r) => ({ value: r.id, label: r.name }))} />
          <FilterSelect label="Placement" value={f.placement} onChange={(v) => setF({ placement: v })} options={[{ value: 'assigned', label: 'Placés' }, { value: 'unassigned', label: 'Non placés' }]} />
        </div>
        <label className="inline-flex cursor-pointer items-center gap-2 text-sm">
          <input type="checkbox" className="size-4 accent-burgundy" checked={f.inactive === '1'} onChange={(e) => setF({ inactive: e.target.checked ? '1' : '' })} />
          Inclure les réservations annulées et expirées
        </label>
      </div>
      <div className="mb-3 flex justify-end"><ExportButtons onExport={doExport} /></div>
      {list.error ? <LoadError error={list.error} onRetry={list.reload} /> : (
        <DataTable caption="Participants" columns={columns} rows={list.data?.rows} loading={list.loading} dense />
      )}
      {list.data && <Pagination total={list.data.total} limit={LIMIT} offset={offset} onChange={(o) => setF({ page: String(o / LIMIT + 1) }, false)} />}
    </div>
  );
}
