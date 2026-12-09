// Paiements : file des paiements déclarés à vérifier (validation manuelle),
// historique des paiements et remboursements, justificatifs.
import { useState } from 'react';
import { Link } from 'react-router-dom';
import { CheckCircle2, RefreshCw, XCircle } from 'lucide-react';
import { Button } from '@/components/ui';
import { useToast } from '@/components/Toaster';
import { rpc } from '@/lib/api';
import { useAsync } from '@/lib/useAsync';
import { formatCents, formatCompactDateTime } from '@shared/format.ts';
import { useAdmin } from '../AdminContext';
import {
  ConfirmDialog, DataTable, ExportButtons, FilterSelect, LoadError, PageHeader, Pagination, SearchInput, StatCard,
  StatusBadge, optionsFrom, type Column,
} from '../components/common';
import { ProofList, ValidateDialog } from '../components/payment-widgets';
import { exportCsv, exportPdf, exportXlsx, type ExportColumn } from '../lib/export';
import { compact, fetchAll, useSearchField, useUrlFilters } from '../lib/hooks';
import { useLive } from '../lib/useLive';
import { METHOD_LABEL, PAYMENT_RECORD_STATUS, PAYMENT_STATUS, labelOf } from '../lib/labels';
import type { Paged, PaymentRow } from '../lib/types';

const KEYS = ['q', 'status', 'kind', 'method', 'page'] as const;
const LIMIT = 30;

const EXPORT_COLUMNS: ExportColumn[] = [
  { key: 'reference', label: 'Réservation' },
  { key: 'name', label: 'Participant principal' },
  { key: 'kind', label: 'Type' },
  { key: 'method', label: 'Moyen' },
  { key: 'amount', label: 'Montant (€)' },
  { key: 'status', label: 'Statut' },
  { key: 'tx', label: 'Référence transaction' },
  { key: 'declared', label: 'Déclaré le' },
  { key: 'validated', label: 'Validé le' },
  { key: 'by', label: 'Validé par' },
];

