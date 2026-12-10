// Encaissement sur place : l'encadreur passe dans les classes / services avec
// la liste des inscrits non payés, encaisse devant le participant puis valide
// ici (billets émis + e-mail immédiatement). « Absent » garde une trace du
// passage sans paiement. Aucun paiement n'a lieu en ligne.
import { useMemo, useState } from 'react';
import { Link } from 'react-router-dom';
import { HandCoins, Search, UserX, Users, Wallet } from 'lucide-react';
import { Alert, Badge, Button, Field, Select } from '@/components/ui';
import { useToast } from '@/components/Toaster';
import { rpc } from '@/lib/api';
import { AppError } from '@/lib/errors';
import { useAsync } from '@/lib/useAsync';
import { formatCents, formatCompactDateTime } from '@shared/format.ts';
import { useAdmin } from '../AdminContext';
import {
  AmountInput, ConfirmDialog, ExportButtons, FilterSelect, LoadError, PageHeader, SearchInput, StatCard,
  centsToInput, parseEuros,
} from '../components/common';
import { exportCsv, exportPdf, exportXlsx, type ExportColumn } from '../lib/export';
import { useLive } from '../lib/useLive';
import { METHOD_LABEL } from '../lib/labels';

export interface CollectionRow {
  booking_id: string;
  reference: string;
  status: string;
  payment_status: string;
  payment_method: string;
  total_cents: number;
  amount_due_cents: number;
  pass_name: string;
  category_code: string;
  category_label: string;
  seats_count: number;
  created_at: string;
  expires_at: string | null;
  first_name: string;
  last_name: string;
  email: string;
  phone: string | null;
  class_name: string | null;
  job_title: string | null;
  campus: string | null;
  companions: string[];
  last_absence_at: string | null;
}

type MethodDetails = Record<string, unknown> & { method: string; label: string };

const DETAIL_LABELS: Record<string, string> = {
  beneficiary: 'Bénéficiaire', phone: 'Numéro Wero', email: 'Adresse PayPal', link: 'Lien PayPal',
  holder: 'Titulaire', iban: 'IBAN', bic: 'BIC', bank_name: 'Banque',
  collector: 'Remis à', location: 'Lieu', hours: 'Horaires', instructions: 'Instructions',
};

const EXPORT_COLUMNS: ExportColumn[] = [
  { key: 'name', label: 'Participant' },
  { key: 'group', label: 'Classe / service' },
  { key: 'reference', label: 'Référence' },
  { key: 'pass', label: 'Pass' },
  { key: 'method', label: 'Mode choisi' },
  { key: 'amount', label: 'À encaisser (€)' },
  { key: 'phone', label: 'Téléphone' },
  { key: 'paid', label: 'Encaissé (✓)' },
];

function groupOf(r: CollectionRow): string {
  return r.class_name || r.job_title || r.category_label;
}

