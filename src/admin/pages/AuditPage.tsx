// Journal d'audit : toutes les opérations sensibles (validation de paiement,
// placement, billets, utilisateurs, paramètres, RGPD…) avec auteur et détails.
import { useState } from 'react';
import { Link } from 'react-router-dom';
import { Spinner } from '@/components/ui';
import { rpc } from '@/lib/api';
import { useAsync } from '@/lib/useAsync';
import { useAdmin } from '../AdminContext';
import { DataTable, FilterSelect, LoadError, PageHeader, Pagination, SearchInput, type Column } from '../components/common';
import { compact, useSearchField, useUrlFilters } from '../lib/hooks';
import { auditLabel } from '../lib/labels';
import type { AuditRow } from '../lib/types';

const LIMIT = 50;
const KEYS = ['q', 'action', 'page'] as const;
const DOMAINS = [
  { value: 'booking.', label: 'Réservations' },
  { value: 'payment.', label: 'Paiements' },
  { value: 'placement.', label: 'Placement' },
  { value: 'room.', label: 'Salles et plans' },
  { value: 'tickets.', label: 'Billets' },
  { value: 'checkin.', label: 'Contrôle des entrées' },
  { value: 'communications.', label: 'E-mails' },
  { value: 'users.', label: 'Utilisateurs et rôles' },
  { value: 'event.', label: 'Événement' },
  { value: 'settings.', label: 'Paramètres' },
  { value: 'pricing.', label: 'Tarifs' },
  { value: 'gdpr.', label: 'Données personnelles' },
  { value: 'waitlist.', label: 'Liste d’attente' },
  { value: 'reports.', label: 'Exports' },
];

/** Détails lisibles : on masque les identifiants techniques volumineux. */
function DetailsCell({ details }: { details: Record<string, unknown> | null }) {
  const [open, setOpen] = useState(false);
  if (!details || Object.keys(details).length === 0) return <span className="text-muted">—</span>;
  const entries = Object.entries(details).filter(([, v]) => v !== null && v !== '');
  const short = entries.slice(0, 3).map(([k, v]) => `${k} : ${typeof v === 'object' ? JSON.stringify(v) : String(v)}`).join(' · ');
  return (
    <div className="max-w-md text-xs">
      {open ? <pre className="overflow-x-auto rounded-lg bg-ivory p-2 whitespace-pre-wrap">{JSON.stringify(details, null, 2)}</pre>
        : <p className="truncate text-muted" title={short}>{short}</p>}
      {(entries.length > 3 || short.length > 80) && (
        <button type="button" className="mt-0.5 font-semibold text-burgundy hover:underline" onClick={() => setOpen((v) => !v)} aria-expanded={open}>
          {open ? 'Réduire' : 'Tout afficher'}
        </button>
      )}
    </div>
  );
}

export default function AuditPage() {
  const { eventId } = useAdmin();
  const [f, set] = useUrlFilters(KEYS);
  const [q, setQ] = useSearchField(f.q, (v) => set({ q: v }));
  const offset = (Number(f.page || 1) - 1) * LIMIT;
  const list = useAsync(() => rpc<{ rows: AuditRow[]; total: number }>('admin_list_audit', {
    p_event_id: eventId, p_params: compact({ search: f.q, action: f.action, limit: LIMIT, offset }),
  }), [eventId, f.q, f.action, offset]);

  const columns: Column<AuditRow>[] = [
    { key: 'date', header: 'Date', cell: (r) => <span className="whitespace-nowrap">{new Date(r.created_at).toLocaleString('fr-FR', { dateStyle: 'short', timeStyle: 'medium' })}</span> },
    { key: 'actor', header: 'Auteur', cell: (r) => r.actor_label ?? <span className="text-muted">Système</span> },
    { key: 'action', header: 'Opération', cell: (r) => (
      <div><p className="font-medium">{auditLabel(r.action)}</p><p className="font-mono text-xs text-muted">{r.action}</p></div>
    ) },
    { key: 'entity', header: 'Objet', hideOnMobile: true, cell: (r) => r.booking_reference && r.entity_id
      ? <Link to={`/admin/reservations/${r.entity_id}`} className="font-mono text-sm whitespace-nowrap text-burgundy hover:underline">{r.booking_reference}</Link>
      : <span className="text-xs text-muted">{r.entity_type ?? '—'}</span> },
    { key: 'details', header: 'Détails', hideOnMobile: true, cell: (r) => <DetailsCell details={r.details} /> },
  ];

  return (
    <div className="space-y-5">
      <PageHeader title="Journal d’audit" description="Historique non modifiable des opérations sensibles. Les entrées ne peuvent être ni modifiées ni supprimées depuis l’application." />
      <div className="flex flex-wrap items-end gap-3">
        <SearchInput value={q} onChange={setQ} placeholder="Auteur, opération ou référence" className="w-full sm:w-80" />
        <FilterSelect label="Domaine" value={f.action} onChange={(v) => set({ action: v })} options={DOMAINS} />
      </div>
      {list.error ? <LoadError error={list.error} onRetry={list.reload} /> : !list.data ? <Spinner /> : (
        <>
          <DataTable rows={list.data.rows} columns={columns} caption="Journal d’audit" dense empty="Aucune opération ne correspond à ces critères." />
          <Pagination total={list.data.total} limit={LIMIT} offset={offset} onChange={(o) => set({ page: String(o / LIMIT + 1) }, false)} />
        </>
      )}
    </div>
  );
}
