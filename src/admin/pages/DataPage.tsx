// Données personnelles (RGPD) : droit d'accès / portabilité (export JSON),
// droit à l'effacement (anonymisation irréversible), durée de conservation.
import { useState } from 'react';
import { Download, FileSearch, ShieldAlert, UserX } from 'lucide-react';
import { z } from 'zod';
import { Alert, Badge, Button, Field, Input, Spinner } from '@/components/ui';
import { useToast } from '@/components/Toaster';
import { rpc } from '@/lib/api';
import { downloadBytes } from '@/lib/download';
import { errorMessage } from '@/lib/errors';
import { useAsync } from '@/lib/useAsync';
import { useAdmin } from '../AdminContext';
import { ConfirmDialog, PageHeader, StatusBadge } from '../components/common';
import { BOOKING_STATUS } from '../lib/labels';
import type { BookingRow, EventSettings } from '../lib/types';

const emailSchema = z.string().trim().toLowerCase().email('Adresse e-mail invalide.');
const ACTIVE = new Set(['pending', 'confirmed', 'waitlisted']);

interface ExportResult { email: string; generated_at: string; participants: Array<Record<string, unknown>> }

export default function DataPage() {
  const { eventId, can } = useAdmin();
  const toast = useToast();
  const settings = useAsync(() => (can('event.manage') ? rpc<EventSettings>('admin_get_settings', { p_event_id: eventId }) : Promise.resolve(null)), [eventId]);

  // Export
  const [email, setEmail] = useState('');
  const [exportError, setExportError] = useState<string | null>(null);
  const [exporting, setExporting] = useState(false);
  const [lastExport, setLastExport] = useState<{ email: string; count: number } | null>(null);
  const doExport = async () => {
    const parsed = emailSchema.safeParse(email);
    if (!parsed.success) { setExportError(parsed.error.issues[0].message); return; }
    setExporting(true);
    setExportError(null);
    try {
      const res = await rpc<ExportResult>('admin_export_personal_data', { p_email: parsed.data });
      const count = res.participants?.length ?? 0;
      setLastExport({ email: parsed.data, count });
      if (count > 0) {
        downloadBytes(JSON.stringify(res, null, 2), `donnees-personnelles-${new Date().toISOString().slice(0, 10)}.json`, 'application/json');
        toast.success('Export téléchargé.');
      }
    } catch (e) {
      setExportError(errorMessage(e));
    } finally {
      setExporting(false);
    }
  };

  // Effacement
  const [query, setQuery] = useState('');
  const [submittedQuery, setSubmittedQuery] = useState('');
  const results = useAsync(() => (submittedQuery.length >= 3
    ? rpc<{ rows: BookingRow[]; total: number }>('admin_list_bookings', { p_event_id: eventId, p_params: { search: submittedQuery, limit: 50 } })
    : Promise.resolve(null)), [eventId, submittedQuery]);
  const [target, setTarget] = useState<BookingRow | null>(null);

  const ev = settings.data?.event;
  const endIso = (ev?.ends_at ?? ev?.starts_at) as string | null | undefined;
  const days = Number(ev?.data_retention_days ?? 0);
  const purgeDate = endIso && days ? new Date(new Date(endIso).getTime() + days * 86400000) : null;

  return (
    <div className="space-y-6">
      <PageHeader title="Données personnelles" description="Traitement des demandes des personnes concernées (RGPD) : accès, portabilité et effacement. Chaque opération est tracée dans le journal d’audit." />

      <section className="space-y-4 rounded-2xl border border-line bg-white p-5 shadow-sm" aria-labelledby="gdpr-export">
        <div>
          <h2 id="gdpr-export" className="flex items-center gap-2 font-display text-xl font-semibold"><FileSearch className="size-5 text-burgundy" aria-hidden />Droit d’accès et portabilité</h2>
          <p className="text-sm text-muted">Exporte au format JSON toutes les données liées à une adresse e-mail (réservations, participants, paiements, e-mails envoyés, entrée).</p>
        </div>
        <form className="flex flex-wrap items-end gap-3" onSubmit={(e) => { e.preventDefault(); void doExport(); }}>
          <Field label="Adresse e-mail de la personne" error={exportError ?? undefined} className="w-full sm:w-96">
            {({ id, describedBy, invalid }) => <Input id={id} type="email" autoComplete="off" aria-describedby={describedBy} invalid={invalid} value={email} onChange={(e) => setEmail(e.target.value)} />}
          </Field>
          <Button type="submit" loading={exporting} icon={<Download className="size-4" aria-hidden />}>Exporter</Button>
        </form>
        {lastExport && (lastExport.count === 0
          ? <Alert tone="info">Aucune donnée trouvée pour {lastExport.email}.</Alert>
          : <Alert tone="success">{lastExport.count} fiche(s) participant exportée(s) pour {lastExport.email}. Transmettez le fichier à la personne par un canal sécurisé.</Alert>)}
      </section>

      <section className="space-y-4 rounded-2xl border border-line bg-white p-5 shadow-sm" aria-labelledby="gdpr-erase">
        <div>
          <h2 id="gdpr-erase" className="flex items-center gap-2 font-display text-xl font-semibold"><UserX className="size-5 text-burgundy" aria-hidden />Droit à l’effacement</h2>
          <p className="text-sm text-muted">L’anonymisation remplace définitivement les noms, coordonnées, commentaires et justificatifs. Les montants restent conservés pour la comptabilité. Une réservation active doit d’abord être annulée.</p>
        </div>
        <form className="flex flex-wrap items-end gap-3" onSubmit={(e) => { e.preventDefault(); setSubmittedQuery(query.trim()); }}>
          <Field label="Nom, e-mail ou référence (3 caractères minimum)" className="w-full sm:w-96">{({ id }) => <Input id={id} value={query} onChange={(e) => setQuery(e.target.value)} />}</Field>
          <Button type="submit" variant="secondary" disabled={query.trim().length < 3}>Rechercher</Button>
        </form>
        {results.loading && submittedQuery ? <Spinner /> : results.error ? <Alert tone="error">{errorMessage(results.error)}</Alert> : results.data && (
          results.data.rows.length === 0 ? <p className="text-sm text-muted">Aucune réservation trouvée.</p> : (
            <ul className="divide-y divide-line rounded-xl border border-line">
              {results.data.rows.map((b) => {
                const anonymized = b.primary_name?.startsWith('Anonyme');
                return (
                  <li key={b.id} className="flex flex-wrap items-center justify-between gap-3 p-3">
                    <div>
                      <p className="font-medium">{b.primary_name} <span className="font-mono text-sm text-muted">{b.reference}</span></p>
                      <p className="text-xs text-muted">{b.primary_email ?? '—'} · créée le {new Date(b.created_at).toLocaleDateString('fr-FR')}</p>
                    </div>
                    <div className="flex items-center gap-2">
                      <StatusBadge map={BOOKING_STATUS} value={b.status} />
                      {anonymized ? <Badge tone="neutral">Anonymisée</Badge>
                        : <Button size="sm" variant="danger" disabled={ACTIVE.has(b.status)} title={ACTIVE.has(b.status) ? 'Annulez d’abord la réservation' : undefined} onClick={() => setTarget(b)}>Anonymiser</Button>}
                    </div>
                  </li>
                );
              })}
            </ul>
          ))}
      </section>

      <section className="space-y-2 rounded-2xl border border-line bg-white p-5 shadow-sm" aria-labelledby="gdpr-retention">
        <h2 id="gdpr-retention" className="flex items-center gap-2 font-display text-xl font-semibold"><ShieldAlert className="size-5 text-burgundy" aria-hidden />Conservation</h2>
        {days ? (
          <p className="text-sm">Les réservations sont anonymisées automatiquement <strong>{days} jours</strong> après la fin de l’événement
            {purgeDate ? <>, soit à partir du <strong>{purgeDate.toLocaleDateString('fr-FR')}</strong></> : ' (date de l’événement à confirmer)'}.
            Les justificatifs de paiement sont supprimés du stockage selon la même règle. La durée se règle dans Paramètres › Réservations.</p>
        ) : <p className="text-sm text-muted">Les réservations sont anonymisées automatiquement après la durée de conservation définie dans les paramètres de l’événement.</p>}
      </section>

      <ConfirmDialog open={Boolean(target)} onClose={() => setTarget(null)} tone="danger" title={`Anonymiser ${target?.reference ?? ''}`} confirmLabel="Anonymiser définitivement"
        description="Cette opération est irréversible : les données personnelles de tous les participants de la réservation seront effacées."
        reason={{ label: 'Fondement de la demande', required: true, placeholder: 'Ex. : demande d’effacement reçue par e-mail le …' }}
        onConfirm={async ({ reason }) => {
          await rpc('admin_anonymize_booking', { p_booking_id: target!.id, p_reason: reason });
          toast.success('Réservation anonymisée.');
          setTarget(null);
          void results.reload();
        }} />
    </div>
  );
}