export default function CollectionPage() {
  const { eventId, event } = useAdmin();
  const [search, setSearch] = useState('');
  const [method, setMethod] = useState('');
  const [group, setGroup] = useState('');
  const list = useAsync(() => rpc<CollectionRow[]>('admin_list_collection', { p_event_id: eventId, p_params: {} }), [eventId]);
  const details = useAsync(() => rpc<MethodDetails[]>('admin_collection_payment_details', { p_event_id: eventId }), [eventId]);
  useLive(list.reload, { eventId, tables: ['payments'] });
  const [collecting, setCollecting] = useState<CollectionRow | null>(null);
  const [absent, setAbsent] = useState<CollectionRow | null>(null);

  const rows = useMemo(() => list.data ?? [], [list.data]);
  const groups = useMemo(() => [...new Set(rows.map(groupOf))].sort((a, b) => a.localeCompare(b, 'fr')), [rows]);
  const filtered = useMemo(() => {
    const q = search.trim().toLowerCase();
    return rows.filter((r) =>
      (!method || r.payment_method === method)
      && (!group || groupOf(r) === group)
      && (!q || [r.first_name, r.last_name, r.reference, r.class_name, r.job_title, ...r.companions].some((v) => v?.toLowerCase().includes(q))));
  }, [rows, search, method, group]);
  const due = filtered.reduce((s, r) => s + r.amount_due_cents, 0);
  const seats = filtered.reduce((s, r) => s + r.seats_count, 0);

  const onExport = async (f: 'csv' | 'xlsx' | 'pdf') => {
    const data = filtered.map((r) => ({
      name: `${r.last_name.toUpperCase()} ${r.first_name}${r.companions.length ? ` + ${r.companions.join(', ')}` : ''}`,
      group: groupOf(r), reference: r.reference, pass: r.pass_name, method: METHOD_LABEL[r.payment_method] ?? r.payment_method,
      amount: (r.amount_due_cents / 100).toFixed(2).replace('.', ','), phone: r.phone ?? '', paid: '',
    }));
    if (f === 'csv') exportCsv('encaissement', EXPORT_COLUMNS, data);
    else if (f === 'xlsx') await exportXlsx('encaissement', 'Encaissement sur place', EXPORT_COLUMNS, data);
    else await exportPdf('encaissement', 'Liste d’encaissement sur place', `${event?.name ?? ''} — ${data.length} réservation(s) — ${formatCents(due)} à encaisser`, EXPORT_COLUMNS, data);
  };

  return (
    <div>
      <PageHeader eyebrow="Terrain" title="Encaissement sur place"
        description="Liste des inscrits qui n’ont pas encore payé. Passez avec cette liste, encaissez devant le participant puis validez : les billets partent aussitôt par e-mail."
        actions={<ExportButtons onExport={onExport} disabled={!filtered.length} />} />

      <div className="grid gap-3 sm:grid-cols-3">
        <StatCard label="À encaisser" value={formatCents(due)} tone="gold" icon={<Wallet className="size-4" aria-hidden />} />
        <StatCard label="Réservations" value={filtered.length} icon={<HandCoins className="size-4" aria-hidden />} />
        <StatCard label="Places" value={seats} icon={<Users className="size-4" aria-hidden />} />
      </div>

      {details.data && details.data.length > 0 && (
        <details className="mt-4 rounded-2xl border border-line bg-white p-4">
          <summary className="cursor-pointer text-sm font-semibold text-night">Coordonnées à communiquer sur place (équipe uniquement)</summary>
          <div className="mt-3 grid gap-3 sm:grid-cols-2">
            {details.data.map((m) => (
              <div key={m.method} className="rounded-xl bg-ivory p-3 text-sm">
                <p className="font-semibold">{m.label}</p>
                <dl className="mt-1 space-y-0.5">
                  {Object.entries(m).filter(([k, v]) => DETAIL_LABELS[k] && typeof v === 'string' && v.trim()).map(([k, v]) => (
                    <div key={k} className="flex gap-2"><dt className="text-muted">{DETAIL_LABELS[k]} :</dt><dd className="font-medium break-all">{String(v)}</dd></div>
                  ))}
                </dl>
              </div>
            ))}
          </div>
        </details>
      )}

      <div className="mt-6 flex flex-col gap-3 sm:flex-row sm:items-end">
        <SearchInput value={search} onChange={setSearch} label="Rechercher un participant" placeholder="Nom, référence, classe…" className="sm:w-80" />
        <FilterSelect label="Mode choisi" value={method} onChange={setMethod}
          options={Object.entries(METHOD_LABEL).map(([value, label]) => ({ value, label }))} />
        <FilterSelect label="Classe / service" value={group} onChange={setGroup} allLabel="Toutes"
          options={groups.map((g) => ({ value: g, label: g }))} />
      </div>

      {list.error ? <div className="mt-6"><LoadError error={list.error} onRetry={() => void list.reload()} /></div> : (
        <ul className="mt-6 grid gap-3 lg:grid-cols-2" aria-label="Inscrits à encaisser" aria-busy={list.loading}>
          {!list.loading && filtered.length === 0 && (
            <li className="rounded-2xl border border-dashed border-line bg-white p-8 text-center text-sm text-muted lg:col-span-2">
              <Search className="mx-auto mb-2 size-6" aria-hidden />Personne à encaisser pour ces critères.
            </li>
          )}
          {filtered.map((r) => (
            <li key={r.booking_id} className="flex flex-col gap-3 rounded-2xl border border-line bg-white p-4 shadow-sm" data-testid="collection-row">
              <div className="flex items-start justify-between gap-3">
                <div className="min-w-0">
                  <p className="truncate font-semibold text-night">{r.last_name.toUpperCase()} {r.first_name}</p>
                  <p className="text-sm text-muted">{groupOf(r)}{r.campus ? ` · ${r.campus}` : ''}</p>
                  {r.companions.length > 0 && <p className="text-sm text-muted">+ {r.companions.join(', ')}</p>}
                </div>
                <div className="text-right">
                  <p className="font-display text-xl font-semibold text-burgundy tabular-nums">{formatCents(r.amount_due_cents)}</p>
                  <p className="text-xs text-muted">{r.pass_name}</p>
                </div>
              </div>
              <div className="flex flex-wrap items-center gap-2 text-xs">
                <Badge tone="neutral">{METHOD_LABEL[r.payment_method] ?? r.payment_method}</Badge>
                <Link to={`/admin/reservations/${r.booking_id}`} className="font-mono font-semibold text-burgundy hover:underline">{r.reference}</Link>
                {r.payment_status === 'partially_paid' && <Badge tone="warning">Paiement partiel</Badge>}
                {r.last_absence_at && <Badge tone="warning">Absent le {formatCompactDateTime(r.last_absence_at)}</Badge>}
                {r.phone && <a href={`tel:${r.phone.replace(/[^+\d]/g, '')}`} className="text-muted underline">{r.phone}</a>}
              </div>
              <div className="flex gap-2">
                <Button variant="success" className="flex-1" icon={<HandCoins className="size-4" aria-hidden />} onClick={() => setCollecting(r)}>
                  Encaissé
                </Button>
                <Button variant="secondary" icon={<UserX className="size-4" aria-hidden />} onClick={() => setAbsent(r)}>Absent</Button>
              </div>
            </li>
          ))}
        </ul>
      )}

      {collecting && <CollectDialog row={collecting} onClose={() => setCollecting(null)} onDone={list.reload} />}
      <ConfirmDialog open={absent !== null} onClose={() => setAbsent(null)} title="Passage sans paiement"
        description={absent ? `${absent.first_name} ${absent.last_name} (${absent.reference}) : la réservation reste en attente. Le passage est noté dans le dossier.` : undefined}
        confirmLabel="Noter l’absence" reason={{ label: 'Note (facultative)', placeholder: 'Ex. absent, repasser jeudi' }}
        onConfirm={async ({ reason }) => {
          if (!absent) return;
          await rpc('admin_mark_collection_absent', { p_booking_id: absent.booking_id, p_note: reason || null });
          await list.reload();
        }} />
    </div>
  );
}