export default function PaymentsPage() {
  const { eventId, event, can } = useAdmin();
  const toast = useToast();
  const [f, setF] = useUrlFilters(KEYS);
  const [search, setSearch] = useSearchField(f.q, (q) => setF({ q }));
  const status = f.status === 'all' ? '' : (f.status || 'declared');
  const offset = (Number(f.page || 1) - 1) * LIMIT;
  const params = compact({ search: f.q, status, kind: f.kind, method: f.method });
  const list = useAsync(
    () => rpc<Paged<PaymentRow> & { summary: { declared_count: number; validated_cents: number; refunded_cents: number } }>(
      'admin_list_payments', { p_event_id: eventId, p_params: { ...params, limit: LIMIT, offset } }),
    [eventId, JSON.stringify(params), offset],
  );
  useLive(list.reload, { eventId, tables: ['payments'] });
  const [validating, setValidating] = useState<PaymentRow | null>(null);
  const [rejecting, setRejecting] = useState<PaymentRow | null>(null);
  const [expanded, setExpanded] = useState<string | null>(null);

  const columns: Column<PaymentRow>[] = [
    {
      key: 'reference', header: 'Réservation',
      cell: (p) => (
        <div>
          <Link to={`/admin/reservations/${p.booking_id}`} className="font-mono font-semibold whitespace-nowrap text-burgundy hover:underline">{p.reference}</Link>
          <p className="text-xs text-muted">{p.primary_name}</p>
        </div>
      ),
    },
    {
      key: 'amount', header: 'Montant', className: 'text-right',
      cell: (p) => (
        <div className="text-right tabular-nums">
          <p className={p.kind === 'refund' ? 'font-semibold text-red-700' : 'font-semibold'}>{p.kind === 'refund' ? '−' : ''}{formatCents(p.amount_cents)}</p>
          <p className="text-xs text-muted">sur {formatCents(p.total_cents)}</p>
        </div>
      ),
    },
    { key: 'method', header: 'Moyen', cell: (p) => <span>{METHOD_LABEL[p.method]}{p.kind === 'refund' && <span className="block text-xs text-muted">Remboursement</span>}</span> },
    {
      key: 'tx', header: 'Référence / commentaire',
      cell: (p) => (
        <div className="max-w-[260px] text-xs">
          {p.transaction_reference ? <p className="font-mono text-sm">{p.transaction_reference}</p> : <p className="text-muted">Aucune référence</p>}
          {p.payer_comment && <p className="mt-0.5 text-night/80">« {p.payer_comment} »</p>}
          {p.proofs.length > 0 && (
            <button type="button" className="mt-1 cursor-pointer font-semibold text-burgundy hover:underline" onClick={() => setExpanded(expanded === p.id ? null : p.id)}>
              {p.proofs.length} justificatif(s)
            </button>
          )}
          {expanded === p.id && <div className="mt-2"><ProofList proofs={p.proofs} onDone={list.reload} /></div>}
        </div>
      ),
    },
    { key: 'declared', header: 'Déclaré le', hideOnMobile: true, cell: (p) => <span className="text-xs whitespace-nowrap">{formatCompactDateTime(p.declared_at)}</span> },
    {
      key: 'status', header: 'Statut',
      cell: (p) => (
        <div className="space-y-1">
          <StatusBadge map={PAYMENT_RECORD_STATUS} value={p.status} />
          <p className="text-xs text-muted">Réservation : {labelOf(PAYMENT_STATUS, p.booking_payment_status).label.toLowerCase()}</p>
          {p.validated_by_name && <p className="text-xs text-muted">par {p.validated_by_name}</p>}
        </div>
      ),
    },
    {
      key: 'actions', header: <span className="sr-only">Actions</span>,
      cell: (p) => p.status === 'declared' && can('payments.validate') ? (
        <div className="flex flex-col gap-1.5">
          <Button size="sm" variant="success" icon={<CheckCircle2 className="size-4" aria-hidden />} onClick={() => setValidating(p)}>Valider</Button>
          <Button size="sm" variant="secondary" icon={<XCircle className="size-4" aria-hidden />} onClick={() => setRejecting(p)}>Refuser</Button>
        </div>
      ) : null,
    },
  ];

  const doExport = async (format: 'csv' | 'xlsx' | 'pdf') => {
    const rows = (await fetchAll<PaymentRow>('admin_list_payments', eventId, params)).map((p) => ({
      reference: p.reference, name: p.primary_name, kind: p.kind === 'refund' ? 'Remboursement' : 'Paiement',
      method: METHOD_LABEL[p.method], amount: (p.kind === 'refund' ? -p.amount_cents : p.amount_cents) / 100,
      status: labelOf(PAYMENT_RECORD_STATUS, p.status).label, tx: p.transaction_reference,
      declared: formatCompactDateTime(p.declared_at), validated: p.validated_at ? formatCompactDateTime(p.validated_at) : '',
      by: p.validated_by_name,
    }));
    if (format === 'csv') exportCsv('paiements', EXPORT_COLUMNS, rows);
    else if (format === 'xlsx') await exportXlsx('paiements', 'Paiements', EXPORT_COLUMNS, rows);
    else await exportPdf('paiements', 'Paiements', `${event?.name ?? ''} — ${rows.length} ligne(s)`, EXPORT_COLUMNS, rows);
  };

  const s = list.data?.summary;
  return (
    <div>
      <PageHeader title="Paiements"
        description="Chaque paiement déclaré doit être vérifié manuellement (relevé bancaire, Wero, PayPal, caisse) avant validation. Aucune validation automatique n’est effectuée."
        actions={<Button variant="secondary" size="sm" icon={<RefreshCw className="size-4" aria-hidden />} loading={list.loading} onClick={() => void list.reload()}>Actualiser</Button>} />

      {s && (
        <div className="mb-4 grid grid-cols-1 gap-3 sm:grid-cols-3">
          <StatCard label="À vérifier" value={s.declared_count} tone={s.declared_count ? 'warning' : 'success'} />
          {can('reports.financial') && <StatCard label="Encaissé (validé)" value={formatCents(s.validated_cents)} tone="success" />}
          {can('reports.financial') && <StatCard label="Remboursé" value={formatCents(s.refunded_cents)} />}
        </div>
      )}

      <div className="mb-4 flex flex-wrap items-end gap-3 rounded-2xl border border-line bg-white p-4 shadow-sm">
        <SearchInput value={search} onChange={setSearch} label="Rechercher" placeholder="Référence, nom, e-mail, référence de transaction…" />
        <FilterSelect label="Statut" value={f.status || 'declared'} onChange={(v) => setF({ status: v || 'all' })} allLabel="Tous les statuts"
          options={optionsFrom(PAYMENT_RECORD_STATUS)} />
        <FilterSelect label="Type" value={f.kind} onChange={(v) => setF({ kind: v })} options={[{ value: 'payment', label: 'Paiements' }, { value: 'refund', label: 'Remboursements' }]} />
        <FilterSelect label="Moyen" value={f.method} onChange={(v) => setF({ method: v })} options={optionsFrom(METHOD_LABEL)} />
      </div>
      <div className="mb-3 flex justify-end"><ExportButtons onExport={doExport} /></div>

      {list.error ? <LoadError error={list.error} onRetry={list.reload} /> : (
        <DataTable caption="Paiements" columns={columns} rows={list.data?.rows} loading={list.loading}
          empty={status === 'declared' ? 'Aucun paiement en attente de vérification.' : 'Aucun paiement.'} />
      )}
      {list.data && <Pagination total={list.data.total} limit={LIMIT} offset={offset} onChange={(o) => setF({ page: String(o / LIMIT + 1) }, false)} />}

      {validating && (
        <ValidateDialog open onClose={() => setValidating(null)} pay={validating} onDone={list.reload} />
      )}
      <ConfirmDialog open={rejecting !== null} onClose={() => setRejecting(null)} tone="danger" confirmLabel="Refuser le paiement"
        title={`Refuser le paiement ${rejecting?.reference ?? ''}`} description="Le participant est informé par e-mail avec le motif indiqué."
        reason={{ label: 'Motif (communiqué au participant)', required: true }}
        options={[{ key: 'correction', label: 'Demander une correction (nouveau paiement possible)', initial: true }]}
        onConfirm={async ({ reason, options }) => {
          await rpc('admin_reject_payment', { p_payment_id: rejecting!.id, p_reason: reason, p_request_correction: options.correction });
          toast.success('Paiement refusé.');
          await list.reload();
        }} />
    </div>
  );
}
