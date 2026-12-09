// Billets : un billet nominatif par participant, QR code opaque révocable.
import { useState } from 'react';
import { Link } from 'react-router-dom';
import { RefreshCw } from 'lucide-react';
import { Badge, Button } from '@/components/ui';
import { useToast } from '@/components/Toaster';
import { rpc } from '@/lib/api';
import { useAsync } from '@/lib/useAsync';
import { formatCompactDateTime } from '@shared/format.ts';
import { useAdmin } from '../AdminContext';
import {
  ConfirmDialog, DataTable, ExportButtons, FilterSelect, LoadError, PageHeader, Pagination, SearchInput, StatCard,
  StatusBadge, optionsFrom, type Column,
} from '../components/common';
import { exportCsv, exportXlsx, type ExportColumn } from '../lib/export';
import { compact, fetchAll, useSearchField, useUrlFilters } from '../lib/hooks';
import { TICKET_STATUS, labelOf } from '../lib/labels';
import type { Paged, TicketRow } from '../lib/types';

const KEYS = ['q', 'status', 'page'] as const;
const LIMIT = 50;
type Summary = { active: number; revoked: number; cancelled: number; confirmed_without_ticket: number };

const EXPORT_COLUMNS: ExportColumn[] = [
  { key: 'reference', label: 'Billet' },
  { key: 'participant', label: 'Participant' },
  { key: 'booking', label: 'Réservation' },
  { key: 'seat', label: 'Siège' },
  { key: 'status', label: 'Statut' },
  { key: 'version', label: 'Version' },
  { key: 'issued', label: 'Émis le' },
  { key: 'used', label: 'Utilisé' },
];

export default function TicketsPage() {
  const { eventId, can } = useAdmin();
  const toast = useToast();
  const [f, setF] = useUrlFilters(KEYS);
  const [search, setSearch] = useSearchField(f.q, (q) => setF({ q }));
  const offset = (Number(f.page || 1) - 1) * LIMIT;
  const params = compact({ search: f.q, status: f.status });
  const list = useAsync(
    () => rpc<Paged<TicketRow> & { summary: Summary }>('admin_list_tickets', { p_event_id: eventId, p_params: { ...params, limit: LIMIT, offset } }),
    [eventId, JSON.stringify(params), offset],
  );
  const [revoking, setRevoking] = useState<TicketRow | null>(null);

  const columns: Column<TicketRow>[] = [
    { key: 'reference', header: 'Billet', cell: (t) => <span className="font-mono text-sm font-semibold whitespace-nowrap">{t.reference}{t.version > 1 && <span className="ml-1 text-xs text-muted">v{t.version}</span>}</span> },
    { key: 'participant', header: 'Participant', cell: (t) => <span>{t.participant_name}<span className="block text-xs text-muted">{String(t.snapshot.category_label ?? '')} · {String(t.snapshot.pass_name ?? '')}</span></span> },
    { key: 'booking', header: 'Réservation', cell: (t) => <Link to={`/admin/reservations/${t.booking_id}`} className="font-mono text-sm font-semibold whitespace-nowrap text-burgundy hover:underline">{t.booking_reference}</Link> },
    { key: 'seat', header: 'Siège', cell: (t) => <span className="font-mono text-xs whitespace-nowrap">{String(t.snapshot.seat_code ?? '—')}</span> },
    {
      key: 'status', header: 'Statut',
      cell: (t) => (
        <div className="space-y-1">
          <StatusBadge map={TICKET_STATUS} value={t.status} />
          {t.used && <Badge tone="info">Utilisé</Badge>}
          {t.revoke_reason && <p className="max-w-[220px] text-xs text-muted">{t.revoke_reason}</p>}
        </div>
      ),
    },
    { key: 'issued', header: 'Émis le', hideOnMobile: true, cell: (t) => <span className="text-xs whitespace-nowrap">{formatCompactDateTime(t.issued_at)}</span> },
    {
      key: 'actions', header: <span className="sr-only">Actions</span>,
      cell: (t) => t.status === 'active' && can('tickets.issue') ? <Button size="sm" variant="ghost" className="text-red-700" onClick={() => setRevoking(t)}>Révoquer</Button> : null,
    },
  ];

  const doExport = async (format: 'csv' | 'xlsx' | 'pdf') => {
    const rows = (await fetchAll<TicketRow>('admin_list_tickets', eventId, params)).map((t) => ({
      reference: t.reference, participant: t.participant_name, booking: t.booking_reference, seat: t.snapshot.seat_code,
      status: labelOf(TICKET_STATUS, t.status).label, version: t.version, issued: formatCompactDateTime(t.issued_at), used: t.used,
    }));
    if (format === 'csv') exportCsv('billets', EXPORT_COLUMNS, rows);
    else await exportXlsx('billets', 'Billets', EXPORT_COLUMNS, rows);
  };

  const s = list.data?.summary;
  return (
    <div>
      <PageHeader title="Billets"
        description="Les billets sont émis automatiquement à la confirmation (paiement validé). Un billet révoqué est refusé à l’entrée ; seule la dernière version est valable."
        actions={<Button variant="secondary" size="sm" icon={<RefreshCw className="size-4" aria-hidden />} loading={list.loading} onClick={() => void list.reload()}>Actualiser</Button>} />
      {s && (
        <div className="mb-4 grid grid-cols-2 gap-3 lg:grid-cols-4">
          <StatCard label="Actifs" value={s.active} tone="success" />
          <StatCard label="Révoqués" value={s.revoked} />
          <StatCard label="Annulés" value={s.cancelled} />
          <StatCard label="Confirmés sans billet" value={s.confirmed_without_ticket} tone={s.confirmed_without_ticket ? 'danger' : 'neutral'}
            hint={s.confirmed_without_ticket ? 'Émettez les billets depuis la fiche réservation.' : undefined} />
        </div>
      )}
      <div className="mb-4 flex flex-wrap items-end gap-3 rounded-2xl border border-line bg-white p-4 shadow-sm">
        <SearchInput value={search} onChange={setSearch} label="Rechercher un billet" placeholder="Référence billet ou réservation, nom…" />
        <FilterSelect label="Statut" value={f.status} onChange={(v) => setF({ status: v })} options={optionsFrom(TICKET_STATUS)} />
      </div>
      <div className="mb-3 flex justify-end"><ExportButtons onExport={doExport} formats={['csv', 'xlsx']} /></div>
      {list.error ? <LoadError error={list.error} onRetry={list.reload} /> : (
        <DataTable caption="Billets" columns={columns} rows={list.data?.rows} loading={list.loading} dense />
      )}
      {list.data && <Pagination total={list.data.total} limit={LIMIT} offset={offset} onChange={(o) => setF({ page: String(o / LIMIT + 1) }, false)} />}
      <ConfirmDialog open={revoking !== null} onClose={() => setRevoking(null)} tone="danger" confirmLabel="Révoquer"
        title={`Révoquer le billet ${revoking?.reference ?? ''}`}
        description="Le QR code sera refusé à l’entrée."
        reason={{ label: 'Motif', required: true }}
        options={[{ key: 'reissue', label: 'Émettre un nouveau billet et l’envoyer par e-mail', initial: true }]}
        onConfirm={async ({ reason, options }) => {
          await rpc('admin_revoke_ticket', { p_ticket_id: revoking!.id, p_reason: reason, p_reissue: options.reissue });
          toast.success(options.reissue ? 'Billet révoqué et réémis.' : 'Billet révoqué.');
          await list.reload();
        }} />
    </div>
  );
}