function CollectDialog({ row, onClose, onDone }: { row: CollectionRow; onClose: () => void; onDone: () => void | Promise<void> }) {
  const toast = useToast();
  const [amount, setAmount] = useState(centsToInput(row.amount_due_cents));
  const [method, setMethod] = useState(row.payment_method);
  const cents = parseEuros(amount);
  return (
    <ConfirmDialog open onClose={onClose} tone="success" confirmLabel="Valider l’encaissement"
      title={`Encaisser ${row.first_name} ${row.last_name}`}
      description="Validez seulement une fois l’argent reçu (espèces en main, ou virement / Wero / PayPal constaté sur le compte). Les billets sont émis et envoyés immédiatement."
      reason={{ label: 'Note interne (facultative)' }}
      onConfirm={async ({ reason }) => {
        if (cents === null || cents <= 0) throw new AppError('INVALID_INPUT', 'Montant invalide.');
        await rpc('admin_record_payment', {
          p_booking_id: row.booking_id, p_amount_cents: cents, p_method: method,
          p_transaction_reference: null, p_note: reason ? `Encaissement sur place : ${reason}` : 'Encaissement sur place',
        });
        toast.success(cents >= row.amount_due_cents ? 'Paiement encaissé : billets envoyés.' : 'Paiement partiel enregistré.');
        await onDone();
      }}>
      <div className="grid gap-4 sm:grid-cols-2">
        <Field label="Montant reçu" required error={cents === null ? 'Montant invalide.' : undefined}>
          {({ id, invalid }) => <AmountInput id={id} value={amount} onChange={setAmount} invalid={invalid} />}
        </Field>
        <Field label="Moyen utilisé" required hint={`Choisi à l’inscription : ${METHOD_LABEL[row.payment_method] ?? row.payment_method}`}>
          {({ id, describedBy }) => (
            <Select id={id} aria-describedby={describedBy} value={method} onChange={(e) => setMethod(e.target.value)}>
              {Object.entries(METHOD_LABEL).map(([k, l]) => <option key={k} value={k}>{l}</option>)}
            </Select>
          )}
        </Field>
      </div>
      {cents !== null && cents < row.amount_due_cents && (
        <Alert tone="warning">Montant inférieur au dû ({formatCents(row.amount_due_cents)}) : la réservation restera en attente du solde.</Alert>
      )}
    </ConfirmDialog>
  );
}
